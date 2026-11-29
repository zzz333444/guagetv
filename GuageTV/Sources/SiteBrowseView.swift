import SwiftUI

/// Grid poster cell shared by site browsing and search results.
struct PosterCell: View {
    let item: VodItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                // The bare Rectangle owns the cell's size (2:3 from the
                // column width — fully deterministic); the poster rides
                // in an overlay, so a loaded image's intrinsic size can
                // never feed back into grid layout.
                Rectangle()
                    .fill(Theme.glass)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        if !item.pic.isEmpty {
                            PosterImage(urlString: item.pic)
                        }
                    }
                    .posterFrame()
                if !item.remarks.isEmpty {
                    Text(item.remarks)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(Theme.text)
                        .padding(6)
                }
            }
            Text(item.name)
                .font(.footnote).foregroundStyle(Theme.text.opacity(0.92))
                .lineLimit(1)
            if !item.year.isEmpty {
                Text(item.year).font(.caption).foregroundStyle(Theme.textDim)
            }
        }
    }
}

/// Loads a CMS detail page, then hands off to DetailView. Non-CMS sites
/// reach here only after their runtimes land; until then it fails soft.
struct DetailLoaderView: View {
    let site: TVBoxConfig.Site
    let item: VodItem
    /// The line this site belongs to (defaults to the active line);
    /// the Discover home-line passes its own line here.
    var lineID: String? = nil
    var parses: [TVBoxConfig.Parse] = []
    @State private var detail: VodDetail?
    // v2.88: was a bare `failed` flag showing a fixed "详情加载
    // 失败，稍后重试" with no cause and no retry — the one
    // detail loader that never joined the v2.33 empty-state
    // language. Now the cause is kept and the failure goes
    // through EmptyStateCopy.loadFailed like every other load
    // failure; retry bumps the nonce and re-runs the task.
    @State private var errorText: String?
    @State private var reloadNonce = 0

    var body: some View {
        Group {
            if let detail {
                DetailView(detail: detail, header: site.header ?? [:],
                           historySeed: HistorySeed(
                               lineID: lineID ?? ConfigLibrary.activeID() ?? "",
                               siteKey: site.key, siteName: site.name, vodId: item.id),
                           parses: parses)
            } else if let errorText {
                EmptyStateCopy.loadFailed(message: errorText,
                                          retry: { reloadNonce += 1 })
                    .padding(.horizontal, 18)
            } else {
                // v2.12: bare spinner → detail-shaped skeleton
                // (hero + rows), matching what DetailView shows.
                // v2.21: fades out when the detail lands.
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        SkeletonHero()
                        SkeletonRowList(count: 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 110)
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.animStandard, value: detail == nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AmbientBackground(imageURL: item.pic))
        .task(id: reloadNonce) { await load() }
    }

    private func load() async {
        errorText = nil
        detail = nil
        guard site.kind == .cmsJSON || site.kind == .cmsXML else {
            errorText = "该站点类型暂不支持详情页"
            return
        }
        do {
            guard let loaded = try await CMSClient(site: site).detail(id: item.id) else {
                errorText = "详情为空"
                return
            }
            detail = loaded
        } catch {
            errorText = "详情加载失败：\(error.localizedDescription)"
        }
    }
}

/// Site browsing: tap a source card in 资源库 → class chips + poster grid
/// → detail → player. CMS sites (the overwhelming majority) work natively;
/// py/JS sites show a holding page until their runtime wires in.
struct SiteBrowseView: View {
    let site: TVBoxConfig.Site
    var parses: [TVBoxConfig.Parse] = []
    /// Deep-link entry: when set (the Discover class chips), the
    /// first CMS load opens on this category instead of 推荐.
    /// Ignored for non-CMS sites, which own their class switching.
    var initialTid: String? = nil

    @State private var classes: [(String, String)] = []
    @State private var items: [VodItem] = []
    @State private var selectedTid = ""
    @State private var allFilters: [String: [CMSFilterGroup]] = [:]
    @State private var selectedFilters: [String: String] = [:]

    private var currentFilterGroups: [CMSFilterGroup] {
        allFilters[selectedTid] ?? []
    }
    @State private var page = 1
    @State private var loading = true
    @State private var loadingMore = false
    @State private var canLoadMore = false
    @State private var errorText: String?

    private var isCMS: Bool { site.kind == .cmsJSON || site.kind == .cmsXML }
    private var client: CMSClient { CMSClient(site: site) }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    var body: some View {
        Group {
            if isCMS { cmsBody }
            else if effectiveKind == .spiderPY { PySiteBrowseView(site: site, parses: parses) }
            else if effectiveKind == .spiderJS || effectiveKind == .drpyJS { JSSiteBrowseView(site: site, parses: parses) }
            else if effectiveKind == .spiderJAR && JarProxyClient.configured { JarSiteBrowseView(site: site, parses: parses) }
            else if canProbe { probeBody }
            else { pendingBody }
        }
        .navigationTitle(site.name)
        .navigationBarTitleDisplayMode(.inline)
        .background(AmbientBackground(imageURL: items.first?.pic))
        .task { if isCMS { await loadHome() } }
        .task { if canProbe { await probeKind() } }
    }

