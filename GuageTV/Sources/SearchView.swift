import SwiftUI

/// Search across all imported sites: CMS natively, py spiders via
/// the embedded Python runtime, drpy sites via the JS engine.
struct SearchView: View {
    var config: TVBoxConfig?
    /// Seeded keyword (the Discover page's TMDB rows hand their
    /// title over through this): filled into the field and searched
    /// automatically on first appearance.
    var initialKeyword: String = ""
    @Environment(\.dismiss) private var dismiss

    @State private var keyword = ""
    @StateObject private var voice = VoiceSearchController()
    @State private var results: [(site: TVBoxConfig.Site, items: [VodItem])] = []
    @State private var searching = false
    @State private var searched = false
    @State private var progressText = ""
    @State private var failureNote = ""
    @State private var finalNote = ""
    /// The running search, kept so the 停止 button can cancel it
    /// (entry points used to fire untracked Tasks nobody could stop).
    @State private var searchTask: Task<Void, Never>?
    /// Pending debounced auto-search (F2): each keystroke cancels
    /// the previous one, so a fast typist fires one search, not
    /// one per letter. Cancelled in beginSearch() / onDisappear.
    @State private var debounceTask: Task<Void, Never>?
    /// Keyword of the last search that actually started (set in
    /// run() after its guard): the debounce task skips when the
    /// field still holds it, so a manual submit or a recent-chip
    /// tap — which already searched — is not searched twice.
    @State private var lastSearchedKeyword = ""
    /// Kinds sniffed for .unknown subscription sites during this
    /// search (key: site.key) — results from such a site must open
    /// in the probed runtime's detail loader, not the CMS default.
    @State private var probedKinds: [String: TVBoxConfig.Site.Kind] = [:]
    /// Parse interfaces per site key, filled at search start: results
    /// from imported single-file lines need their own line's parses.
    @State private var parsesByKey: [String: [TVBoxConfig.Parse]] = [:]
    /// Site filter for the results browser (nil = 全部）: the left
    /// rail lists every site that produced results, tapping one
    /// narrows the poster grid to just that site.
    @State private var selectedSiteKey: String?
    /// Sites that answered this search with zero results (v1.96):
    /// they never reach `results` (only non-empty groups do), so
    /// they used to vanish silently. They now collect in a folded
    /// "无结果" section at the foot of the site rail instead —
    /// folded by default, tap the header to expand.
    @State private var emptySites: [TVBoxConfig.Site] = []
    @State private var showEmptySites = false
    /// Module results (v2.34): imported modules that declare a
    /// searchFunction join the global search as their own
    /// groups — separate from site results, because a module
    /// hit opens FWDDetailView, not a site detail loader.
    @State private var moduleResults: [(record: FWDRecord, items: [FWDItem])] = []
    /// Modules that answered with zero results: folded away
    /// under the module section, same pattern as emptySites.
    @State private var moduleEmpty: [FWDRecord] = []
    @State private var showModuleEmpty = false
    /// Collapsed module groups by record id. The first group
    /// starts expanded, the rest collapsed (spec: 默认展开第一组).
    @State private var collapsedModules: Set<String> = []
    /// True when at least one imported module declares a search
    /// entry — refreshed on appear, so a module-only install
    /// still gets a working search page instead of the
    /// "还没有导入配置" empty state.
    @State private var hasSearchableModules = false
    /// Title aggregation (v1.42): same-title hits from many
    /// sites collapse into one card ("N 条线"), tapping opens
    /// the per-site list. On by default; the toggle lives above
    /// the results.
    @AppStorage("search.aggregate") private var aggregateTitles = true
    @State private var selectedTitleGroup: TitleGroup?
    /// The left rail can be hidden from the header's filter button.
    @State private var showSiteFilter = true
    /// Result filters (v2.09): year + type, applied client-side to
    /// the current result set. A chip row only appears when the
    /// results actually carry that field — sources that send no
    /// vod_year / type_name get no chips instead of a dead filter.
    /// Reset on every new search in run().
    @State private var selectedYear: String? = nil
    @State private var selectedType: String? = nil
    /// Progress counters for the rail's 全部 (done/total) label,
    /// mirrored out of run()'s local tallies as sites answer.
    @State private var searchDoneCount = 0
    @State private var searchTotalCount = 0
    /// The active line's jar URL when the Jar proxy is configured;
    /// jar sites join the search only then.
    /// v2.97 pinyin-initial suggestions (CupO-X idea,
    /// rewritten): typing QYN offers 庆余年 as a chip row
    /// under the header — local initials matches over
    /// recents/hot titles first, then the iQiyi suggest
    /// endpoint (Bilibili as backup), both of which answer
    /// pinyin initials directly (verified 2026-12-13).
    @State private var suggestions: [String] = []
    @State private var suggestTask: Task<Void, Never>?
    @State private var searchJarURL = ""
    /// Per-site jar URLs: cross-line search pulls jar sites from
    /// every library line, and each line ships its own spider jar.
    @State private var jarURLByKey: [String: String] = [:]

    private var cmsSites: [TVBoxConfig.Site] {
        (config?.sites ?? []).filter { $0.kind == .cmsJSON || $0.kind == .cmsXML }
    }
    private var pySites: [TVBoxConfig.Site] {
        (config?.sites ?? []).filter { $0.kind == .spiderPY && $0.searchable != 0 }
    }
    private var jsSites: [TVBoxConfig.Site] {
        (config?.sites ?? []).filter { ($0.kind == .spiderJS || $0.kind == .drpyJS) && $0.searchable != 0 }
    }
    /// Type-3 sites whose api carries no classifiable extension
    /// (tokenised subscription URLs): they land in NO kind pool, so
    /// search used to skip them entirely. run() sniffs them (the
    /// SiteBrowseView probe) and deals them into the py/JS pools.
    private var probeableSites: [TVBoxConfig.Site] {
        (config?.sites ?? []).filter { $0.kind == .unknown && $0.type == 3 && $0.searchable != 0 }
    }
    private var hasSites: Bool {
        !cmsSites.isEmpty || !pySites.isEmpty || !jsSites.isEmpty || !probeableSites.isEmpty
    }
    /// Module "type" for the poster subline (v2.47): genre wins
    /// (modules send genreTitle localised), then mediaType
    /// (movie/tv/album… mapped to Chinese); the raw `type` is a
    /// source marker ("tmdb"/"url"/"person"), never a content
    /// type, so it is only used when it is none of those.
    private static func moduleTypeName(for item: FWDItem) -> String {
        if !item.genreTitle.isEmpty { return item.genreTitle }
        switch item.mediaType {
        case "movie": return "电影"
        case "tv": return "电视剧"
        case "music": return "音乐"
        case "album": return "专辑"
        case "albumList": return "专辑列表"
        case "playlist": return "歌单"
        case "song": return "歌曲"
        case "person": return "人物"
        case "live": return "直播"
        case "": break
        default: return item.mediaType
        }
        if item.type.isEmpty || item.type == "tmdb" || item.type == "url" { return "" }
        return item.type
    }