    // MARK: Unknown-kind probe

    /// Sites whose api gives no usable extension (subscription
    /// endpoints, tokenised URLs) stay .unknown after static
    /// classification. For type-3 http(s) sites, sniff the script
    /// itself: Python spiders all carry the base.spider import,
    /// JS sources are unmistakably JS. The verdict is cached per
    /// site for the session.
    @State private var probedKind: TVBoxConfig.Site.Kind?
    @State private var probeDone = false
    static var probeCache: [String: TVBoxConfig.Site.Kind] = [:]

    private var effectiveKind: TVBoxConfig.Site.Kind { probedKind ?? site.kind }

    private var canProbe: Bool {
        site.kind == .unknown && site.type == 3 && probedKind == nil && !probeDone
            && (site.api.hasPrefix("http") || site.api.contains("/"))
    }

    private var probeBody: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView().tint(Theme.text)
            Text(site.name).font(.headline).foregroundStyle(Theme.text)
            Text("正在识别站点类型…")
                .font(.subheadline).foregroundStyle(Theme.textDim)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func probeKind() async {
        defer { probeDone = true }
        if let found = await Self.sniffKind(for: site) { probedKind = found }
    }

    /// Script sniffing shared with SearchView: an .unknown type-3
    /// site's api gives no classifiable extension, so fetch the
    /// script itself and judge its content. Verdicts land in the
    /// same session cache browsing uses (key: site.key|api), so a
    /// site probed in either place is never fetched twice.
    static func sniffKind(for site: TVBoxConfig.Site) async -> TVBoxConfig.Site.Kind? {
        let cacheKey = site.key + "|" + site.api
        if let hit = probeCache[cacheKey] { return hit }
        guard let url = probeURL(for: site),
              let data = try? await NetFetch.data(from: url),
              let text = String(data: data.prefix(8192), encoding: .utf8) else { return nil }
        let lower = text.lowercased()
        var found: TVBoxConfig.Site.Kind?
        if lower.contains("base.spider") || lower.contains("from spider")
            || (lower.contains("def init") && lower.contains("import ")) {
            found = .spiderPY
        } else if lower.contains("__jsevalreturn") || lower.contains("function")
            || lower.contains("const ") || lower.contains("var ")
            || lower.contains("let ") || lower.contains("=>") {
            found = .spiderJS
        }
        if let found { probeCache[cacheKey] = found }
        return found
    }

    static func probeURL(for site: TVBoxConfig.Site) -> URL? {
        if let direct = URL(string: site.api), direct.scheme?.hasPrefix("http") == true {
            return direct
        }
        guard let baseText = UserDefaults.standard.string(forKey: "configSourceURL"),
              let base = URL(string: baseText) else { return nil }
        return URL(string: site.api, relativeTo: base)?.absoluteURL
    }

    // MARK: CMS browsing

    private var cmsBody: some View {
        VStack(spacing: 0) {
            if !classes.isEmpty { classChips }
            if !currentFilterGroups.isEmpty { filterRows }
            content
        }
        // v2.21: skeleton/content swap cross-fades instead of
        // flashing on every class/filter change.
        .animation(Theme.animStandard, value: loading)
    }

    /// One chip row per filter group the site declares for this
    /// category （年份 / 地区 / 语言 / 排序）. Picking a value reloads
    /// page 1 with it as a query parameter.
    private var filterRows: some View {
        VStack(spacing: 2) {
            ForEach(currentFilterGroups) { group in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text(group.name)
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.section)
                            .frame(width: 34, alignment: .leading)
                        ForEach(group.options, id: \.value) { option in
                            let active = (selectedFilters[group.key] ?? "") == option.value
                            Text(option.name)
                                .font(.caption.weight(active ? .semibold : .regular))
                                .padding(.horizontal, 11).padding(.vertical, 5)
                                .background(active ? Color.white : Theme.glass, in: Capsule())
                                .foregroundStyle(active ? .black : Theme.text.opacity(0.85))
                                .onTapGesture {
                                    Haptics.selection()
                                    selectedFilters[group.key] = option.value
                                    Task { await reloadWithFilters() }
                                }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func reloadWithFilters() async {
        page = 1
        loading = true
        errorText = nil
        do {
            items = try await client.list(tid: selectedTid.isEmpty ? nil : selectedTid,
                                          page: 1, filters: selectedFilters)
            canLoadMore = items.count >= 10
            Task { await backfillPosters() }
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
        loading = false
    }

    private var classChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "推荐", tid: "")
                ForEach(classes, id: \.0) { cls in
                    chip(title: cls.1, tid: cls.0)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    private func chip(title: String, tid: String) -> some View {
        Text(title)
            .font(.subheadline.weight(selectedTid == tid ? .semibold : .regular))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(selectedTid == tid ? Color.white : Theme.glass, in: Capsule())
            .foregroundStyle(selectedTid == tid ? .black : Theme.text.opacity(0.85))
            .onTapGesture { Haptics.selection(); Task { await selectClass(tid) } }
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            SkeletonPosterGrid()
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .padding(.bottom, 110)
                .transition(.opacity)
        } else if let errorText {
            // v2.88: was a hand-rolled text + white-capsule retry
            // with the raw "加载失败：…" as the headline — now the
            // shared load-failure state (title "没拉到数据",
            // cause in the message, same "重新加载" retry).
            Spacer()
            EmptyStateCopy.loadFailed(message: errorText,
                                      retry: { Task { await loadHome() } })
                .padding(.horizontal, 18)
            Spacer()
        } else {
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(items) { item in
                        NavigationLink {
                            DetailLoaderView(site: site, item: item, parses: parses)
                        } label: {
                            PosterCell(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
                if canLoadMore {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        if loadingMore {
                            ProgressView().tint(Theme.text)
                        } else {
                            Text("加载更多").font(.subheadline.weight(.medium))
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Theme.glass, in: Capsule())
                    .foregroundStyle(Theme.text)
                    .padding(.vertical, 18)
                }
                Color.clear.frame(height: 96)
            }
        }
    }

    // MARK: Non-CMS holding page

    private var pendingBody: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: site.kind == .spiderJAR ? "nosign" : "hourglass")
                .font(.largeTitle).foregroundStyle(Theme.textDim)
            Text(site.name).font(.headline).foregroundStyle(Theme.text)
            Text(pendingText)
                .font(.subheadline).foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var pendingText: String {
        switch site.kind {
        case .spiderJAR: return "Jar 源要在你自己的 JarProxy 服务器上跑：先在设置页填入代理地址，这类站就能打开。"
        case .spiderPY: return "Python 源：内嵌 Python 运行时在阶段 1 接入中，接入后此站可直接浏览。"
        case .spiderJS, .drpyJS: return "JS 源：JavaScriptCore 运行时在阶段 2 接入中，接入后此站可直接浏览。"
        default: return "此站类型待识别。"
        }
    }

    // MARK: Loading

    private func loadHome() async {
        loading = true
        errorText = nil
        do {
            let home = try await client.home()
            classes = home.classes
            allFilters = home.filters
            page = 1
            if let initialTid, !initialTid.isEmpty,
               home.classes.contains(where: { $0.0 == initialTid }) {
                // Deep link: open straight on the requested
                // category; the class chips above the grid keep
                // switching from here as usual.
                selectedTid = initialTid
                selectedFilters = [:]
                items = try await client.list(tid: initialTid, page: 1,
                                              filters: selectedFilters)
                canLoadMore = items.count >= 10
            } else {
                selectedTid = ""
                items = home.list
                canLoadMore = home.list.count >= 10
            }
            Task { await backfillPosters() }
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
        loading = false
    }

    private func selectClass(_ tid: String) async {
        selectedTid = tid
        selectedFilters = [:]
        page = 1
        loading = true
        errorText = nil
        do {
            items = try await client.list(tid: tid.isEmpty ? nil : tid, page: 1, filters: selectedFilters)
            canLoadMore = items.count >= 10
            Task { await backfillPosters() }
        } catch {
            errorText = "加载失败：\(error.localizedDescription)"
        }
        loading = false
    }

    /// Fill posters for pic-less list items with one batched detail call.
    private func backfillPosters() async {
        let missing = items.filter { $0.pic.isEmpty }.map(\.id)
        guard !missing.isEmpty else { return }
        let map = await client.fetchPosterMap(ids: missing)
        guard !map.isEmpty else { return }
        for i in items.indices where items[i].pic.isEmpty {
            if let pic = map[items[i].id] { items[i].pic = pic }
        }
    }

    private func loadMore() async {
        guard canLoadMore, !loadingMore else { return }
        loadingMore = true
        do {
            let next = try await client.list(tid: selectedTid.isEmpty ? nil : selectedTid, page: page + 1, filters: selectedFilters)
            page += 1
            items += next
            canLoadMore = next.count >= 10
            Task { await backfillPosters() }
        } catch {
            canLoadMore = false
        }
        loadingMore = false
    }
}