    /// Module hits for the poster cell: the shared cell only
    /// knows VodItem, so a module item maps onto it (id falls
    /// back to the title when the module sends no id; pic is
    /// the module's posterURL, already TMDB-expanded).
    private func vodItem(from item: FWDItem) -> VodItem {
        VodItem(id: item.id.isEmpty ? item.title : item.id,
                name: item.title, pic: item.posterURL,
                remarks: item.subtitle,
                year: String(item.releaseDate.prefix(4)),
                score: item.rating,
                typeName: Self.moduleTypeName(for: item))
    }
    /// Two poster columns beside the site rail (the rail takes the
    /// rest of the width budget, like the reference layout).
    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerBar
                suggestionRow
                statusRow
                content
            }
            .animation(Theme.animStandard, value: searching)
            .background(AmbientBackground(imageURL: nil))
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            hasSearchableModules = FWDStore.records().contains { $0.meta.searchFunction != nil }
            voice.onFinal = { text in
                keyword = text
                beginSearch()
            }
            if keyword.isEmpty, !initialKeyword.isEmpty {
                keyword = initialKeyword
                beginSearch()
            }
            if !hotLoaded {
                hotLoaded = true
                Task { await loadHotTitles() }
            }
        }
        .onChange(of: voice.partial) { _, text in
            if voice.listening { keyword = text }
        }
        .onDisappear {
            debounceTask?.cancel()
            suggestTask?.cancel()
            voice.stop()
        }
    }

    /// Reference-layout header: round back button, the search
    /// field as a full-width pill, and a round filter button that
    /// shows/hides the site rail.
    private var headerBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 42, height: 42)
                    .glassCircle()
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.textDim)
                TextField("搜片名", text: $keyword)
                    .foregroundStyle(Theme.text)
                    .submitLabel(.search)
                    .onSubmit { beginSearch() }
                    .onChange(of: keyword) { _, newValue in
                        scheduleDebouncedSearch(newValue)
                        scheduleSuggestions(newValue)
                    }
                if !keyword.isEmpty {
                    Button { keyword = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textDim)
                    }
                    .buttonStyle(.plain)
                }
                Button { voice.toggle() } label: {
                    Image(systemName: voice.listening ? "mic.fill" : "mic")
                        .foregroundStyle(voice.listening ? Color.red : Theme.textDim)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .glassCapsule()
            Button {
                withAnimation(Theme.animQuick) { showSiteFilter.toggle() }
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(showSiteFilter ? Theme.accent : Theme.text)
                    .frame(width: 42, height: 42)
                    .glassCircle()
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    /// 最近搜索 — stored locally, newest first, capped at 10.
    @State private var recentsList: [String] =
        UserDefaults.standard.stringArray(forKey: "searchRecents.v1") ?? []
    /// v2.22: clearing recents now asks first — it used to wipe
    /// immediately on one tap, and the button sits next to the
    /// chips it deletes.
    @State private var confirmClearRecents = false
    /// TMDB 热门标题（v1.80 热搜）：点即搜；未开 TMDB 时不显示。
    @State private var hotTitles: [String] = []
    @State private var hotLoaded = false

    private var recents: [String] { recentsList }

    private func saveRecent(_ kw: String) {
        var list = recents.filter { $0 != kw }
        list.insert(kw, at: 0)
        recentsList = Array(list.prefix(10))
        UserDefaults.standard.set(recentsList, forKey: "searchRecents.v1")
    }

    /// 单条删除一条搜索历史（v1.80）。
    private func removeRecent(_ kw: String) {
        recentsList.removeAll { $0 == kw }
        UserDefaults.standard.set(recentsList, forKey: "searchRecents.v1")
    }

    /// TMDB 当日热门标题（v1.80 热搜）：只取标题，前 10 条。
    private func loadHotTitles() async {
        guard TMDBClient.isOn else { return }
        let titles = await TMDBClient.trending()
        hotTitles = Array(titles.map(\.title).filter { !$0.isEmpty }.prefix(10))
    }

    @ViewBuilder
    private var recentsView: some View {
        if recents.isEmpty && hotTitles.isEmpty {
            hint("跨已导入的 CMS / py / JS 站点与模块一起搜")
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if !hotTitles.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "flame.fill").foregroundStyle(Color.orange)
                            Text("热搜").font(.headline).foregroundStyle(Theme.text)
                        }
                        FlowChips(words: hotTitles) { word in
                            keyword = word
                            beginSearch()
                        }
                    }
                    if !recents.isEmpty {
                        HStack {
                            Text("最近搜索").font(.headline).foregroundStyle(Theme.text)
                            Spacer()
                            Button("清空") {
                                Haptics.tap()
                                confirmClearRecents = true
                            }
                            .font(.caption).foregroundStyle(Theme.textDim)
                        }
                        DeletableFlowChips(words: recents) { word in
                            keyword = word
                            beginSearch()
                        } onDelete: { word in
                            removeRecent(word)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 6)
            }
            .confirmationDialog("清空最近搜索？", isPresented: $confirmClearRecents,
                                titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    recentsList = []
                    UserDefaults.standard.removeObject(forKey: "searchRecents.v1")
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        if searching {
            HStack(spacing: 8) {
                ProgressView().tint(Theme.text)
                Text(progressText.isEmpty ? "搜索中…" : progressText)
                    .font(.footnote).foregroundStyle(Theme.textDim)
                Spacer()
                Button("停止") { stopSearch() }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Theme.glass, in: Capsule())
            }
            .padding(.horizontal, 18).padding(.vertical, 6)
        } else if searched && !finalNote.isEmpty {
            Text(finalNote).font(.footnote).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !hasSites && !hasSearchableModules {
            // R8 (v1.85): bare hint text → shared empty state.
            VStack {
                Spacer()
                EmptyStateView(
                    icon: "square.stack.3d.up.slash",
                    title: "还没有导入配置",
                    message: "先在设置里导入一个配置，搜索才能开工")
                    .padding(.horizontal, 18)
                Spacer()
            }
        } else if searching && results.isEmpty && moduleResults.isEmpty {
            // v2.12: bare spinner → poster-grid skeleton (search
            // results render as posters).
            // v2.21: cross-fades when results land.
            SkeletonPosterGrid()
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .transition(.opacity)
        } else if !results.isEmpty || !moduleResults.isEmpty {
            // Results branch MUST outrank the !searched branch below:
            // `searched` stays false for the whole run, so ordering
            // the recents branch first hid every in-flight result
            // behind the recents list until the run ended — the
            // "results only appear when the search finishes" bug.
            // v2.34: the toggle/filter bars are site-only, and the
            // "筛选后没有结果" state only applies when site
            // results exist at all — a module-only hit must not
            // be swallowed by it.
            if !results.isEmpty {
                aggregateToggleBar
                resultFilterBar
            }
            if !results.isEmpty && filteredResults.isEmpty {
                EmptyStateView(icon: "line.3.horizontal.decrease.circle",
                               title: "没有搜到结果",
                               message: "换个年份或类型试试",
                               actionTitle: "清除筛选",
                               action: { selectedYear = nil; selectedType = nil },
                               compact: true)
                    .padding(.horizontal, 18)
            } else if aggregateTitles, selectedSiteKey == nil {
                aggregatedBrowser
            } else {
                resultsBrowser
            }
            if searching {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.text)
                    Text(progressText.isEmpty ? "还在搜其他站点…" : progressText)
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
        } else if searched {
            // R8 (v1.85): bare hint text → shared empty state with
            // a clear-search action back to recents.
            VStack {
                Spacer()
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "没有搜到结果",
                    message: failureNote.isEmpty ? "换个片名或换条线路试试" : failureNote,
                    actionTitle: "清除搜索",
                    action: {
                        keyword = ""
                        results = []
                        moduleResults = []
                        moduleEmpty = []
                        failureNote = ""
                        searched = false
                    })
                    .padding(.horizontal, 18)
                Spacer()
            }
        } else {
            recentsView
        }
    }

    private var aggregateToggleBar: some View {
        HStack {
            Spacer()
            Toggle("同名聚合", isOn: $aggregateTitles)
                .font(.caption)
                .foregroundStyle(Theme.textDim)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    struct TitleGroup: Identifiable {
        var key: String
        var title: String
        var year: String
        var entries: [(site: TVBoxConfig.Site, item: VodItem)]
        var id: String { key }
        var representative: VodItem { entries[0].item }
    }

    /// Results after the year/type filter: groups that filter
    /// down to nothing drop out entirely. Both browsers
    /// (titleGroups, visibleGroups) read this, never `results`.
    private var filteredResults: [(site: TVBoxConfig.Site, items: [VodItem])] {
        let base: [(site: TVBoxConfig.Site, items: [VodItem])]
        if selectedYear == nil && selectedType == nil {
            base = results
        } else {
            base = results.compactMap { group in
                let items = group.items.filter { item in
                    (selectedYear == nil || Self.normalizedYear(item.year) == selectedYear)
                    && (selectedType == nil || item.typeName == selectedType)
                }
                return items.isEmpty ? nil : (site: group.site, items: items)
            }
        }
        // v2.93: within each site's group, best matches first —
        // the site's own fuzzy order buries the exact title, and
        // the per-site browser renders this order verbatim (the
        // aggregated browser also benefits: a group's first
        // entry is its card representative). Arrival order is
        // kept inside a tier via the enumerated offset.
        let kw = lastSearchedKeyword
        return base.map { group in
            (site: group.site, items: group.items.enumerated().sorted { a, b in
                let ta = Self.relevanceTier(a.element.name, keyword: kw)
                let tb = Self.relevanceTier(b.element.name, keyword: kw)
                if ta != tb { return ta < tb }
                return a.offset < b.offset
            }.map(\.element))
        }
    }

    /// Distinct years present in this result set, newest first
    /// (v2.54: normalised — the chips must offer the same year
    /// the merge key and the card subline use).
    private var availableYears: [String] {
        Array(Set(results.flatMap(\.items).map { Self.normalizedYear($0.year) }.filter { !$0.isEmpty }))
            .sorted { (Int($0) ?? 0, $0) > (Int($1) ?? 0, $1) }
    }

    /// Distinct content types present in this result set.
    private var availableTypes: [String] {
        Array(Set(results.flatMap(\.items).map(\.typeName).filter { !$0.isEmpty }))
            .sorted()
    }

    /// Horizontal chip row for the year/type filter. Only rendered
    /// when at least one section has values; each section keeps its
    /// own 全部 chip so either dimension clears independently.
    private var resultFilterBar: some View {
        Group {
            if !availableYears.isEmpty || !availableTypes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if !availableYears.isEmpty {
                            filterChip(label: "全部年份", selected: selectedYear == nil) {
                                selectedYear = nil
                            }
                            ForEach(availableYears, id: \.self) { year in
                                filterChip(label: year, selected: selectedYear == year) {
                                    selectedYear = year
                                }
                            }
                        }
                        if !availableTypes.isEmpty {
                            filterChip(label: "全部类型", selected: selectedType == nil) {
                                selectedType = nil
                            }
                            ForEach(availableTypes, id: \.self) { type in
                                filterChip(label: type, selected: selectedType == type) {
                                    selectedType = type
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func filterChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(label)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? .black : Theme.text.opacity(0.85))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(selected ? Color.white : Theme.glass, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.glassStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// v2.47: the merge key is title + year, not title alone —
    /// v1.42 merged on the bare title, so two different films
    /// sharing a name (remake, same-name series) folded into
    /// one card. Same name + same year merges; a different year
    /// stays its own card; year-less hits group together under
    /// the bare title (their year is unknown, not a mismatch).
    /// v2.54: the year in the key is normalised (see
    /// normalizedYear) — vod_year arrives raw from the source
    /// ("2024", "2024年", "2024-01-01" all occur), and the
    /// unnormalised key split one film into two cards when two
    /// sites spelled its year differently.
    /// v2.64: same name + same year, but one side is confidently
    /// a film and the other confidently a series, splits into two
    /// cards (see titleTypeClass) — and only when every entry in
    /// the group classifies confidently. Any entry with a missing
    /// or ambiguous type vetoes the split, so an untyped hit can
    /// never strand a card on the wrong side. Known residual
    /// risk: a lone mislabelled entry (one site calls a film
    /// "电视剧") forms its own singleton card; the veto rule keeps
    /// that rare, and the card still opens the film.
    private var titleGroups: [TitleGroup] {
        var order: [String] = []
        var map: [String: TitleGroup] = [:]
        for group in filteredResults {
            for item in group.items {
                let key = Self.normalizedTitle(item.name) + "|" + Self.normalizedYear(item.year)
                if map[key] == nil {
                    map[key] = TitleGroup(key: key, title: item.name, year: Self.normalizedYear(item.year), entries: [])
                    order.append(key)
                }
                map[key]?.entries.append((group.site, item))
            }
        }
        var split: [TitleGroup] = []
        for group in order.compactMap({ map[$0] }) {
            let classes = group.entries.map { Self.titleTypeClass($0.item.typeName) }
            guard classes.contains(.movie), classes.contains(.series),
                  !classes.contains(.unknown) else {
                split.append(group)
                continue
            }
            let movieEntries = zip(group.entries, classes).filter { $0.1 == .movie }.map(\.0)
            let seriesEntries = zip(group.entries, classes).filter { $0.1 == .series }.map(\.0)
            split.append(TitleGroup(key: group.key + "|电影", title: group.title,
                                    year: group.year, entries: movieEntries))
            split.append(TitleGroup(key: group.key + "|剧集", title: group.title,
                                    year: group.year, entries: seriesEntries))
        }
        // v2.93: order the cards by relevance to the searched
        // keyword (exact title first), then by how many lines
        // carry the title, then newest year. The enumerated
        // offset is the final tiebreaker so equal cards keep
        // their arrival order instead of shuffling on repaint.
        let kw = lastSearchedKeyword
        return split.enumerated().sorted { a, b in
            let ta = Self.relevanceTier(a.element.title, keyword: kw)
            let tb = Self.relevanceTier(b.element.title, keyword: kw)
            if ta != tb { return ta < tb }
            if a.element.entries.count != b.element.entries.count {
                return a.element.entries.count > b.element.entries.count
            }
            let ya = Int(a.element.year) ?? 0
            let yb = Int(b.element.year) ?? 0
            if ya != yb { return ya > yb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// v2.64: high-confidence movie / series classes for the
    /// same-name-same-year split in titleGroups. The table is
    /// deliberately narrow — only spellings that cannot be the
    /// other class:
    ///
    /// 电影类：含"电影"/"影片"（"电影版" "电影解说"同理）、
    ///   "movie"/"film"，以及带"片"尾的体裁词（"动作片" "喜剧片"
    ///   "剧情片" "科幻片" "恐怖片" "爱情片" "战争片" "悬疑片"
    ///   "动画电影"……）。
    /// 剧集类："tv"/含 "series"（"tv series" "miniseries"）、
    ///   "剧集"，以及带"剧"尾的词（"电视剧" "连续剧" "网剧"
    ///   "国产剧" "欧美剧" "日韩剧" "韩剧" "美剧" "港台剧"……）。
    ///   但"剧"尾有例外——"喜剧" "悲剧" "正剧" "歌剧" "舞剧"
    ///   "闹剧"是体裁词不是剧集，单列排除（自测抓到的真坑：
    ///   "喜剧"以"剧"结尾，裸后缀规则会把它误判成剧集）。
    /// 含糊（unknown，不参与拆分、仍合并）："（无类型）；
    ///   "综艺" "动漫" "纪录片"（"纪录片"虽以"片"结尾、但与
    ///   电影不是一类，单列排除）；"动画片"（口语里电影与剧集
    ///   都叫动画片）；"短剧" "话剧"（以"剧"结尾但不是剧集）；
    ///   裸体裁词（"剧情" "动作" "喜剧"——无片/剧后缀时分不
    ///   清电影还是剧集）；"电影,电视剧"这类两边都沾的复合串
    ///   （多值按 ,，、/｜| 切开逐个判，任一边沾上即含糊）。
    /// 类型来源：站点结果取 type_name（回退 vod_class，纯体
    ///   裁串多半落进含糊）；模块的 mediaType 已在
    ///   moduleTypeName 里转成"电影"/"电视剧"，走同一张表。
    enum TitleTypeClass { case movie, series, unknown }
    static func titleTypeClass(_ typeName: String) -> TitleTypeClass {
        let tokens = typeName.lowercased()
            .split(whereSeparator: { ",，、/｜|".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return .unknown }
        var sawMovie = false, sawSeries = false
        for token in tokens {
            let movie = token.contains("电影") || token.contains("影片")
                || ["movie", "film"].contains(token)
                || (token.hasSuffix("片") && token != "纪录片" && token != "动画片")
            let series = token == "tv" || token == "剧集" || token.contains("series")
                || (token.hasSuffix("剧") && !["短剧", "话剧", "喜剧", "悲剧", "正剧", "歌剧", "舞剧", "闹剧"].contains(token))
            if movie { sawMovie = true }
            if series { sawSeries = true }
        }
        if sawMovie && sawSeries { return .unknown }
        if sawMovie { return .movie }
        if sawSeries { return .series }
        return .unknown
    }

    /// The first 19xx/20xx run inside a raw year string is the
    /// year ("2024年" → "2024", "2024-01-01" → "2024"); a
    /// string with no such run is year-less (""). Module items
    /// already arrive as a four-digit year (releaseDate
    /// .prefix(4)), so this is idempotent for them — sites and
    /// modules now group, filter and display on the same year.
    static func normalizedYear(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "(19|20)\\d{2}", options: .regularExpression) {
            return String(s[range])
        }
        return ""
    }

    static func normalizedTitle(_ name: String) -> String {
        name.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// v2.93: ranking-only normalisation — like normalizedTitle
    /// but also drops the punctuation that sites sprinkle into
    /// the same film's name （蜘蛛侠：英雄重生 / 蜘蛛侠-英雄重生 /
    /// 《蜘蛛侠》…). Deliberately NOT used for the merge key:
    /// titleGroups' key keeps the v2.47–2.64 behaviour, this one
    /// only decides which card floats to the top.
    static func rankingKey(_ name: String) -> String {
        var t = normalizedTitle(name)
        for ch in "：:·・-—–_()（）[]【】《》" {
            t = t.replacingOccurrences(of: String(ch), with: "")
        }
        return t
    }

    /// v2.93: relevance tier of a title against the searched
    /// keyword — the fix for "搜不准、想要的片子不在前面". A
    /// site's own search is a loose fuzzy match, so one query
    /// returns the exact film buried under dozens of near-names,
    /// and both browsers used to render in pure arrival order.
    /// Tiers: 0 exact, 1 title starts with the keyword, 2 title
    /// contains it, 3 the keyword contains the title (the user
    /// typed extra words — a year, 国语， 完整版…), 4 the rest
    /// of the fuzzy haul.
    static func relevanceTier(_ name: String, keyword: String) -> Int {
        let t = rankingKey(name)
        let k = rankingKey(keyword)
        guard !k.isEmpty, !t.isEmpty else { return 4 }
        if t == k { return 0 }
        if t.hasPrefix(k) { return 1 }
        if t.contains(k) { return 2 }
        if k.contains(t) { return 3 }
        return 4
    }

    private var aggregatedBrowser: some View {
        HStack(alignment: .top, spacing: 0) {
            if showSiteFilter { siteRail }
            ScrollView(showsIndicators: false) {
                moduleResultsSection
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(titleGroups) { group in
                        Button {
                            Haptics.tap()
                            selectedTitleGroup = group
                        } label: {
                            SearchPosterCell(
                                item: group.representative,
                                badge: group.entries.count > 1 ? "\(group.entries.count) 条线" : group.entries[0].site.name)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .sheet(item: $selectedTitleGroup) { group in
            NavigationStack {
                // Entries are keyed by list position, not site key:
                // one site can return the same title twice, and two
                // rows sharing an id break the List (v2.47).
                List(Array(group.entries.enumerated()), id: \.offset) { pair in
                    let entry = pair.element
                    NavigationLink {
                        destination(for: entry.site, item: entry.item)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.site.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Theme.text)
                                if !entry.item.remarks.isEmpty {
                                    Text(entry.item.remarks)
                                        .font(.caption)
                                        .foregroundStyle(Theme.textDim)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(Theme.textDim)
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(AmbientBackground(imageURL: nil))
                .navigationTitle(group.year.isEmpty ? group.title : "\(group.title)（\(group.year)）")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    /// The groups the poster grid shows: everything, or just the
    /// site picked on the rail — after the year/type filter.
    private var visibleGroups: [(site: TVBoxConfig.Site, items: [VodItem])] {
        guard let key = selectedSiteKey else { return filteredResults }
        return filteredResults.filter { $0.site.key == key }
    }

    /// Results browser (reference layout): a site rail on the
    /// left — 全部 with the (done/total) progress, then one row
    /// per site that found something, with an orange count badge —
    /// and a two-column poster grid on the right. In 全部 mode
    /// each poster carries its site name as an orange badge; in
    /// single-site mode the badge falls back to the item's remarks.
    private var resultsBrowser: some View {
        HStack(alignment: .top, spacing: 0) {
            if showSiteFilter { siteRail }
            ScrollView(showsIndicators: false) {
                moduleResultsSection
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(visibleGroups, id: \.site.id) { group in
                        ForEach(group.items) { item in
                            NavigationLink {
                                destination(for: group.site, item: item)
                            } label: {
                                SearchPosterCell(
                                    item: item,
                                    badge: selectedSiteKey == nil ? group.site.name : item.remarks)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
    }

    /// Module result groups (v2.34): one collapsible group
    /// per module, rendered ABOVE the site poster grid inside
    /// the same ScrollView, so the whole result page scrolls
    /// as one. Cards reuse SearchPosterCell (same poster
    /// layout and orange badge as site results — the badge
    /// carries the module title, the site name's equivalent);
    /// tapping one opens FWDDetailView on the module's own
    /// chain (loadDetail → loadResource), no new page type.
    /// Hidden when a single site is picked on the rail: the
    /// rail lists sites only, and modules belong to 全部.
    /// Rows use the enumerated index as id: module items
    /// sometimes arrive with an empty id, and two empty ids
    /// would collide under Identifiable.
    /// The module section shows in 全部 mode whenever modules
    /// answered — with hits, or with only empty answers (the
    /// folded "模块无结果" row still tells the user the module
    /// phase actually ran).
    private var showModuleSection: Bool {
        selectedSiteKey == nil && (!moduleResults.isEmpty || !moduleEmpty.isEmpty)
    }

    @ViewBuilder
    private var moduleResultsSection: some View {
        if showModuleSection {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(moduleResults.enumerated()), id: \.element.record.id) { _, group in
                    let collapsed = collapsedModules.contains(group.record.id)
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            Haptics.selection()
                            withAnimation(Theme.animQuick) {
                                if collapsed { collapsedModules.remove(group.record.id) }
                                else { collapsedModules.insert(group.record.id) }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.stack.3d.up")
                                    .font(.caption)
                                    .foregroundStyle(Theme.accent)
                                Text("模块 · \(group.record.meta.localized(group.record.meta.title.isEmpty ? group.record.id : group.record.meta.title))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text("\(group.items.count)")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.orange, in: Capsule())
                                Spacer()
                                Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Theme.textDim)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if !collapsed {
                            LazyVGrid(columns: gridColumns, spacing: 14) {
                                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                                    NavigationLink {
                                        FWDDetailView(record: group.record, item: item)
                                    } label: {
                                        SearchPosterCell(
                                            item: vodItem(from: item),
                                            badge: group.record.meta.localized(group.record.meta.title.isEmpty ? group.record.id : group.record.meta.title))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                // Modules that answered with zero results fold
                // away here (v1.96 pattern, module edition):
                // folded by default, tap to see their names.
                if !moduleEmpty.isEmpty {
                    Button {
                        Haptics.selection()
                        withAnimation(Theme.animQuick) { showModuleEmpty.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Text("模块无结果")
                                .font(.caption.weight(showModuleEmpty ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(moduleEmpty.count)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.gray, in: Capsule())
                            Image(systemName: showModuleEmpty ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.textDim)
                        }
                        .foregroundStyle(Theme.text.opacity(0.85))
                        .padding(.horizontal, 8).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showModuleEmpty {
                        ForEach(moduleEmpty) { record in
                            Text(record.meta.localized(record.meta.title.isEmpty ? record.id : record.meta.title))
                                .font(.caption)
                                .foregroundStyle(Theme.textDim)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
    }

    private var siteRail: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 2) {
                railRow(title: "全部",
                        badge: nil,
                        countText: "(\(searchDoneCount)/\(searchTotalCount))",
                        selected: selectedSiteKey == nil) {
                    selectedSiteKey = nil
                }
                ForEach(results, id: \.site.id) { group in
                    railRow(title: group.site.name,
                            badge: "\(group.items.count)",
                            countText: nil,
                            selected: selectedSiteKey == group.site.key) {
                        selectedSiteKey = group.site.key
                    }
                }
                // 无结果站点自动折叠（v1.96）：有响应但 0 结果的站
                // 收进这一区，默认折叠只露一行计数，点按展开看站名。
                // 超时/失败的站不进这里，仍只计入底部汇总。
                if !emptySites.isEmpty {
                    Divider().background(Theme.textDim.opacity(0.3))
                        .padding(.vertical, 4)
                    Button {
                        Haptics.selection()
                        withAnimation(Theme.animQuick) { showEmptySites.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Text("无结果")
                                .font(.caption.weight(showEmptySites ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(emptySites.count)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.gray, in: Capsule())
                            Image(systemName: showEmptySites ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.textDim)
                        }
                        .foregroundStyle(Theme.text.opacity(0.85))
                        .padding(.horizontal, 8).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showEmptySites {
                        ForEach(emptySites) { site in
                            Text(site.name)
                                .font(.caption)
                                .foregroundStyle(Theme.textDim)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .frame(width: 118)
    }

    private func railRow(title: String, badge: String?, countText: String?,
                         selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                if let countText {
                    Text(countText).font(.caption2).monospacedDigit()
                }
                Spacer(minLength: 0)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.orange, in: Capsule())
                }
            }
            .foregroundStyle(selected ? .white : Theme.text.opacity(0.85))
            .padding(.horizontal, 8).padding(.vertical, 9)
            .background(selected ? Color.blue : Color.clear,
                        in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func hint(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.subheadline).foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center).padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func destination(for site: TVBoxConfig.Site, item: VodItem) -> some View {
        let parses = parsesByKey[site.key] ?? config?.parses ?? []
        switch probedKinds[site.key] ?? site.kind {
        case .spiderPY:
            PyDetailLoaderView(site: site, item: item, parses: parses)
        case .spiderJAR:
            JarDetailLoaderView(site: site, item: item, parses: parses,
                                jar: jarURLByKey[site.key] ?? searchJarURL)
        case .spiderJS, .drpyJS:
            JSDetailLoaderView(site: site, item: item,
                               ruleRef: (try? JSSiteBrowseView.resolveRuleRef(site)) ?? "",
                               parses: parses)
        default:
            DetailLoaderView(site: site, item: item, parses: parses)
        }
    }

    /// Race work against a deadline: one dead or crawling site must
    /// not stall the whole search (the old serial run could sit on a
    /// single host for a minute and look exactly like "broken").
    private func withTimeout<T>(_ seconds: Double,
                                _ work: @escaping () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Timeout race that keeps the error: withTimeout() alone turns
    /// every failure into a bare nil, which is why "search finds
    /// nothing" was undiagnosable from the user's side.
    private func withTimeoutError<T>(_ seconds: Double,
                                     _ work: @escaping () async -> Result<T, Error>) async -> Result<T, Error>? {
        await withTaskGroup(of: Result<T, Error>?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func shortError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain || ns.domain.contains("JSON") {
            return "返回内容不是 JSON（可能被站方拦截）"
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "请求超时"
            case .notConnectedToInternet, .networkConnectionLost: return "网络不通"
            case .cannotFindHost, .dnsLookupFailed: return "域名解析失败"
            case .badServerResponse: return "服务器返回错误状态"
            default: return "网络错误"
            }
        }
        // v2.64: CFNetwork 报错有时走自己的域名、不进上面的
        // URLError 分支，但错误码与 URLError 是同一套数字。
        if ns.domain.contains("CFNetwork") {
            switch ns.code {
            case -1001: return "请求超时"
            case -1009: return "网络不通"
            case -1005: return "网络连接中断"
            case -1003: return "域名解析失败"
            case -1200, -1201, -1202: return "证书或安全连接失败"
            case -1011: return "服务器返回错误状态"
            default: break
            }
        }
        // v2.64: 这条尾巴以前直接返回 localizedDescription，
        // 桥接 / POSIX / 解码类失败的原文是英文（"Connection
        // reset by peer"、"The certificate for this server is
        // invalid"），直接露在搜索失败汇总里。先把常见英文形
        // 态翻成中文；已经是中文的原文原样过；认不出的保留原
        // 文、前面加中文前缀——失败行不再裸露英文。
        let text = ns.localizedDescription
        if text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return text.count > 42 ? String(text.prefix(42)) + "…" : text
        }
        let lower = text.lowercased()
        if lower.contains("timed out") || lower.contains("timeout") { return "请求超时" }
        if lower.contains("connection reset") || lower.contains("broken pipe") { return "连接被对方断开" }
        if lower.contains("connection refused") { return "连接被拒绝" }
        if lower.contains("certificate") || lower.contains("ssl") || lower.contains("secure connection") {
            return "证书或安全连接失败"
        }
        if lower.contains("cancelled") || lower.contains("canceled") { return "已取消" }
        if lower.contains("not connected") || lower.contains("no internet") || lower.contains("offline") {
            return "网络不通"
        }
        if lower.contains("cannot find host") || lower.contains("dns") || lower.contains("host not found")
            || lower.contains("name or service not known") {
            return "域名解析失败"
        }
        if lower.contains("too many requests") || lower.contains(" 429") { return "请求过于频繁" }
        if lower.contains("unauthorized") || lower.contains(" 401") { return "未授权（需登录）" }
        if lower.contains("forbidden") || lower.contains(" 403") { return "访问被拒绝" }
        if lower.contains("not found") || lower.contains(" 404") { return "资源不存在" }
        if lower.contains("server error") || lower.contains("bad gateway") || lower.contains("service unavailable")
            || lower.contains(" 500") || lower.contains(" 502") || lower.contains(" 503") {
            return "服务器错误"
        }
        if lower.contains("decod") || lower.contains("isn't in the correct format")
            || lower.contains("couldn't be read") || lower.contains("invalid data") {
            return "返回内容无法解析"
        }
        if lower.contains("interrupted") || lower.contains("connection was lost")
            || lower.contains("lost connection") {
            return "网络连接中断"
        }
        let kept = text.count > 34 ? String(text.prefix(34)) + "…" : text
        return "搜索失败：" + kept
    }

    /// A deadline a blocked bridge call cannot ignore: task-group
    /// races still wait for a child stuck in a synchronous Python/JS
    /// call, which is how a search could hang forever. The loser is
    /// abandoned (it finishes or dies in the background).
    private func hardTimeout(_ seconds: Double,
                             _ work: @escaping @Sendable () async -> [VodItem]?) async -> [VodItem]? {
        await withCheckedContinuation { cont in
            let box = ResumeBox(cont)
            Task.detached { box.resume(await work()) }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                box.resume(nil)
            }
        }
    }

    // MARK: Pinyin-initial suggestions (v2.97)

    /// Letters/digits only, 2–24 chars, at least one letter:
    /// QYN, SHWJ, LLDQ2. Chinese input never qualifies, so
    /// the normal search path is untouched.
    private static func isInitialsQuery(_ kw: String) -> Bool {
        guard kw.count >= 2, kw.count <= 24 else { return false }
        var hasLetter = false
        for scalar in kw.unicodeScalars {
            if (65...90).contains(scalar.value) || (97...122).contains(scalar.value) {
                hasLetter = true
            } else if !(48...57).contains(scalar.value) {
                return false
            }
        }
        return hasLetter
    }

    /// Pinyin initials of a Chinese title via the system
    /// transliterator (庆余年 → qyn) — no bundled table.
    /// Non-Chinese words contribute their first letter, digits
    /// pass through (流浪地球2 → lldq2).
    private static func pinyinInitials(of title: String) -> String {
        let mutable = NSMutableString(string: title)
        CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        var initials = ""
        for word in (mutable as String).split(separator: " ") {
            if let first = word.first, first.isLetter || first.isNumber {
                initials.append(first)
            }
        }
        return initials.lowercased()
    }

    private func scheduleSuggestions(_ newValue: String) {
        suggestTask?.cancel()
        let kw = newValue.trimmingCharacters(in: .whitespaces)
        guard Self.isInitialsQuery(kw) else {
            suggestions = []
            return
        }
        let lower = kw.lowercased()
        // Local first: recents + hot titles whose initials
        // start with the query — zero latency, works offline.
        var local: [String] = []
        for title in recents + hotTitles
        where Self.pinyinInitials(of: title).hasPrefix(lower)
            && !local.contains(title) {
            local.append(title)
        }
        suggestions = Array(local.prefix(8))
        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let online = await Self.fetchOnlineSuggestions(lower)
            guard !Task.isCancelled,
                  keyword.trimmingCharacters(in: .whitespaces)
                      .lowercased() == lower else { return }
            var merged = local
            for title in online where !merged.contains(title) {
                merged.append(title)
            }
            suggestions = Array(merged.prefix(10))
        }
    }

    /// iQiyi suggest first (its index is film/TV-shaped and
    /// answers initials directly), Bilibili when iQiyi is
    /// empty or unreachable. Noise suffixes (免费全集 etc.)
    /// are trimmed; failures just leave the local matches.
    private static func fetchOnlineSuggestions(_ query: String) async -> [String] {
        let noise = ["免费全集", "全集免费", "在线观看", "免费观看",
                     "高清完整版", "完整版免费", "大结局", "剧情介绍"]
        func clean(_ raw: [String]) -> [String] {
            var out: [String] = []
            for name in raw {
                var title = name.trimmingCharacters(in: .whitespaces)
                for suffix in noise where title.hasSuffix(suffix) {
                    title = String(title.dropLast(suffix.count))
                }
                if !title.isEmpty, !out.contains(title) { out.append(title) }
            }
            return out
        }
        func getJSON(_ urlString: String) async -> [String: Any]? {
            guard let url = URL(string: urlString) else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 2.5
            guard let (data, _) = try? await URLSession.shared.data(for: request)
            else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        if let root = await getJSON(
                "https://suggest.video.iqiyi.com/?key=\(query)&platform=11&rltnum=10"),
           let data = root["data"] as? [[String: Any]] {
            let names = clean(data.compactMap { $0["name"] as? String })
            if !names.isEmpty { return names }
        }
        if let root = await getJSON(
                "https://s.search.bilibili.com/main/suggest?term=\(query)"),
           let result = root["result"] as? [String: Any],
           let tags = result["tag"] as? [[String: Any]] {
            return clean(tags.compactMap {
                ($0["name"] as? String) ?? ($0["value"] as? String)
            })
        }
        return []
    }

    @ViewBuilder
    private var suggestionRow: some View {
        if !suggestions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Image(systemName: "textformat.abc")
                        .font(.caption)
                        .foregroundStyle(Theme.textDim)
                    ForEach(suggestions, id: \.self) { title in
                        Button {
                            keyword = title
                            suggestions = []
                            beginSearch()
                        } label: {
                            Text(title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                                .padding(.horizontal, 13).padding(.vertical, 7)
                                .background(Theme.glass, in: Capsule())
                                .overlay(Capsule().strokeBorder(
                                    Theme.glassStroke, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
            .padding(.vertical, 6)
        }
    }

    /// 300 ms debounce on keyword input (F2): wait for a pause in
    /// typing, then search. Each keystroke cancels the pending
    /// task, so only the final keyword is searched; a search
    /// already running is waited out briefly (up to ~3 s) before
    /// starting the new one, so the debounced search is not lost
    /// to run()'s `searching` guard — past the wait the fallback
    /// is the same as a manual submit (cancel + restart).
    private func scheduleDebouncedSearch(_ newValue: String) {
        debounceTask?.cancel()
        let kw = newValue.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        // v2.97: pinyin-initial input (QYN) is almost never
        // a literal site keyword — give the suggestion chips
        // time to land and be tapped before burning a
        // cross-line search on the initials themselves.
        let initialsLike = Self.isInitialsQuery(kw)
        debounceTask = Task {
            try? await Task.sleep(
                nanoseconds: initialsLike ? 900_000_000 : 300_000_000)
            guard !Task.isCancelled else { return }
            if initialsLike, !suggestions.isEmpty,
               keyword.trimmingCharacters(in: .whitespaces) == kw {
                return
            }
            var waited = 0
            while searching && waited < 20 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if Task.isCancelled { return }
                waited += 1
            }
            guard !Task.isCancelled else { return }
            let current = keyword.trimmingCharacters(in: .whitespaces)
            guard current == kw, !current.isEmpty, current != lastSearchedKeyword else { return }
            beginSearch()
        }
    }

    /// All search entry points funnel here so the run is tracked
    /// and the 停止 button can actually cancel it.
    private func beginSearch() {
        Haptics.tap()
        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = Task { await run() }
    }

    private func stopSearch() {
        searchTask?.cancel()
        if searching { progressText = "正在停止…" }
    }

    /// Main-actor isolated on purpose: every @State write below
    /// (results, progressText, probedKinds…) then lands on the main
    /// actor the moment a site answers, so each site's section
    /// paints immediately instead of waiting for a later redraw.
    /// The bridge/HTTP calls it awaits are nonisolated and still
    /// run off the main actor.
    @MainActor
    private func run() async {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty, !searching else { return }
        lastSearchedKeyword = kw
        saveRecent(kw)
        searching = true
        searched = false
        results = []
        failureNote = ""
        finalNote = ""
        probedKinds = [:]
        selectedSiteKey = nil
        selectedYear = nil
        selectedType = nil
        emptySites = []
        showEmptySites = false
        moduleResults = []
        moduleEmpty = []
        showModuleEmpty = false
        collapsedModules = []
        searchDoneCount = 0
        searchTotalCount = 0
        // v2.31: warm the active line before the jar phase starts
        // (fire-and-forget, 10-minute TTL in warmLine) — search
        // previously never warmed, so its first jar call paid the
        // cold-proxy wake on the two-attempt budget while browse
        // and detail both warm on appear.
        if JarProxyClient.configured { JarProxyClient.warmActiveLine() }
        // Searchable py/JS pools: the active line's spider sites PLUS
        // every imported single-file py/JS line in the library —
        // those live as their own lines, and the user expects the
        // files they imported to be searched too.
        var pyPool = pySites
        var jsPool = jsSites
        var parseMap: [String: [TVBoxConfig.Parse]] = [:]
        for site in (config?.sites ?? []) { parseMap[site.key] = config?.parses ?? [] }
        let activeID = ConfigLibrary.activeID()
        for entry in ConfigLibrary.entries() where entry.id != activeID
            && (entry.sourceURL.hasPrefix("py-import://") || entry.sourceURL.hasPrefix("js-import://")) {
            guard let cfg = ConfigLibrary.load(id: entry.id) else { continue }
            for site in cfg.sites where site.searchable != 0 {
                parseMap[site.key] = cfg.parses
                if site.kind == .spiderPY, !pyPool.contains(where: { $0.key == site.key }) {
                    pyPool.append(site)
                }
                if site.kind == .spiderJS || site.kind == .drpyJS,
                   !jsPool.contains(where: { $0.key == site.key }) {
                    jsPool.append(site)
                }
            }
        }
        // Jar sites join in when a proxy is set: the active line
        // first, then every other full config line in the library —
        // each line resolves its OWN spider jar, and results keep a
        // per-site jar map so details open against the right jar.
        var jarPool: [TVBoxConfig.Site] = []
        var jarMap: [String: String] = [:]
        var activeJar = ""
        if JarProxyClient.configured {
            if let resolved = JarProxyClient.jarURL(from: config) {
                activeJar = resolved
                for site in (config?.sites ?? []) where site.kind == .spiderJAR && site.searchable != 0 {
                    jarMap[site.key] = resolved
                    jarPool.append(site)
                }
            }
            for entry in ConfigLibrary.entries() where entry.id != activeID
                && !entry.sourceURL.hasPrefix("py-import://") && !entry.sourceURL.hasPrefix("js-import://") {
                if jarPool.count >= 130 { break }
                guard let cfg = ConfigLibrary.load(id: entry.id),
                      let resolved = JarProxyClient.jarURL(from: cfg, base: entry.sourceURL) else { continue }
                for site in cfg.sites where site.kind == .spiderJAR && site.searchable != 0 {
                    if jarMap[site.key] == nil {
                        jarMap[site.key] = resolved
                        jarPool.append(site)
                        if parseMap[site.key] == nil { parseMap[site.key] = cfg.parses }
                    }
                }
            }
        }
        searchJarURL = activeJar
        jarURLByKey = jarMap
        parsesByKey = parseMap
        // .unknown type-3 sites (tokenised subscription apis) sit in
        // no kind pool; they are sniffed after the CMS phase and join
        // the py/JS pools with their probed kind.
        let unknownPool = probeableSites.filter { site in
            !pyPool.contains { $0.key == site.key } && !jsPool.contains { $0.key == site.key }
        }
        // Modules with a search entry join as their own pool
        // (v2.34): they run after the site pools so a slow
        // module can never delay the fast site results, and
        // they count in the same (done/total) progress.
        let modulePool = FWDStore.records().filter { $0.meta.searchFunction != nil }
        let total = cmsSites.count + pyPool.count + jsPool.count + jarPool.count + unknownPool.count + modulePool.count
        searchTotalCount = total
        var done = 0
        var responded = 0
        /// v2.75 计数口径（Rex 差距清单三版「既定口径」落
        /// 地）：只记实际试过的站。`responded` = 实际发出
        /// 搜索并收到回答的来源数（含零结果回答——回答了
        /// 就是有响应）；`tried` = 实际试过的来源数；熔断
        /// 跳过的站与嗅探不出类型的站从未试过，不进 tried、
        /// 不进 responded、不进 errorSamples。底部汇总的分
        /// 母是 tried 不是 total，否则跳过的站会被算成
        /// 「超时或失败」。`total` 只用于进度（done/total）
        /// 与「未试」数（total − tried）。嗅探本身不是一次
        /// 搜索尝试：unknown 站只有嗅出类型、进了 py/JS 池
        /// 并真正搜过，才进 tried。
        var tried = 0
        var out: [(site: TVBoxConfig.Site, items: [VodItem])] = []
        /// Sites that answered with zero results (v1.96): streamed
        /// into `emptySites` as they answer, so the rail's folded
        /// 无结果 section grows live instead of only at the end.
        var empty: [TVBoxConfig.Site] = []
        // Per-category tallies: a whole category failing must be
        // sayable in the final note, not hidden in the global count.
        var catTried: [String: Int] = [:]
        var catResponded: [String: Int] = [:]
        var poolNotes: [String] = []

        func foundCount() -> Int { out.reduce(0) { $0 + $1.items.count } }
        func statusLine(_ prefix: String) -> String {
            "\(prefix) · 已找到 \(foundCount()) 部 · 已搜 \(done)/\(total) 站"
        }
        /// v2.22: the per-answer tick used to drop the phase name,
        /// so during the long CMS phase the status line read only
        /// "已找到 N 部 · 已搜 d/t 站" — the user could not tell
        /// which pool was being searched. Every phase now sets
        /// phasePrefix before it starts; tick() keeps it.
        var phasePrefix = "正在搜 CMS 站"
        func tick() {
            done += 1
            searchDoneCount = done
            progressText = "\(phasePrefix) · 已找到 \(foundCount()) 部 · 已搜 \(done)/\(total) 站"
        }

        // CMS sites are independent HTTP calls: search them in
        // parallel — but bounded (12 at a time). The old code fired
        // every CMS site at once, which on a 100+ site config opened
        // a hundred simultaneous connections and spiked memory and
        // socket pressure for no speed gain past a dozen. Results
        // still stream in as each site answers (results = out per
        // arrival), so the first hits reach the screen just as fast.
        let cms = cmsSites
        var errorSamples: [String] = []
        await withTaskGroup(of: (TVBoxConfig.Site, Result<[VodItem], Error>?).self) { group in
            /// Main-actor isolated: it touches @State (results /
            /// emptySites) and the main-actor local tick(). A plain
            /// nested func here inherits no isolation from the
            /// enclosing function, so calling tick() from it was a
            /// hard error (#266); callers await into it instead.
            @MainActor func handleResult(_ site: TVBoxConfig.Site, _ raced: Result<[VodItem], Error>?) {
                // v2.75：每一次 handleResult 对应一次实际尝试
                // （成功／失败／12 秒超时都算试过），tried 在
                // 此处记；responded 只在收到回答时记。
                // v2.84：catTried 同样按实际尝试记——旧代码在
                // 池子起跑前就把 CMS 全数写死，搜索中途停止
                // 时「CMS 类 N 个站全部无响应」会把根本没试
                // 过的站也算进去。
                tried += 1
                catTried["CMS", default: 0] += 1
                switch raced {
                case .success(let items):
                    responded += 1
                    catResponded["CMS", default: 0] += 1
                    if !items.isEmpty {
                        out.append((site, items))
                        results = out
                    } else {
                        empty.append(site)
                        emptySites = empty
                    }
                case .failure(let error):
                    if errorSamples.count < 3 {
                        errorSamples.append("\(site.name)：\(shortError(error))")
                    }
                case nil:
                    if errorSamples.count < 3 {
                        errorSamples.append("\(site.name)：12 秒超时")
                    }
                }
                tick()
            }
            var pending = 0
            for site in cms {
                if Task.isCancelled { break }
                group.addTask {
                    let raced = await withTimeoutError(12) {
                        do { return .success(try await CMSClient(site: site).search(keyword: kw)) }
                        catch { return .failure(error) }
                    }
                    return (site, raced)
                }
                pending += 1
                if pending >= 12, let next = await group.next() {
                    await handleResult(next.0, next.1)
                    pending -= 1
                }
            }
            if Task.isCancelled { group.cancelAll() }
            for await (site, raced) in group {
                if Task.isCancelled { group.cancelAll(); break }
                await handleResult(site, raced)
            }
        }
        // Sniff the .unknown subscription sites (same probe the
        // browse page uses, same cache): CMS results are already on
        // screen by now, so this never delays the fast category.
        // v2.22: the sniff used to run serially — one dead unknown
        // site cost up to 6 s before any py/JS search could start,
        // and a config with several of them stalled the whole run
        // for close to a minute. Sniff up to 6 at a time now (same
        // bounded pattern as the CMS phase); pool appends stay on
        // the main actor — the group only returns (site, kind)
        // pairs. v2.84: a sniffed site that joins a pool is
        // ticked when it is actually searched, NOT here — ticking
        // here too counted it twice and pushed done past total
        // (e.g. "已搜 105/100 站"). Only sites that go no
        // further (unidentified, or a kind with no search pool)
        // tick at sniff time.
        if !Task.isCancelled {
            phasePrefix = "正在识别站点类型"
            await withTaskGroup(of: (TVBoxConfig.Site, TVBoxConfig.Site.Kind?).self) { group in
                var pending = 0
                for site in unknownPool {
                    if Task.isCancelled { break }
                    group.addTask {
                        let kind = await withTimeout(6) { await SiteBrowseView.sniffKind(for: site) } ?? nil
                        return (site, kind)
                    }
                    pending += 1
                    if pending >= 6, let next = await group.next() {
                        var joinedPool = false
                        if let kind = next.1 {
                            probedKinds[next.0.key] = kind
                            if kind == .spiderPY { pyPool.append(next.0); joinedPool = true }
                            else if kind == .spiderJS { jsPool.append(next.0); joinedPool = true }
                        }
                        pending -= 1
                        if !joinedPool { tick() }
                    }
                }
                if Task.isCancelled { group.cancelAll() }
                for await next in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    var joinedPool = false
                    if let kind = next.1 {
                        probedKinds[next.0.key] = kind
                        if kind == .spiderPY { pyPool.append(next.0); joinedPool = true }
                        else if kind == .spiderJS { jsPool.append(next.0); joinedPool = true }
                    }
                    if !joinedPool { tick() }
                }
            }
        }
        // The py and JS bridges each hold ONE loaded site on ONE
        // serial queue, so their searches run serially under a HARD
        // deadline (see hardTimeout). Circuit breaker: if one spider
        // wedges the bridge's serial queue synchronously, EVERY
        // later site on that bridge can only ever time out — after
        // 3 misses in a row, skip the rest of that pool instead of
        // burning 15 s per site on a dead queue.
        // Health ordering (v1.40): sites with a proven record
        // answer first; chronic failures sink to the back of
        // their serial pool instead of eating the front of it.
        pyPool.sort {
            SiteHealth.score(PySiteBrowseView.healthKey(for: $0))
                > SiteHealth.score(PySiteBrowseView.healthKey(for: $1))
        }
        var pyMisses = 0
        phasePrefix = "正在搜 py 站"
        for (index, site) in pyPool.enumerated() {
            if Task.isCancelled { break }
            if pyMisses >= 3 {
                poolNotes.append("py 站连续 3 个超时或失败，疑似 Python 运行时被某个站点卡住，已跳过剩余 \(pyPool.count - index) 个 py 站（逐站打开不受影响）")
                done += pyPool.count - index
                break
            }
            catTried["py", default: 0] += 1
            tried += 1 // v2.75：实际尝试才记；熔断 break 在此行之前，不进 tried
            progressText = statusLine("正在搜 py 站：\(site.name)")
            let items = await hardTimeout(15) { await searchPy(site, keyword: kw) }
            if let items {
                pyMisses = 0
                responded += 1
                catResponded["py", default: 0] += 1
                if !items.isEmpty { out.append((site, items)); results = out }
                else { empty.append(site); emptySites = empty }
            } else {
                pyMisses += 1
                // v2.54: a py miss used to vanish into the bare
                // responded count — the CMS phase is the only one
                // that named its failures. Same cap (3) and the
                // same samples list, so the zero-result note and
                // the final note can name the dead sites.
                if errorSamples.count < 3 {
                    errorSamples.append("\(site.name)：15 秒超时或失败")
                }
            }
            tick()
        }
        var jsMisses = 0
        phasePrefix = "正在搜 JS 站"
        for (index, site) in jsPool.enumerated() {
            if Task.isCancelled { break }
            if jsMisses >= 3 {
                poolNotes.append("JS 站连续 3 个超时或失败，疑似 JS 运行时被某个站点卡住，已跳过剩余 \(jsPool.count - index) 个 JS 站（逐站打开不受影响）")
                done += jsPool.count - index
                break
            }
            catTried["JS", default: 0] += 1
            tried += 1 // v2.75：实际尝试才记；熔断 break 在此行之前，不进 tried
            progressText = statusLine("正在搜 JS 站：\(site.name)")
            let items = await hardTimeout(15) { await searchJS(site, keyword: kw) }
            if let items {
                jsMisses = 0
                responded += 1
                catResponded["JS", default: 0] += 1
                if !items.isEmpty { out.append((site, items)); results = out }
                else { empty.append(site); emptySites = empty }
            } else {
                jsMisses += 1
                if errorSamples.count < 3 {
                    errorSamples.append("\(site.name)：15 秒超时或失败")
                }
            }
            tick()
        }
        let orderedJarPool = jarPool.sorted {
            SiteHealth.score("jar:" + $0.key) > SiteHealth.score("jar:" + $1.key)
        }
        // v2.22: the jar pool had no circuit breaker — py/JS skip
        // the rest after 3 straight misses, but a hung JarProxy
        // used to cost every jar site its full 25 s hard timeout,
        // up to 130 sites in a row. Same rule as the other pools.
        var jarMisses = 0
        phasePrefix = "正在搜 Jar 站"
        for (index, site) in orderedJarPool.enumerated() {
            if Task.isCancelled { break }
            if jarMisses >= 3 {
                poolNotes.append("Jar 站连续 3 个超时或失败，疑似 JarProxy 被某个站点卡住，已跳过剩余 \(orderedJarPool.count - index) 个 Jar 站（逐站打开不受影响）")
                done += orderedJarPool.count - index
                break
            }
            catTried["Jar", default: 0] += 1
            tried += 1 // v2.75：实际尝试才记；熔断 break 在此行之前，不进 tried
            progressText = statusLine("正在搜 Jar 站：\(site.name)")
            let items = await hardTimeout(25) { await searchJar(site, jar: jarMap[site.key] ?? activeJar, keyword: kw) }
            if let items {
                jarMisses = 0
                responded += 1
                catResponded["Jar", default: 0] += 1
                if !items.isEmpty { out.append((site, items)); results = out }
                else { empty.append(site); emptySites = empty }
            } else {
                jarMisses += 1
                if errorSamples.count < 3 {
                    errorSamples.append("\(site.name)：25 秒超时或失败")
                }
            }
            tick()
        }
        // Module search (v2.34): imported modules with a
        // searchFunction run here, serially, one hard 15 s
        // deadline each — the same timeout and circuit-breaker
        // rule as the py/JS pools (3 straight misses skips the
        // rest). Each module is isolated: its throw/timeout
        // only costs that module, never the page. Results
        // stream into moduleResults per answer, same as sites.
        var modOut: [(record: FWDRecord, items: [FWDItem])] = []
        var modEmpty: [FWDRecord] = []
        var moduleMisses = 0
        phasePrefix = "正在搜模块"
        for (index, record) in modulePool.enumerated() {
            if Task.isCancelled { break }
            if moduleMisses >= 3 {
                poolNotes.append("模块连续 3 个超时或失败，疑似某个模块卡住了 JS 运行时，已跳过剩余 \(modulePool.count - index) 个模块（逐个打开模块不受影响）")
                done += modulePool.count - index
                break
            }
            catTried["模块", default: 0] += 1
            tried += 1 // v2.75：实际尝试才记；熔断 break 在此行之前，不进 tried
            progressText = statusLine("正在搜模块：\(record.meta.localized(record.meta.title.isEmpty ? record.id : record.meta.title))")
            let items = await hardTimeoutFWD(15) { await searchModule(record, keyword: kw) }
            if let items {
                moduleMisses = 0
                responded += 1
                catResponded["模块", default: 0] += 1
                if !items.isEmpty {
                    modOut.append((record, items))
                    moduleResults = modOut
                    // First group starts expanded, the rest
                    // collapsed (spec: 默认展开第一组). v2.54:
                    // only the new group is folded in — the old
                    // code recomputed the whole set on every
                    // answer, wiping a manual collapse as soon
                    // as the next module streamed in.
                    if modOut.count > 1 { collapsedModules.insert(record.id) }
                } else {
                    modEmpty.append(record)
                    moduleEmpty = modEmpty
                }
            } else {
                moduleMisses += 1
                if errorSamples.count < 3 {
                    errorSamples.append("\(record.meta.localized(record.meta.title.isEmpty ? record.id : record.meta.title))：15 秒超时或失败")
                }
            }
            tick()
        }
        var catNotes: [String] = []
        for (label, key) in [("CMS", "CMS"), ("py", "py"), ("JS", "JS"), ("Jar", "Jar"), ("模块", "模块")] {
            let triedInCat = catTried[key] ?? 0
            if triedInCat > 0 && (catResponded[key] ?? 0) == 0 {
                catNotes.append("\(label) 类 \(triedInCat) 个\(label == "模块" ? "模块" : "站")全部无响应")
            }
        }
        catNotes += poolNotes
        // v2.75：分母是 tried（实际试过），不是 total——
        // 熔断跳过与嗅探未识别的来源从未试过，算进「超时
        // 或失败」是错账；它们单列为「未试」（skipped =
        // total − tried）。已停止时不单列：剩余来源是没
        // 轮到，不是熔断跳过或无法识别。
        let skipped = total - tried
        let hits = out.reduce(0) { $0 + $1.items.count } + modOut.reduce(0) { $0 + $1.items.count }
        if out.isEmpty && modOut.isEmpty {
            failureNote = "共试了 \(tried) 个来源，\(responded) 个有响应、\(tried - responded) 个超时或失败"
            if skipped > 0 && !Task.isCancelled {
                failureNote += "；另有 \(skipped) 个未试（熔断跳过或无法识别类型）"
            }
            failureNote += "；换个片名或换条线路试试"
            if !errorSamples.isEmpty {
                failureNote += "\n" + errorSamples.joined(separator: "\n")
            }
        }
        finalNote = (Task.isCancelled ? "已停止 · " : "")
            + "搜完 \(tried) 个来源 · \(responded) 个有响应 · 命中 \(hits) 条"
        if skipped > 0 && !Task.isCancelled {
            finalNote += " · \(skipped) 个未试"
        }
        // v2.75：同一组数字写进诊断日志——搜索页底部汇总
        // 与诊断导出用同一口径（只记实际试过的站）。
        Diagnostics.log("搜索", "「\(kw)」· 试了 \(tried) 个来源 · \(responded) 个有响应 · \(skipped) 个未试 · 命中 \(hits) 条")
        if !catNotes.isEmpty {
            finalNote += "（" + catNotes.joined(separator: "；") + "）"
        }
        if !empty.isEmpty {
            finalNote += " · \(empty.count) 个站无结果"
        }
        if !modEmpty.isEmpty {
            finalNote += " · \(modEmpty.count) 个模块无结果"
        }
        // v2.54: name the timed-out/failed sources in the final
        // note too, not just the zero-result note — with hits
        // on screen the failures used to be only a bare count.
        // Skipped-by-breaker sites are never sampled: only
        // sources actually attempted reach errorSamples.
        if !errorSamples.isEmpty && !(out.isEmpty && modOut.isEmpty) {
            finalNote += " · 超时/失败：" + errorSamples.joined(separator: "、")
        }
        searchDoneCount = done
        searched = true
        searching = false
    }

    private func searchPy(_ site: TVBoxConfig.Site, keyword: String) async -> [VodItem]? {
        do {
            let path = try await PySiteBrowseView.downloadSpider(for: site)
            _ = try await SpiderBridge.shared.loadSpider(path: path, extend: site.extJSONString)
            let result = try await SpiderBridge.shared.searchContent(key: keyword)
            return PySiteBrowseView.mapItems(result["list"])
        } catch {
            return nil
        }
    }

    private func searchJar(_ site: TVBoxConfig.Site, jar: String, keyword: String) async -> [VodItem]? {
        do {
            let result = try await JarProxyClient.run(jar: jar, site: site, action: "searchContent",
                                                      extra: ["key": keyword, "quick": false, "searchPg": "1"])
            return PySiteBrowseView.mapItems(result["list"])
        } catch {
            return nil
        }
    }

    private func searchJS(_ site: TVBoxConfig.Site, keyword: String) async -> [VodItem]? {
        do {
            let ruleRef = try JSSiteBrowseView.resolveRuleRef(site)
            try await JSBridge.shared.loadRule(reference: ruleRef)
            let result = try await JSBridge.shared.search(key: keyword, pg: 1)
            return PySiteBrowseView.mapItems(result["list"])
        } catch {
            return nil
        }
    }

    /// One module's global-search call (v2.34). Deliberately
    /// the SAME call shape as the module page's own search
    /// (FWDWidgetView.performSearch): same fwdCombineParams
    /// combiner, same keyword/query/searchKeyword aliases,
    /// page 1, same saved globals — a module must not behave
    /// differently depending on which search box called it.
    /// Returns nil on throw/timeout (the caller counts a
    /// miss); a non-array answer is an empty hit, exactly
    /// like the module page. One module's failure never
    /// escapes: the do/catch is inside, per module.
    /// Keyword escaping: the keyword travels as a Swift
    /// String inside the params dict, which FWDRuntime.call
    /// JSON-serializes — quotes, backslashes, newlines and
    /// other symbols are JSON-escaped before the text is ever
    /// interpolated into the JS call, so a keyword cannot
    /// break out of its string literal or poison another
    /// module's call (harness-verified this round with a
    /// keyword carrying quotes, a backslash, spaces and a
    /// single quote; the runner returned issues []).
    private func searchModule(_ record: FWDRecord, keyword: String) async -> [FWDItem]? {
        guard let fn = record.meta.searchFunction,
              let source = FWDStore.source(for: record) else { return nil }
        let searchEntry = FWDModuleEntry(id: "search", title: "", functionName: fn,
                                         type: "", params: record.meta.searchParams)
        let params: [String: Any] = fwdCombineParams(
            meta: record.meta, entry: searchEntry,
            caller: ["keyword": keyword, "query": keyword, "searchKeyword": keyword],
            page: 1, savedGlobals: FWDStore.savedGlobalParams(for: record.id))
        do {
            let result = try await FWDRuntime(widgetID: record.id)
                .call(function: fn, params: params, source: source)
            return (result as? [[String: Any]] ?? []).map(FWDItem.init)
        } catch {
            return nil
        }
    }

    /// hardTimeout's shape for [FWDItem]: the same
    /// abandon-the-loser race (a blocked bridge call cannot
    /// be cancelled, so the deadline resumes nil and the
    /// stuck call finishes or dies in the background).
    private func hardTimeoutFWD(_ seconds: Double,
                                _ work: @escaping @Sendable () async -> [FWDItem]?) async -> [FWDItem]? {
        await withCheckedContinuation { cont in
            let box = FWDResumeBox(cont)
            Task.detached { box.resume(await work()) }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                box.resume(nil)
            }
        }
    }
}

/// Resume-once box for hardTimeoutFWD (same pattern as
/// ResumeBox above, typed for module search results).
private final class FWDResumeBox: @unchecked Sendable {
    private var cont: CheckedContinuation<[FWDItem]?, Never>?
    private let lock = NSLock()

    init(_ cont: CheckedContinuation<[FWDItem]?, Never>) { self.cont = cont }

    func resume(_ value: [FWDItem]?) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}


/// Poster cell for the search grid: PosterCell's layout, but the
/// corner badge is an orange capsule (site name in 全部 mode, the
/// item's remarks in single-site mode), matching the reference
/// search page.
private struct SearchPosterCell: View {
    let item: VodItem
    let badge: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Rectangle()
                    .fill(Theme.glass)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        if !item.pic.isEmpty {
                            PosterImage(urlString: item.pic)
                        }
                    }
                    .posterFrame()
                if !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.orange, in: Capsule())
                        .padding(6)
                }
            }
            Text(item.name)
                .font(.footnote).foregroundStyle(Theme.text.opacity(0.92))
                .lineLimit(1)
            // v2.47: the subline is "year · type" (each only when
            // the source sent it — the same typeName the v2.09
            // filter chips read, so the card and the chips agree).
            // v2.54: the year is normalised, so a "2024-01-01"
            // card reads "2024" like its chip and its group.
            let subline = [SearchView.normalizedYear(item.year), item.typeName].filter { !$0.isEmpty }.joined(separator: " · ")
            if !subline.isEmpty {
                Text(subline).font(.caption).foregroundStyle(Theme.textDim).lineLimit(1)
            }
        }
    }
}


/// Wrapping chip row for the recent-search words (simple flow:
/// horizontal scroll per line is overkill — a scrollable wrap via
/// LazyVGrid with adaptive columns reads fine).
private struct FlowChips: View {
    let words: [String]
    let onTap: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(words, id: \.self) { word in
                Text(word)
                    .font(.subheadline)
                    .lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Theme.glass, in: Capsule())
                    .foregroundStyle(Theme.text)
                    .onTapGesture { Haptics.tap(); onTap(word) }
            }
        }
    }
}


/// Recent-search chips with a per-chip delete button (v1.80):
/// tap the word to search it, tap × to drop just that entry.
private struct DeletableFlowChips: View {
    let words: [String]
    let onTap: (String) -> Void
    let onDelete: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(words, id: \.self) { word in
                HStack(spacing: 4) {
                    Text(word)
                        .font(.subheadline)
                        .lineLimit(1)
                        .onTapGesture { Haptics.tap(); onTap(word) }
                    Button { Haptics.tap(); onDelete(word) } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.textDim)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Theme.glass, in: Capsule())
                .foregroundStyle(Theme.text)
            }
        }
    }
}


/// Resume-once box for hardTimeout: whichever racer finishes first
/// (the work or the deadline) resumes the continuation; the other
/// resume is dropped.
private final class ResumeBox: @unchecked Sendable {
    private var cont: CheckedContinuation<[VodItem]?, Never>?
    private let lock = NSLock()

    init(_ cont: CheckedContinuation<[VodItem]?, Never>) { self.cont = cont }

    func resume(_ value: [VodItem]?) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
