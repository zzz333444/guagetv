import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 设置 (Settings) — Rex-style grouped glass cards. The four quick tiles
/// open real setting pages （播放引擎 / 画面填充 / 操控步长 / 字幕大小）,
/// all persisted with AppStorage and honoured by the player.
struct SettingsView: View {
    @Binding var config: TVBoxConfig?
    /// v2.15 startup: mounted at launch in a hidden tab — the
    /// cache-size walk (totalSize walks URLCache/tmp/caches) used
    /// to run before the first frame. It now waits for isActive.
    var isActive: Bool = false
    @State private var cacheWalkStarted = false
    @AppStorage("jarProxyURL") private var jarProxyURL = ""
    @AppStorage("tmdb.enabled") private var tmdbEnabled = false
    @State private var entries: [ConfigLibrary.Entry] = []
    @State private var cacheSummary = "计算中…"

    /// 网盘入口行的摘要：任一网盘凭证非空即「已配置」（只读
    /// UserDefaults 判断，不在主页持有七个字段的绑定）。
    private var driveConfigured: Bool {
        let keys = ["drive.quark_cookie", "drive.uc_cookie", "drive.uc_token",
                    "drive.aliyun", "drive.baidu", "drive.bili_cookie", "drive.xunlei"]
        return keys.contains {
            !(UserDefaults.standard.string(forKey: $0) ?? "")
                .trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// 版本号不再手改：CI 每次构建前会把 project.yml 里的
    /// CFBundleShortVersionString 与 CFBundleVersion 各 +1
    /// （scripts/bump_version.py），打完包再提交回 main，所以这里
    /// 直接读打包进 App 的那份 Info.plist 即可，永远和实际构建一致。
    /// 读不到时（如 SwiftUI 预览里没有 Bundle 主包）退回 "v0.0"。
    static var buildLabel: String {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let version = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? "v0.0" : "v\(version)"
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    Text("设置").font(.largeTitle.bold()).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, alignment: .center)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 12) {
                        NavigationLink { PlaySettingsView() } label: {
                            quickTile(icon: "slider.horizontal.3", title: "播放")
                        }
                        NavigationLink { AVSettingsView() } label: {
                            quickTile(icon: "play.rectangle", title: "音画")
                        }
                        NavigationLink { ControlSettingsView() } label: {
                            quickTile(icon: "hand.tap", title: "操控")
                        }
                        NavigationLink { SubtitleSettingsView() } label: {
                            quickTile(icon: "captions.bubble", title: "字幕")
                        }
                    }
                    .buttonStyle(.plain)

                    group(title: "配置") {
                        linkRow(icon: "link", title: "TVBox 配置",
                                value: config.map { "\($0.sites.count) 个站点" } ?? "未导入") {
                            TVBoxConfigSettingsView(config: $config)
                        }
                        rexDivider()
                        linkRow(icon: "square.stack.3d.up", title: "配置库",
                                value: "\(entries.count) 条线路") {
                            ConfigLibrarySettingsView(config: $config)
                        }
                        rexDivider()
                        linkRow(icon: "server.rack", title: "Jar 代理",
                                value: jarProxyURL.isEmpty ? "未设置" : "已设置") {
                            JarProxySettingsView()
                        }
                        rexDivider()
                        linkRow(icon: "stethoscope", title: "配置体检") {
                            HealthCheckView()
                        }
                        rexDivider()
                        linkRow(icon: "externaldrive", title: "网盘配置",
                                value: driveConfigured ? "已配置" : "未配置") {
                            DriveSettingsView()
                        }
                        rexDivider()
                        linkRow(icon: "film", title: "TMDB 增强",
                                value: tmdbEnabled ? "开" : "关") {
                            TMDBSettingsView()
                        }
                    }

                    group(title: "使用偏好") {
                        linkRow(icon: "paintbrush", title: "外观与交互") {
                            AppearanceSettingsView()
                        }
                        rexDivider()
                        linkRow(icon: "externaldrive.badge.timemachine", title: "备份与恢复") {
                            BackupView()
                        }
                        rexDivider()
                        linkRow(icon: "lock.shield", title: "安全（App 锁）") {
                            SecuritySettingsView()
                        }
                        rexDivider()
                        linkRow(icon: "tv.and.hdd", title: "媒体服务器（Emby / WebDAV）") {
                            MediaServerSettingsView()
                        }
                        rexDivider()
                        linkRow(icon: "archivebox", title: "缓存管理", value: cacheSummary) {
                            CacheSettingsView()
                        }
                        rexDivider()
                        linkRow(icon: "square.grid.2x2", title: "模块") {
                            ModulesView()
                        }
                        rexDivider()
                        linkRow(icon: "checkmark.seal", title: "Trakt 同步",
                                value: TraktSync.configured ? "已配置" : "未配置") {
                            TraktSettingsView()
                        }
                    }

                    group(title: "应用") {
                        linkRow(icon: "clock.arrow.circlepath", title: "更新日志",
                                // v2.20: was hardcoded "v1.86" since the
                                // page was added — the row lagged 34
                                // versions behind the real changelog.
                                // Derive it from buildLabel so it can
                                // never go stale again (buildLabel now
                                // reads the packaged Info.plist).
                                value: Self.buildLabel) {
                            ChangelogView()
                        }
                        rexDivider()
                        linkRow(icon: "info.circle", title: "关于呱壳") {
                            AboutView()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 110)
            }
            .background(AmbientBackground(imageURL: nil))
            .onAppear { entries = ConfigLibrary.entries() }
            .onChange(of: isActive) { active in
                // v2.15: the cache-size disk walk starts only when
                // the settings tab is actually opened, not at cold
                // start while this view is mounted hidden.
                if active, !cacheWalkStarted {
                    cacheWalkStarted = true
                    Task { cacheSummary = CacheManager.format(await CacheManager.totalSize()) }
                }
            }
        }
    }

    private func quickTile(icon: String, title: String) -> some View {
        GlassCard(padding: 16) {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.title2).foregroundStyle(Theme.text)
                Text(title).font(.subheadline).foregroundStyle(Theme.text)
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Rex-style row link: line icon + title + value + chevron.
    private func linkRow<Destination: View>(icon: String, title: String, value: String = "",
                                            @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink { destination() } label: {
            row(icon: icon, title: title, value: value)
        }
        .buttonStyle(.plain)
    }

    /// Rex-style inset separator: starts where the row text starts
    /// (icon 22pt + 10pt gap), not at the card edge.
    private func rexDivider() -> some View {
        Rectangle().fill(Theme.glassStroke).frame(height: 1).padding(.leading, 32)
    }

    private func group<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(Theme.section)
            GlassCard { VStack(alignment: .leading, spacing: 10) { content() } }
        }
    }

    private func row(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.textDim).frame(width: 22)
            Text(title).foregroundStyle(Theme.text)
            Spacer()
            if !value.isEmpty { Text(value).foregroundStyle(Theme.textDim) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textDim)
        }
    }

}

/// Titled glass-card group shared by the settings sub-pages (the
/// main page keeps its own identical helper).
private struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // v2.20: was Theme.textDim while the main page's group
            // titles use Theme.section — sub-page titles sat a
            // shade dimmer than the main page for no reason.
            Text(title).font(.headline).foregroundStyle(Theme.section)
            GlassCard { VStack(alignment: .leading, spacing: 12) { content } }
        }
    }
}

// MARK: - TVBox 配置（万能导入 + 导入确认弹窗）

/// One staged import: bytes are fetched/parsed first, then the user
/// confirms (and may edit) the line name before anything is stored.
private struct PendingImport: Identifiable {
    let id = UUID()

    enum Payload {
        /// A full config (TVBox JSON or 猫源）, from URL or file.
        case config(data: Data, sourceText: String, parsed: TVBoxConfig,
                    isMaoYuan: Bool, fromFile: Bool)
        /// A single .py spider / .js rule file, from URL or file.
        case singleFile(data: Data, fileName: String, kind: String)
    }

    var payload: Payload
}

/// 「导入确认」sheet: editable name pre-filled with the auto-detected
/// name; 导入 commits, 取消 (button or swipe) discards.
private struct ImportConfirmSheet: View {
    @Binding var name: String
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导入确认").font(.title3.bold()).foregroundStyle(Theme.text)
            Text("导入后线路就叫这个名字，可以在这里改；之后也能在线路卡上长按改备注名。")
                .font(.footnote).foregroundStyle(Theme.textDim)
            TextField("线路名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            HStack(spacing: 10) {
                Button("取消") { onCancel() }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Theme.glass, in: Capsule())
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("导入") { onConfirm() }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 22).padding(.vertical, 8)
                    .background(.white, in: Capsule())
                    .foregroundStyle(.black)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AmbientBackground(imageURL: nil))
        .presentationDetents([.height(280)])
    }
}

/// TVBox 配置 sub-page: the 万能导入 (address + file) and the loaded
/// config status. Imports are two-stage — fetch/parse first, then an
/// 「导入确认」sheet names the line, then it lands in the library.
struct TVBoxConfigSettingsView: View {
    @Binding var config: TVBoxConfig?
    @State private var configURL = ""
    @State private var status = "还没有导入配置"
    @State private var showFileImporter = false
    @AppStorage("configAutoRefresh") private var configAutoRefresh = true
    @State private var pendingImport: PendingImport?
    @State private var importName = ""
    @State private var importHandled = false

    var body: some View {
        SettingsPage(title: "TVBox 配置") {
            SettingsGroup(title: "万能导入") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("地址：配置 / .py / .js 规则 / 猫源 https://…", text: $configURL)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack(spacing: 10) {
                        Button("导入地址") { Task { await load() } }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(.white, in: Capsule())
                            .foregroundStyle(.black)
                        Button("从文件导入") { showFileImporter = true }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(Theme.glass, in: Capsule())
                            .foregroundStyle(Theme.text)
                    }
                    Button {
                        Haptics.tap()
                        configURL = "https://raw.githubusercontent.com/qist/tvbox/master/jsm.json"
                        Task { await load() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                            Text("一键导入推荐配置（qist jsm）")
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassCapsule()
                        .foregroundStyle(Theme.text)
                    }
                    .buttonStyle(.plain)
                    Text("推荐配置已验活：162 个站点（Jar 113 · JS 25 · py 9 · CMS 15）+ 29 条解析 + 3 个直播源，点上面按钮直接走导入确认。")
                        .font(.caption).foregroundStyle(Theme.textDim)
                    Text(status).font(.footnote).foregroundStyle(Theme.textDim)
                    if let config {
                        Text("已加载 \(config.sites.count) 个站点 · \(config.lives?.count ?? 0) 个直播源")
                            .font(.footnote).foregroundStyle(Theme.textDim)
                    }
                }
            }
            SettingsGroup(title: "配置更新") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("配置自动更新", isOn: $configAutoRefresh)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("订阅地址导入的配置（蝴蝶、jsm 这类）每 12 小时自动拉一次新版，内容确实变了而且能正常解析才替换，备注名和分组不受影响。从文件导入的配置不参与。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
        .onAppear {
            if configURL.isEmpty, let saved = ConfigStore.savedSourceURL() {
                configURL = saved
            }
        }
        .sheet(isPresented: $showFileImporter) {
            DocumentPicker(
                onPick: { urls in
                    Task {
                        if urls.count == 1, let first = urls.first {
                            await importPickedFile(first)
                        } else {
                            await importPickedFiles(urls)
                        }
                    }
                },
                onCancel: { status = "已取消文件导入" })
                .ignoresSafeArea()
        }
        .sheet(item: $pendingImport, onDismiss: {
            if !importHandled { status = "已取消导入" }
        }) { pending in
            ImportConfirmSheet(name: $importName,
                               onConfirm: { commitImport(pending) },
                               onCancel: { pendingImport = nil })
        }
    }

    // MARK: staging

    private func stage(_ pending: PendingImport, prefill: String) {
        importName = prefill
        importHandled = false
        pendingImport = pending
        status = "待确认导入名称"
    }

    /// Address-import prefill: the URL's file name without extension,
    /// falling back to the host.
    private func prefillName(forURL url: URL) -> String {
        let base = (url.lastPathComponent as NSString).deletingPathExtension
        if !base.isEmpty { return base }
        return url.host ?? "配置"
    }

    /// File-import prefill: the picked file's real name without its
    /// extension (a .py import shows e.g.「51X」for 51X.py).
    private func prefillName(forFileName fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        return base.isEmpty ? fileName : base
    }

    /// The confirmed name becomes the line's name. ConfigLibrary.add
    /// derives entry.name from the source URL, so a differing user
    /// name is written through the existing alias layer — shownName
    /// (what every screen displays) picks it up, storage untouched.
    private func applyImportedName(_ name: String, to entry: ConfigLibrary.Entry) {
        guard !name.isEmpty, name != entry.name else { return }
        ConfigLibrary.setAlias(name, for: entry.id)
    }

    private func commitImport(_ pending: PendingImport) {
        importHandled = true
        let name = importName.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingImport = nil
        Task {
            switch pending.payload {
            case let .config(data, sourceText, parsed, isMaoYuan, fromFile):
                config = parsed
                let entry = ConfigLibrary.add(data: data, sourceURL: sourceText,
                                              siteCount: parsed.sites.count)
                applyImportedName(name, to: entry)
                let shown = ConfigLibrary.shownName(entry)
                switch (isMaoYuan, fromFile) {
                case (true, true): status = "猫源文件已转换并加入配置库：\(shown)"
                case (true, false): status = "猫源已转换并加入配置库：\(shown)"
                case (false, true): status = "配置文件已加入配置库：\(shown)"
                case (false, false): status = "已加入配置库并启用：\(shown)"
                }
            case let .singleFile(data, fileName, kind):
                do {
                    try await registerSingleFile(data: data, fileName: fileName,
                                                 kind: kind, displayName: name)
                } catch {
                    status = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: fetching

    private func load() async {
        var text = configURL.trimmingCharacters(in: .whitespaces)
        if !text.hasPrefix("http://") && !text.hasPrefix("https://") {
            text = "https://" + text
        }
        guard let url = URL(string: text) else {
            status = "地址格式不对"
            return
        }
        let pathExt = url.pathExtension.lowercased()
        if pathExt == "py" || pathExt == "js" {
            status = "下载中…"
            do {
                let data = try await NetFetch.data(from: url)
                let fileName = url.lastPathComponent.isEmpty
                    ? (pathExt == "py" ? "spider.py" : "rule.js") : url.lastPathComponent
                stage(PendingImport(payload: .singleFile(data: data, fileName: fileName, kind: pathExt)),
                      prefill: prefillName(forFileName: fileName))
            } catch {
                status = "导入失败：\(error.localizedDescription)"
            }
            return
        }
        status = "加载中…（多通道轮试中，稍等）"
        let data: Data
        do {
            data = try await NetFetch.dataForConfig(from: url)
        } catch {
            status = "加载失败：网络取不到内容（已试 okhttp、浏览器、禁跳转、WebKit 四种通道）"
            return
        }
        do {
            if MaoYuanAdapter.looksLikeMaoYuan(data) {
                let parsed = try MaoYuanAdapter.convert(from: data)
                stage(PendingImport(payload: .config(data: data, sourceText: text, parsed: parsed,
                                                     isMaoYuan: true, fromFile: false)),
                      prefill: prefillName(forURL: url))
            } else {
                let parsed = try ConfigLoader.load(from: data)
                stage(PendingImport(payload: .config(data: data, sourceText: text, parsed: parsed,
                                                     isMaoYuan: false, fromFile: false)),
                      prefill: prefillName(forURL: url))
            }
        } catch {
            let head = String(decoding: data.prefix(60), as: UTF8.self)
                .replacingOccurrences(of: "\n", with: " ")
            status = "加载失败：内容无法识别（\(data.count) 字节，开头：\(head)）"
        }
    }

    /// The UIKit picker hands over an asCopy copy in our own tmp
    /// directory, so reading needs no security-scope dance; every
    /// outcome lands in the status line (nothing fails silently).
    /// Parsed first, then staged — the confirm sheet appears once the
    /// picker sheet has finished dismissing.
    private func importPickedFile(_ fileURL: URL) async {
        let ext = fileURL.pathExtension.lowercased()
        do {
            let scoped = fileURL.startAccessingSecurityScopedResource()
            defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: fileURL)
            var pending: PendingImport?
            var prefill = ""
            switch ext {
            case "py", "js":
                pending = PendingImport(payload: .singleFile(data: data,
                                                             fileName: fileURL.lastPathComponent,
                                                             kind: ext))
                prefill = prefillName(forFileName: fileURL.lastPathComponent)
            case "json", "txt", "":
                let sourceText = "file-import://" + fileURL.lastPathComponent
                if MaoYuanAdapter.looksLikeMaoYuan(data) {
                    let parsed = try MaoYuanAdapter.convert(from: data)
                    pending = PendingImport(payload: .config(data: data, sourceText: sourceText,
                                                             parsed: parsed, isMaoYuan: true,
                                                             fromFile: true))
                } else {
                    let parsed = try ConfigLoader.load(from: data)
                    pending = PendingImport(payload: .config(data: data, sourceText: sourceText,
                                                             parsed: parsed, isMaoYuan: false,
                                                             fromFile: true))
                }
                prefill = prefillName(forFileName: fileURL.lastPathComponent)
            default:
                status = "不支持的文件类型：.\(ext)（可导入 .json / .py / .js）"
            }
            if let pending {
                try? await Task.sleep(nanoseconds: 350_000_000)
                stage(pending, prefill: prefill)
            }
        } catch {
            status = "导入失败：\(error.localizedDescription)"
        }
    }

    /// Multi-file import (picker allows multiple selection): every
    /// file goes in directly under its file-derived name — the
    /// rename sheet is a single-file courtesy and would be unusable
    /// per file in a batch. Outcomes are summarised in one line.
    private func importPickedFiles(_ urls: [URL]) async {
        status = "批量导入中（\(urls.count) 个文件）…"
        var okNames: [String] = []
        var failed: [String] = []
        for fileURL in urls {
            let ext = fileURL.pathExtension.lowercased()
            do {
                let scoped = fileURL.startAccessingSecurityScopedResource()
                let data = try Data(contentsOf: fileURL)
                if scoped { fileURL.stopAccessingSecurityScopedResource() }
                switch ext {
                case "py", "js":
                    try await registerSingleFile(data: data,
                                                 fileName: fileURL.lastPathComponent,
                                                 kind: ext,
                                                 displayName: prefillName(forFileName: fileURL.lastPathComponent))
                    okNames.append(fileURL.lastPathComponent)
                case "json", "txt", "":
                    let parsed: TVBoxConfig
                    if MaoYuanAdapter.looksLikeMaoYuan(data) {
                        parsed = try MaoYuanAdapter.convert(from: data)
                    } else {
                        parsed = try ConfigLoader.load(from: data)
                    }
                    let entry = ConfigLibrary.add(
                        data: data,
                        sourceURL: "file-import://" + fileURL.lastPathComponent,
                        siteCount: parsed.sites.count)
                    applyImportedName(prefillName(forFileName: fileURL.lastPathComponent), to: entry)
                    okNames.append(fileURL.lastPathComponent)
                default:
                    failed.append("\(fileURL.lastPathComponent)（不支持 .\(ext)）")
                }
            } catch {
                failed.append(fileURL.lastPathComponent)
            }
        }
        var parts = ["批量导入完成：成功 \(okNames.count) 个"]
        if !okNames.isEmpty { parts.append(okNames.joined(separator: "、")) }
        if !failed.isEmpty { parts.append("失败 \(failed.count) 个：\(failed.joined(separator: "、"))") }
        status = parts.joined(separator: " · ")
    }

    /// Store the file and add its synthetic one-site config line.
    /// The on-disk file name (and the site key) stay file-derived so
    /// re-imports refresh in place; displayName is what the site and
    /// the line are called.
    private func registerSingleFile(data: Data, fileName: String, kind: String,
                                    displayName: String) async throws {
        let entry = try SingleFileLine.register(data: data, fileName: fileName,
                                                kind: kind, displayName: displayName)
        config = ConfigLibrary.load(id: entry.id)
        status = (kind == "py" ? "py 文件已导入为单站线路：" : "JS 规则已导入为单站线路：")
            + ConfigLibrary.shownName(entry)
    }
}

// MARK: - Jar 代理

struct JarProxySettingsView: View {
    @AppStorage("jarProxyURL") private var jarProxyURL = ""
    @AppStorage("jarProxyToken") private var jarProxyToken = ""
    @State private var jarTestNote = ""

    var body: some View {
        SettingsPage(title: "Jar 代理") {
            SettingsGroup(title: "Jar 代理") {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("JarProxy 地址：http://192.168.1.8:9977", text: $jarProxyURL)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("口令（服务器开启校验时填，平时留空）", text: $jarProxyToken)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.footnote.monospaced())
                    HStack(spacing: 10) {
                        Button("测试连接") {
                            Task { jarTestNote = await JarProxyClient.healthCheck() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(Theme.glass, in: Capsule())
                        .foregroundStyle(Theme.text)
                        if !jarTestNote.isEmpty {
                            Text(jarTestNote).font(.footnote).foregroundStyle(Theme.textDim)
                        }
                    }
                    Text("Jar（csp_）站点不在手机上跑，而是转发到你自己部署的 JarProxy 服务器（JDK）上执行。填好地址后，资源库里的 Jar 站点直接解锁。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
    }
}

// MARK: - 网盘配置

struct DriveSettingsView: View {
    @AppStorage("drive.quark_cookie") private var driveQuarkCookie = ""
    @AppStorage("drive.uc_cookie") private var driveUcCookie = ""
    @AppStorage("drive.uc_token") private var driveUcToken = ""
    @AppStorage("drive.aliyun") private var driveAliyun = ""
    @AppStorage("drive.baidu") private var driveBaidu = ""
    @AppStorage("drive.bili_cookie") private var driveBiliCookie = ""
    @AppStorage("drive.xunlei") private var driveXunlei = ""
    // 猫源 (CatPawOpen) drive credentials: a separate set so cat
    // lines can use different accounts; empty fields fall back
    // to the shared set above at injection time (v1.77).
    @AppStorage("drive.cat.quark_cookie") private var catQuarkCookie = ""
    @AppStorage("drive.cat.uc_cookie") private var catUcCookie = ""
    @AppStorage("drive.cat.uc_token") private var catUcToken = ""
    @AppStorage("drive.cat.aliyun") private var catAliyun = ""
    @AppStorage("drive.cat.baidu") private var catBaidu = ""
    @AppStorage("drive.cat.bili_cookie") private var catBiliCookie = ""
    @AppStorage("drive.cat.xunlei") private var catXunlei = ""

    var body: some View {
        SettingsPage(title: "网盘配置") {
            SettingsGroup(title: "网盘配置") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("网盘线路解析分享链接时要用你自己网盘的登录凭证，和 FongMi「配置中心」里填的是同一套。只保存在本机，打开 Jar 站点时经加密连接发给你的 JarProxy 使用；不用的盘留空即可。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    driveField("夸克 Cookie", $driveQuarkCookie)
                    driveField("UC Cookie", $driveUcCookie)
                    driveField("UC Token", $driveUcToken)
                    driveField("阿里云盘 Refresh Token", $driveAliyun)
                    driveField("百度网盘 Cookie", $driveBaidu)
                    driveField("Bilibili Cookie", $driveBiliCookie)
                    driveField("迅雷 Token", $driveXunlei)
                    Button("清空全部网盘配置", role: .destructive) {
                        driveQuarkCookie = ""; driveUcCookie = ""; driveUcToken = ""
                        driveAliyun = ""; driveBaidu = ""; driveBiliCookie = ""; driveXunlei = ""
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
            SettingsGroup(title: "猫源网盘") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("猫源（CatPawOpen）线路专用的网盘凭证，加载猫源站时注入它的 JS 引擎。和上面同一套账号就点「复制上面的配置」；留空的项自动用上面的配置兜底。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    driveField("夸克 Cookie", $catQuarkCookie)
                    driveField("UC Cookie", $catUcCookie)
                    driveField("UC Token", $catUcToken)
                    driveField("阿里云盘 Refresh Token", $catAliyun)
                    driveField("百度网盘 Cookie", $catBaidu)
                    driveField("Bilibili Cookie", $catBiliCookie)
                    driveField("迅雷 Token", $catXunlei)
                    Button("复制上面的配置") {
                        catQuarkCookie = driveQuarkCookie; catUcCookie = driveUcCookie
                        catUcToken = driveUcToken; catAliyun = driveAliyun
                        catBaidu = driveBaidu; catBiliCookie = driveBiliCookie
                        catXunlei = driveXunlei
                        Haptics.success()
                    }
                    .font(.footnote.weight(.semibold))
                    Button("清空猫源网盘配置", role: .destructive) {
                        catQuarkCookie = ""; catUcCookie = ""; catUcToken = ""
                        catAliyun = ""; catBaidu = ""; catBiliCookie = ""; catXunlei = ""
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
        }
    }

    private func driveField(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(Theme.text)
            TextField(title, text: value)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.footnote.monospaced())
        }
    }
}

// MARK: - TMDB 增强

struct TMDBSettingsView: View {
    @AppStorage("tmdb.enabled") private var tmdbEnabled = false
    @AppStorage("tmdb.base") private var tmdbBase = ""
    @AppStorage("tmdb.key") private var tmdbKey = ""
    @State private var tmdbTestNote = ""

    var body: some View {
        SettingsPage(title: "TMDB 增强") {
            SettingsGroup(title: "TMDB 增强") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("启用 TMDB 增强", isOn: $tmdbEnabled)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    TextField("API 地址（留空用官方 https://api.themoviedb.org）", text: $tmdbBase)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("API 密钥（v3，在 themoviedb.org 免费申请）", text: $tmdbKey)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.footnote.monospaced())
                    HStack(spacing: 10) {
                        Button("测试连接并保存") {
                            Haptics.tap()
                            Task {
                                tmdbTestNote = await TMDBClient.testConnection()
                                // v2.21: the note is the verdict —
                                // success gets the success buzz, any
                                // failure the error buzz.
                                if tmdbTestNote.hasPrefix("连接成功") { Haptics.success() }
                                else { Haptics.error() }
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(Theme.glass, in: Capsule())
                        .foregroundStyle(Theme.text)
                        if !tmdbTestNote.isEmpty {
                            Text(tmdbTestNote).font(.footnote).foregroundStyle(Theme.textDim)
                        }
                    }
                    Button {
                        Haptics.tap()
                        tmdbBase = "https://jarproxy.onrender.com/tmdb"
                        tmdbEnabled = true
                        Task { tmdbTestNote = await TMDBClient.testConnection() }
                    } label: {
                        Label("一键用 JarProxy 转发（免梯子）", systemImage: "arrow.triangle.swap")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Theme.glass, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Text("开启后，首页大图会用 TMDB 的高清剧照、剧情简介和 TMDB 评分来增强（按片名+年份匹配，结果缓存在本机）。密钥只保存在本机。地址填 JarProxy 转发（…/tmdb）时，海报图片自动走同一台服务器的 /tmdbimg 转发，数据和图片都不用梯子。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
    }
}

// MARK: - 配置库

struct ConfigLibrarySettingsView: View {
    @Binding var config: TVBoxConfig?
    @State private var entries: [ConfigLibrary.Entry] = []
    @State private var groupsList: [ConfigLibrary.Group] = []
    @State private var status = ""
    @State private var showNewGroup = false
    @State private var newGroupName = ""
    @State private var deletingGroup: ConfigLibrary.Group?

    var body: some View {
        SettingsPage(title: "配置库") {
            SettingsGroup(title: "配置库") {
                VStack(alignment: .leading, spacing: 12) {
                    if !status.isEmpty {
                        Text(status).font(.footnote).foregroundStyle(Theme.textDim)
                    }
                    if entries.isEmpty {
                        Text("还没有导入任何线路。先到「TVBox 配置」里导入地址或文件，导入过的线路都会存放在这里。")
                            .font(.footnote).foregroundStyle(Theme.textDim)
                    }
                    HStack {
                        Spacer()
                        Button {
                            newGroupName = ""
                            showNewGroup = true
                        } label: {
                            Label("新建分组", systemImage: "plus")
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Theme.glass, in: Capsule())
                        }
                    }
                }
            }
            ForEach(sections()) { section in
                sectionBlock(section)
            }
        }
        .onAppear { reload() }
        .alert("新建分组", isPresented: $showNewGroup) {
            TextField("分组名称", text: $newGroupName)
            Button("创建") {
                let name = newGroupName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    ConfigLibrary.addGroup(name: name)
                    status = "已新建分组「\(name)」"
                    reload()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("删除分组", isPresented: Binding(get: { deletingGroup != nil },
                                                set: { if !$0 { deletingGroup = nil } })) {
            Button("删除", role: .destructive) {
                if let group = deletingGroup {
                    ConfigLibrary.removeGroup(id: group.id)
                    status = "已删除分组「\(group.name)」，组内线路已回到未分组"
                }
                deletingGroup = nil
                reload()
            }
            Button("取消", role: .cancel) { deletingGroup = nil }
        } message: {
            if let group = deletingGroup {
                Text("删除分组「\(group.name)」？组内线路不会被删，会回到未分组。")
            }
        }
    }

    private func reload() {
        entries = ConfigLibrary.entries()
        groupsList = ConfigLibrary.groups()
    }

    /// One display section: a user group (long-press its header to
    /// delete), the automatic Python 文件 group, or 未分组. Same
    /// grouping data the Library page uses (ConfigLibrary groups).
    private struct LineSection: Identifiable {
        let id: String
        let title: String
        let group: ConfigLibrary.Group?
        let items: [ConfigLibrary.Entry]
    }

    private func sections() -> [LineSection] {
        var out: [LineSection] = []
        for group in groupsList {
            let items = entries.filter { ConfigLibrary.effectiveGroupID(for: $0) == group.id }
            if !items.isEmpty {
                out.append(LineSection(id: group.id, title: group.name, group: group, items: items))
            }
        }
        let pyItems = entries.filter { ConfigLibrary.effectiveGroupID(for: $0) == ConfigLibrary.pyAutoGroupID }
        if !pyItems.isEmpty {
            out.append(LineSection(id: ConfigLibrary.pyAutoGroupID, title: "Python 文件", group: nil, items: pyItems))
        }
        let loose = entries.filter { ConfigLibrary.effectiveGroupID(for: $0) == nil }
        if !loose.isEmpty {
            out.append(LineSection(id: ConfigLibrary.noGroupID, title: "未分组", group: nil, items: loose))
        }
        return out
    }

    @ViewBuilder
    private func sectionBlock(_ section: LineSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(section.title).font(.headline).foregroundStyle(Theme.textDim)
                Spacer()
                if section.group != nil {
                    Text("长按可删除分组").font(.caption2).foregroundStyle(Theme.textDim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.6) {
                if let group = section.group { deletingGroup = group }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(section.items) { entry in
                        entryRow(entry)
                    }
                }
            }
        }
    }

    private func entryRow(_ entry: ConfigLibrary.Entry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(Theme.textDim).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(ConfigLibrary.shownName(entry)).foregroundStyle(Theme.text).lineLimit(1)
                Text("\(entry.siteCount) 个站点")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            Spacer()
            if entry.id == ConfigLibrary.activeID() {
                Text("使用中")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.ok)
            } else {
                Button("启用") {
                    config = ConfigLibrary.activate(id: entry.id)
                    reload()
                    status = "已切换到 \(entry.name)"
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Theme.glass, in: Capsule())
                .foregroundStyle(Theme.text)
            }
            Button {
                refreshEntry(entry)
            } label: {
                Image(systemName: "arrow.clockwise").foregroundStyle(Theme.textDim)
            }
            Button(role: .destructive) {
                config = ConfigLibrary.remove(id: entry.id)
                reload()
                status = "已删除 \(entry.name)"
            } label: {
                Image(systemName: "trash").foregroundStyle(.red.opacity(0.85))
            }
        }
        .contextMenu {
            Button {
                if let source = ConfigLibrary.sourceURL(id: entry.id) {
                    UIPasteboard.general.string = source
                    status = "已复制 \(entry.name) 的地址"
                }
            } label: { Label("复制地址", systemImage: "doc.on.doc") }
            Button { refreshEntry(entry) } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            Menu("移动到分组") {
                Button("未分组") {
                    ConfigLibrary.setGroup(entryID: entry.id, groupID: ConfigLibrary.noGroupID)
                    reload()
                }
                if ConfigLibrary.isPyFileEntry(entry) {
                    Button("Python 文件（自动）") {
                        ConfigLibrary.setGroup(entryID: entry.id, groupID: ConfigLibrary.pyAutoGroupID)
                        reload()
                    }
                }
                ForEach(groupsList) { group in
                    Button(group.name) {
                        ConfigLibrary.setGroup(entryID: entry.id, groupID: group.id)
                        reload()
                    }
                }
            }
            Button(role: .destructive) {
                config = ConfigLibrary.remove(id: entry.id)
                reload()
                status = "已删除 \(entry.name)"
            } label: { Label("删除", systemImage: "trash") }
        }
    }

    /// 刷新一条线路：按原地址重新拉取、校验、覆盖本地副本；
    /// 正在用的线路刷新后立即换上新内容。
    private func refreshEntry(_ entry: ConfigLibrary.Entry) {
        guard let source = ConfigLibrary.sourceURL(id: entry.id),
              let url = URL(string: source) else {
            status = "这条线路没有来源地址，刷新不了"
            return
        }
        status = "正在刷新 \(entry.name)…"
        Task {
            do {
                let data = try await NetFetch.dataForConfig(from: url)
                let parsed = try ConfigLoader.load(from: data)
                let updated = ConfigLibrary.add(data: data, sourceURL: source, siteCount: parsed.sites.count)
                reload()
                if updated.id == ConfigLibrary.activeID() { config = parsed }
                status = "已刷新 \(entry.name)：\(parsed.sites.count) 个站点"
            } catch {
                status = "刷新失败：\(error.localizedDescription)"
            }
        }
    }
}

/// UIKit document picker (asCopy). SwiftUI's .fileImporter left
/// files un-tappable for this app's side-loaded installs, so file
/// picking goes through UIDocumentPickerViewController directly:
/// any file type is selectable, the copy lands in our sandbox, and
/// cancel is reported like any other outcome.
struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = true
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DocumentPicker
        init(_ parent: DocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}

/// 外观与交互 — theme mode first (the app's surfaces are adaptive;
/// the player itself always stays dark).
struct AppearanceSettingsView: View {
    @AppStorage("themeMode.v1") private var themeMode = "dark"
    /// v2.92: glass material preset (inspired by BP-PLAYER (MIT)).
    @AppStorage("theme.glassPreset") private var glassPreset = "liquid"
    @AppStorage("tabShowRecords") private var showRecordsTab = true
    @AppStorage("tabShowLibrary") private var showLibraryTab = true
    @AppStorage("tabCompact.v1") private var compactTab = false
    @AppStorage("tabShowSearch") private var showSearchTab = true
    @AppStorage("haptics.enabled") private var hapticsEnabled = true

    var body: some View {
        SettingsPage(title: "外观与交互") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("外观模式").font(.headline).foregroundStyle(Theme.text)
                    Picker("外观", selection: $themeMode) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                    .pickerStyle(.segmented)
                    Text("播放器始终用深色，不受这里影响。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("玻璃材质").font(.headline).foregroundStyle(Theme.text)
                    Picker("材质", selection: $glassPreset) {
                        Text("液态").tag("liquid")
                        Text("磨砂").tag("frost")
                        Text("取色").tag("monet")
                        Text("暗室").tag("cinema")
                    }
                    .pickerStyle(.segmented)
                    Text("液态：边缘高光带一圈极淡的青紫色散（学 BP-PLAYER 的液态玻璃思路，用 SwiftUI 材质近似，不做全屏采样）；磨砂：高光更散、卡片更乳白；取色：描边与底色借主题紫；暗室：暖色微光、整体更克制。切换后新打开的页面生效。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("底部导航栏").font(.headline).foregroundStyle(Theme.text)
                    Toggle("显示「记录」", isOn: $showRecordsTab)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("显示「资源库」", isOn: $showLibraryTab)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("紧凑底栏（仅图标）", isOn: $compactTab)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("显示搜索按钮", isOn: $showSearchTab)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("「发现」和「设置」固定显示。关掉正在看的页会自动回到发现；搜索按钮关掉后仍可从发现页「跨线搜索」进入。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("交互").font(.headline).foregroundStyle(Theme.text)
                    Toggle("触控反馈", isOn: $hapticsEnabled)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("切换底部导航等操作时轻震一下；关掉后全局不再震动。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
    }
}

/// 更新日志 — 内置近几版改动清单（v1.86 新增）。只列已交付的
/// 改动，不写计划与未上线内容；每条一行，当前版本置顶高亮。
struct ChangelogView: View {
    private struct Entry: Identifiable {
        let version: String
        let title: String
        let lines: [String]
        var id: String { version }
    }

    private static let entries: [Entry] = [
        Entry(version: "v2.97", title: "轮播冻结修复·拼音联想·豆瓣降级", lines: [
            "首页轮播只显示一半的真凶找到（v2.94 真机截图：条带停在半页、圆点还在第一页）：手动驱动本身没错，错在拖动被外层滚动或系统手势中途抢走时松手回调不触发，拖动偏移就冻结在半路、自动轮播也跟着停摆；现加看门狗——拖动态 3 秒无移动判定为死拖动，自动弹回整页并恢复自动轮播，手指只是按住不动时再移动也不会跳；列表刷新、离开页面同样清拖动态，偏移封顶一页",
            "搜索加拼音首字母联想（学 CupO-X，Swift 重写）：输 QYN 搜索框下出「庆余年」等玻璃胶囊，点按即搜；本地先用系统拼音转换匹配最近搜索与热搜，零延迟，再问爱奇艺联想（B站兜底），两家都直接认首字母；首字母输入不再立刻烧一轮跨线搜索，等胶囊落定",
            "详情页加豆瓣免 Key 降级（同上学 CupO-X 的豆瓣移动接口）：TMDB 没开、没答或缺剧照/评分/简介时，自动用豆瓣补横版剧照、豆瓣评分与中文简介，评分旁标注来源；没填 TMDB 密钥详情页也有全幅剧照。豆瓣图片需专用 Referer，图片加载已单独适配",
            "详情页元信息（年份/类型/地区）改毛玻璃胶囊排在剧照下沿，保持呱壳玻璃规格；本地快照秒开经核对 v2.03 已有（缓存先出屏、后台静默刷新），本版未动。网盘引擎（夸克扫码/UC 4K/百度双通道）全套约 7800 行，今晚不硬塞半成品，方案另报",
        ]),
        Entry(version: "v2.94", title: "轮播重写为手动驱动", lines: [
            "首页轮播错位没修好（v2.93 真机复现：仍是上一页露一截、当前页溢出右缘、圆点已在新页，偏移恒定约 110pt 与页号无关）——v2.93 的滚动阶段门控没拦住，因为错位与手势撞车无关，是 id 锚点分页滚动本身在这台设备上落位不正；本版整套换掉：轮播不再用内嵌滚动视图，改为手动驱动——整条海报的偏移量只由「当前页号 × 页宽 + 拖动距离」算出，静止时必然严丝合缝停在当前页，没有可错位的滚动状态",
            "拖动改为与整页滚动同时识别并按方向锁定：竖向拖动照旧滚页面（含下拉刷新），横向拖动才翻页，两端有橡皮筋阻尼，松手过 50pt 翻页、否则弹回；自动轮播保留 6.5 秒节奏，末页回第一页直接跳切不再倒扫",
            "顺手拆掉一个隐患：轮播页改按位置编号——trending 榜电影与剧集混排、数字 id 分属两个命名空间会撞号，重复身份进布局引擎属未定义行为",
            "v2.93 的快进浮层移位与搜索相关度排序不变，继续观察真机反馈",
        ]),
        Entry(version: "v2.93", title: "修轮播错位·快进浮层·搜索排序", lines: [
            "首页轮播错位修复（用户截图：上一页尾巴露在左边、当前页溢出右缘、圆点却已在新页）：自动轮播原先只看 6.5 秒定时器，手势拖动或减速途中撞上定时滚动会把分页停在两页之间；现自动轮播只在轮播完全静止时触发，任何拖动都算一次触摸，停稳后圆点与实际页不一致会自动钉回",
            "播放快进时间浮层移位（用户截图：时间气泡压住标题、+偏移压住画中画图标）：横滑快进时顶部/底部控制条自动隐藏，时间卡改到进度条上方，不再和标题栏、规格信息抢位置",
            "搜索结果按相关度排序（用户反馈搜不准、想要的片子找不到）：以前结果纯按站点返回顺序排，精确片名常被一堆近名淹没；现聚合卡片与站内列表都按 精确同名 > 片名以关键词开头 > 片名含关键词 > 关键词含片名 排序，同级再比线路数与年份，想要的片子直接排最前",
        ]),
        Entry(version: "v2.92", title: "学 BP·液态玻璃与 Emby 预选", lines: [
            "拆解 BP-PLAYER（安卓 Emby 客户端，MIT）后按盘点表学其长处（盘点在 bp-player/借鉴盘点-v2.92.md）：学思路、用 Swift 重写，不搬其代码与素材",
            "玻璃材质四预设（外观与交互→玻璃材质）：液态（默认，原配方加一圈极淡青紫色散描边）／磨砂（高光更散、卡片更乳白）／取色（描边借主题紫）／暗室（暖色微光）；底栏单片玻璃＋选中墨色与 BP 同思路，原本已是此做法，未动",
            "Emby 播放前预选：电影详情页在有多版本或多音轨时出现「版本」「音轨」菜单，选定按条目记住，播放与续播重解析都按预选走（此前恒播第一个 MediaSource）",
            "媒体服务器页加「从剪贴板识别服务器信息」：复制一段含地址／账号／密码标签的分享信息，一点自动填进 Emby 登录表单（密码只进内存字段、不落盘）",
            "mpv 解码可调＋徽章：播放设置加「mpv 解码」硬解／自动／软解；播放页规格药丸追加 HW／SW 解码徽章（此前硬解写死、无从看）",
            "mpv 音轨／字幕语言记忆：手动选过的轨道语言会被记住，下一部片自动切到同语言轨道（每部只自动套一次，当场改选优先）",
            "Trakt 同步骨架：设置新增「Trakt 同步」页，Client ID 自行填写（不内置任何凭据）、开关与状态齐备；OAuth 授权与真同步下一批接，未授权前点同步明确报错不假装成功",
            "未学的也写明了：Hero 预告自动播、3D 翻页日历、服务器自定义图标、同服多地址、Hills／Capy／Yamby 备份互导——理由逐条在盘点表里",
        ]),
        Entry(version: "v2.91", title: "收官·Rex 差距清单五版", lines: [
            "第十三次通宵收官（补做昨夜未赶上的 R11）：更新日志 v2.81–v2.90 逐条对第十三次通宵计划文件核对通过，全表严格降序、无重复；版本口径三处（buildLabel、project.yml、更新日志首条）一致；本版只做收官修正，不加新功能",
            "Rex 对齐差距清单五版定稿（写入通宵计划文件末尾）：官方 guide 已更新到 0.0.9，唯一变更（模块自定义按钮与条目菜单）已在 v2.81 对齐落地；v2.86 接完 M3U 列表级 catchup／catchup-source 默认值与线路级 catchup type 后，原平台限制「列表级默认值未接」解除，收窄为逐频道 catchup-source 属性未接；栏目缓存 TTL 偏差与字幕 isDefault 选轨口径已在 v2.81 复核并补说明；其余平台限制逐项复核仍在",
            "更新日志现 112 条（含本条）、严格降序、无重复，v2.91 置顶",
        ]),
        Entry(version: "v2.90", title: "稳定扫荡·备份补搜索记录", lines: [
            "备份白名单补一处真缺口：搜索页最近搜索 searchRecents.v1 从未进过白名单——\"search.\" 前缀只匹配 search. 开头的键，searchRecents.v1 每次备份都被静默丢弃，恢复后搜索历史直接清空；现按精确键补进白名单。v2.70 扫荡时声称「搜索偏好＋最近搜索」已补，实际只补了 search. 族键，本轮全量 109 个 UserDefaults 键逐键核对前缀才揪出；其余 108 键（含 v2.81–v2.89 新增的模块操作、下载 item id、自动刷新在途集合等）全部已覆盖，X-Forward-Skip-Redirect-Probe 是 HTTP 头字典键、不是持久化键",
            "强制解包全仓再扫（无改动）：try!／as!／显式强制解包仍为零，仅剩 NetFetch.swift 三处 WKNavigation! 协议签名（WKWebView 代理方法约定，改不了）；BackupCrypto 的 $0.baseAddress!（v2.7x 已改 guard）与 DLNA 的 NWEndpoint.Port(rawValue: 1900)!（已改 guard）复核仍为 guard 形态，未回退",
            "主线程阻塞复核通过（无改动）：全仓无 DispatchQueue.main.sync；四处信号量等待均不在主线程——JS 同步取数在 JS 专用串行队列（reqBlock／Widget.http）、HLS 代理取段在代理后台队列（等待=超时+3）、SMB 分片读在代理线程（60 秒封顶）、本地代理启动 2 秒封顶（SpiderBridge 与 SMB 的 ensureStarted 调用点已在 v2.24 改走后台）；全仓无 Thread.sleep，只剩 Task.sleep 异步等待",
            "超时口径齐全（无改动）：NetFetch 20／12／25 秒、Jar 15／95／60 秒、TMDB 主路 12 秒／转发 30 秒、模块 tmdb 12 秒、JS 同步取数按模块 timeout＋5 秒封顶、HLS 取段默认 15 秒、SMB 建连 30 秒／分片读 60 秒；Emby 与 TMDB 其余异步请求走 URLSession 默认 60 秒请求超时，无无限等待",
            "恢复链路复查通过（v2.59／v2.70 口径，无改动）：设置全量写回、配置与模块先清后写（备份外的旧文件删除，不留残线）、恢复后 FWDColumnCache.clearAll（只在备份含模块时跑——无模块则模块未动、无需清）；历史文件按 payload 形状路由到 history-store.json 或 history.json，写错文件即被静默忽略的坑已在 v2.59 修掉；downloads.json 与已下载媒体仍有意不进备份（清单无媒体文件会悬空）",
            "更新日志现 111 条（含本条）、严格降序、无重复，v2.90 置顶",
        ]),
        Entry(version: "v2.89", title: "配置与线路深挖·自动刷新戳修", lines: [
            "自动刷新修一处真缺口：刷新戳原来在拉取之前就写上，一次拉取失败（断网、Render 休眠、404）会让该线路 12 小时不再重试，卡片新鲜度还谎称刚刷新过；现只在真正拉到字节后才打戳，失败下次进前台即重试；另补一个在途集合顶替旧戳的防重复拉取作用",
            "自动刷新触发口径补齐：注释写的是「回到前台时」每 12 小时拉一次，实际只在冷启动跑一次——常驻后台几天不杀进程的用户永远等不到刷新；现回到前台也跑一次自带 12 小时门限的检查，门限内直接跳过",
            "配置体检补服务配置段（真缺口）：原来只测站点连通，Jar 口令、网盘凭证、TMDB 密钥、已装模块这四类常见「播不了」原因没有任何检查；现体检开头先过这四行（只读本地配置、不发网络）：Jar 地址＋口令是否已配、网盘凭证配了几项、TMDB 密钥填没填／增强开没开、装了几个模块及几个带校验提示；未配置项显示灰色提示、不标红",
            "刷新链路复核通过（无改动）：长按单线更新无 12 小时门限，拉取成功后打戳，新内容解析失败保留旧版并报原因；↻ 全更按序逐条、失败计入汇总 toast，本地／单文件线路跳过不计；别名与分组存在独立映射，刷新只改站点数，备注名、分组与当前活动线路不受影响；新鲜度取 max(addedAt, lastRefreshAt)",
            "单文件导入三路回归自测通过：镜像脚本 r9-config-selftest.py 45 项全过——py 合成站 api local-spider://… 判 spiderPY、JS 合成站 api bundled-engine.js 判 spiderJS；py-import:// 与 js-import:// 源地址的线路跳过自动刷新与全更、加入搜索 py/JS 池、资源库直开走本地文件；local-spider:// 与 local-rule:// 只拼本地路径、不走 12 小时远程缓存；重复导入同名文件覆盖原文件、同一线路 id，不产生重复线路",
            "更新日志现 110 条（含本条）、严格降序、无重复，v2.89 置顶",
        ]),
        Entry(version: "v2.88", title: "UI·Rex 核查·失败态归一", lines: [
            "玻璃常量全仓再扫：骨架行头像占位圆角 9 改走 Theme.smallRadius（与 v2.79 模块图标 9→smallRadius 同口径）；其余手写圆角均为微图形、不属卡片规格，不收编——热力格 3／图例 2／周柱 4、骨架文行 4–6、字幕条 8、统计浮层 6、Emby 进度条 2；快进预览浮卡 18 配不透明深底（视频上可读性配方），不套玻璃；播放器玻璃（控件专用小阴影配方）复核通过无改动；动画字面量仍只剩 Discover hero 自动轮播 0.45 秒唯一例外",
            "触感复核（真缺口）：双击快进与单击显隐 chrome 原先各自认同一组点按——一次双击先触发单击（chrome 翻一次＋震一次），再触发双击（快进＋又震一次）；现两半区各走双击 exclusive 单击的手势，双击只快进、只震一次、不再误触 chrome，单击显隐延后约 0.3 秒等双击失败（标准做法）；其余点按／长按／拖动逐格震动复核无重复触发——逐格震动只在跨格时震，松手确认震一次且不受逐格开关影响；NavigationLink 行卡的 simultaneousGesture 补震与链接本身不冲突（链接不自带震动）",
            "空状态／错误态文案归一（真缺口，8 处）：CMS／py／JS／Jar 四路详情加载失败与四路站点列表加载失败此前各写各的——CMS 详情是固定句「详情加载失败，稍后重试」（原因被吞、无重试钮），py／JS 两路列表与详情是等宽诊断文（无标题、无重试钮），Jar 两路是诊断文当标题＋手写玻璃重试钮；现全部走 EmptyStateCopy.loadFailed：标题统一「没拉到数据」、原因进 message、「重新加载」重试；py／JS／Jar 的蜘蛛／规则诊断文本原样保留在 message 里；重试接各自现成重载口（CMS 列表 loadHome、py／JS／Jar 列表 prepare、Jar 详情 loadDetail），CMS／py／JS 详情把一次性 .task 抽成 loadDetail＋reloadNonce 供重试重跑",
            "复核通过无改动：其余全页空态均走共享 EmptyStateView——本地为空「还没有…」（记录／收藏／下载／追剧／资源库／模块／搜索未配／Emby 空库）、加载失败「没拉到数据」＋「重新加载」、零结果「没有搜到结果」；发现页单行失败仍是行内「这一行没拉到数据」＋行内重试（行级失败不升全页）；行内占位文案「暂无选集」「暂无简介」「还没有本机备份」不与全页空态冲突",
            "更新日志现 109 条（含本条）、严格降序、无重复，v2.88 置顶",
        ]),
        Entry(version: "v2.87", title: "性能深挖·冷启动与缓存复核", lines: [
            "冷启动检查点回归核对通过（无改动）：任一榜单首落即记「发现内容已出」（applyList 顶部，守卫只记一次；v2.78 已修只在 trending 落定时记的缺口）、缓存画出即记、TMDB 未开记「发现内容未启用（TMDB 未开）」、六榜全挂且内容未出过屏才记「发现内容加载失败 · 6 个榜单均未取回」（已出过屏时行内失败态与重试按钮已可见，不重复记）；无可用配置时记「线路解析失败 · 无可用配置」（v2.68），三段对照齐全",
            "PosterCache 内存分级与警告阶梯回归核对通过（无改动）：6 GiB 以上 160MB／4 GiB 以上 120MB／其余 48MB；每次内存告警先清缓存再把上限减半（160→80→40→20→12MB 下限，本轮启动内不回升）；设置页缓存页显示的数字就是实际生效的上限（effectiveLimitMB 与 totalCostLimit 同源）；磁盘层 150MB 最旧优先淘汰不受内存告警影响",
            "图片并行解码回归核对通过（无改动）：decodeOffActor 走 detached utility 任务，解码不再串在 PosterStore 串行执行器上，滚动时多张海报并行解码；兜底路径（UIImage(data:) 懒解码）也在后台线程强制解码成封顶位图，不在主线程首绘时解码；网格 480px／hero 900px／环境光 240px 分级解码上限未变",
            "py 预热不阻塞配置解析回归核对通过（无改动）：解析启动的同时另起 utility 任务对活动配置文件做原始字节扫描（\".py\"，与 Site.kind 判定同口径、不解码），命中即并行预热，解释器冷启与 700+ 站 JSON 解码重叠；prewarm 只触发一次的守卫在运行时串行队列块内判定＋置位，5 路并发只 boot 一次；invoke 用 queue.sync 排队等在途 boot，不重复 boot；解析完成后的精确判定保留作兜底",
            "模块栏目缓存落盘回归核对通过（无改动）：set 写文件（atomic，detached utility）＋ get 先内存、后文件、再 legacy blob 三级读；裁剪 30 条／5MB／24h（超龄先删、再删最旧到限额内）；一次性迁移迁完即删旧键；删模块清其栏目缓存、恢复链路清全部；栏目缓存只缓存第 1 页非空结果",
            "回归自测通过：镜像脚本 r7-perf-regression.py 29 项全过（无 Swift 工具链，以 Python 逐字转写逻辑跑用例矩阵）——内存分档 5 档、降档阶梯 160MB 与 48MB 两档、裁剪边界（超龄／超数／超字节／恰 86400 秒）、打点判定 6 例（trending 首落／非首榜首落／六榜全挂／有缓存全挂／TMDB 未开／六榜全空）",
            "已知边缘两处，不改：①六个榜单都取回空数组时 refresh 仍记「6 个榜单均未取回」——TMDB 榜单实际恒有数据，空数组只在服务端异常时出现，记失败比静默更利于诊断；②栏目缓存 get 在内存未命中时同步读单个小 JSON 文件（主线程，KB 级），改异步的收益小于改动面",
            "更新日志现 108 条（含本条）、严格降序、无重复，v2.87 置顶",
        ]),
        Entry(version: "v2.86", title: "直播深挖·回看类型兜底接完", lines: [
            "线路级 catchup.type 落地（v2.62 留的缺口）：配置 lives 条目里的 catchup.type 此前只解码、从未被读，线路声明 type=shift 却没有 source 模板时频道拿不到任何回看入口；现生效类型优先级为频道级 > 线路级 > shift 合成——线路 type=shift 且无可用模板时同样合成 ?utc={utc}&lutc={lutc}（Unix 秒），线路有 source 模板时仍以模板为准（append／default／shift 皆然，模板优先于合成）；频道级 shift 仍优先于线路模板",
            "#EXTM3U 头部 catchup／catchup-source 默认值接完（v2.62 只接了天数）：头部声明的 catchup／catchup-type 与 catchup-source 现作为全列表默认值，未单独声明的频道按列表级生效；三项优先级与天数同口径——频道级 > 列表级 > 不声明；catchup 与 catchup-type 同义解析、值归一小写，source 三种引号形态都认",
            "EPG 跨午夜与 XMLTV 分钟精度回归自测通过（镜像脚本 37 项全过，无 Swift 工具链、以 Python 逐字转写逻辑跑用例矩阵）：JSON 节目单 23:30–00:30 结束 +1 天、end==start 同样 +1 天、跨午夜前后 contains() 均真；XMLTV 时间戳秒±时区、分钟±时区四档都解析、分钟档与秒档同分钟对齐、非法串解析失败；「超出回看范围」判定复核——8 天前开播／7 天回看期显示超期、6 天前给回看钮、恰在 7 天起点不算超期、未声明天数永不超期、天数 0 当天即超期（与时移钮隐藏口径一致）",
            "更新日志现 107 条（含本条）、严格降序、无重复，v2.86 置顶",
        ]),
        Entry(version: "v2.85", title: "发现页深挖·TMDB 两级回退收紧", lines: [
            "TMDB 两级回退收紧（真缺口）：App 侧 getJSON 原先走 URLSession 默认 60 秒超时，配置地址挂起时六个榜单要等满 60 秒才试转发；现主路 12 秒（与模块侧 tmdbResponse 同口径）、转发路 30 秒（Render 冷唤醒约 15 秒）；非 JSON 体（如挑战页）仍落到转发，与之前一致",
            "测试连接跟上同一链路（v2.76 观察未改，本轮清账）：testConnection 原先只测配置地址，地址死、转发活时报失败而发现页实际能出数据；现先测配置地址（12 秒），不通再测 JarProxy 转发（30 秒），结果写明走的哪条路（「连接成功（经 JarProxy 转发），密钥可用」）；密钥错（401）不重试转发，两路都会是 401",
            "Hero logo 缓存修一处：/images 取数失败时旧代码也把空串存满 12 小时 TTL，标题美术字要到下次启动才有机会重拉；现只有真正拿到 JSON 才写缓存，真正无 logo 的标题仍缓存空串（不每轮重拉），瞬时失败下次刷新即重试",
            "Hero 锚点回归核对通过（无改动）：榜单落定即按锚点 id 重算 heroIndex（v2.76）、位移同时重启 6.5 秒自动轮播窗口；手动滑动重置 lastHeroTouch、自动推进不重置，窗口不双算；邻页边缘泄漏无回归（GeometryReader 显式页宽＋.leading 锚点＋scrollTargetLayout，v2.50 根因已修）",
            "海报 URL 内容寻址缓存回归核对通过（无改动）：磁盘键 SHA256（URL＋尺寸）、150MB 淘汰；TMDB 图变路径必变、新路径即新键，刷新只换上屏 URL；logo 12h TTL 在 TMDB.swift，与发现页缓存新鲜度口径一致",
            "更新日志现 106 条（含本条）、严格降序、无重复，v2.85 置顶",
        ]),
        Entry(version: "v2.84", title: "搜索深挖·计数口径两修", lines: [
            "进度计数修一处真缺口：未知类型站嗅探进 py/JS 池后会被再搜一次，旧代码嗅探时已 tick 一次、搜到时又 tick 一次，done 会超过 total（如「已搜 105/100 站」）；现只有不进搜索池的站（嗅不出类型或无搜索池的类型）才在嗅探时 tick，进池的站只在真正搜到时 tick，熔断补数逻辑不变，正常搜完 done 恰好等于 total",
            "分类无响应提示修一处：CMS 的 catTried 旧代码在池子起跑前就写死全数，搜索中途停止时「CMS 类 N 个站全部无响应」会把根本没试过的站也算进去；现按 handleResult 的实际尝试逐个记，与 py/JS/Jar/模块四池同一口径",
            "v2.75 计数口径回归核对通过（无改动）：底部汇总「试了 N · 有响应 M · 未试 S」与 Diagnostics.log 同组数字（tried/responded/skipped/hits 同批变量）；熔断跳过的站只进「未试」（break 在 tried 自增之前）；嗅探本身不算一次搜索尝试；已停止时不单列未试",
            "年份归一化（v2.54）与同名同年拆卡（v2.64）回归自测通过：镜像脚本 38 项全过——「2024」「2024年」「2024-01-01」归一为同一合并键、不同年份仍拆卡；类型表「喜剧」「纪录片」「动画片」「短剧」「综艺」等含糊项一律 unknown 不拆分，「电影,电视剧」复合串两边都沾也判含糊（无 Swift 工具链，以 Python 逐字转写逻辑跑用例矩阵）",
            "模块组手动折叠存活（v2.54）回归核对通过（无改动）：新模块组到达时只把新组 id 插进 collapsedModules，旧的手动折叠状态不被重算；collapsedModules 只在新一轮搜索开始时清空",
            "超时汇总行文案复核通过（无改动）：「超时/失败」名单只含实际试过的来源（熔断跳过与未识别类型从不进 errorSamples）；CMS 真超时标「12 秒超时」、失败标 shortError 的中文原因；py/JS/Jar/模块标「N 秒超时或失败」（hardTimeout 归零与搜索函数返回 nil 都属此口），不把熔断/未试混进超时",
            "更新日志现 105 条（含本条）、严格降序、无重复，v2.84 置顶",
        ]),
        Entry(version: "v2.83", title: "Emby 深挖·下载按 item id 认片", lines: [
            "「已下载」徽标改按 Emby item id 认片（v2.74 已知限制清账）：下载清单新增 embyItemID 字段（电影=电影 id、剧集=剧集 id），电影详情页已下载只认同 id 的 done 项，同名不同片不再误标；升级前已下载的老条目无 id，回退片名匹配并在源码注释注明（仅老条目仍有误标可能）",
            "下载去重改用 item id + 集号（v2.74 已知限制清账）：enqueue 新增 dedupKey（剧集=系列 id:剧集 id、电影=电影 id），去重不再比对带 api_key 的流地址，token 轮换后重复点下载不再建重复任务；DirectStreamUrl 与 fallback 静态直链都带 api_key，两路同被覆盖；URL 只作落盘地址；失败项不算已存在，重试点下载仍建新任务",
            "v2.74 两处修复回归核对通过（无改动）：电影详情续播读新鲜详情（resumeItem 取 detailItem ?? movie，打开即 itemDetail 重拉服务器当前 PlaybackPositionTicks，列表旧值不再作数）、收藏切换后首页收藏行即时刷新（切换成功发 embyFavoritesChanged 通知，首页只重拉 favorites() 一行，不整页重载）",
            "更新日志现 104 条（含本条）、严格降序、无重复，v2.83 置顶",
        ]),
        Entry(version: "v2.82", title: "播放器深挖·底部弹幕避让字幕", lines: [
            "横滑快进六参数双引擎回归核对通过（无改动）：设置页与播放器内设置 sheet 共用 player.scrub* 六个 AppStorage 键（一屏范围 30%／封顶 600 秒／逐格粗细标准／逐格震动开／原生预览图开／mpv 关键帧跟手开），逐项对过 scrubSpan／scrubTickIfNeeded／scrubMoved／handleDrag／SeekBar 的读用处；4 分钟内短片一律整片映射、逐格步长 2–10 秒×倍率无 0 步长、松手确认震不受逐格震动开关影响；底部进度条拖动同样走 scrubMoved，预览开关双引擎各管各",
            "后台音频与 PiP 复核通过（无改动）：后台音频模式已开；退出播放页时原生引擎在画中画中继续播（teardown 只在非 PiP 时暂停）、mpv 停表；睡眠定时到期只暂停原生引擎且未开画中画时才释放音频会话（.notifyOthersOnDeactivation 让其他音频恢复）；音频中断恢复只对原生引擎续播，mpv 自管",
            "弹幕呈现复核：屏蔽词在 DanmakuStore.load 统一过滤，文件／接口／模块三路弹幕都过同一口；弹幕区限高 45% 在画面上部，字幕轨切换（mpv sid／secondary-sid、原生 legible 组）不碰弹幕 store、互不干扰；双字幕文件版双引擎通用、内嵌轨副字幕仅 mpv 有 secondary-sid（原生引擎无此能力，属引擎差异）",
            "真缺口一处已修：底部固定弹幕（mode 4）原来贴在画面高-110，正好压在字幕区上（主字幕下边距 96、副字幕 148，两行字幕带底衬时顶缘约到高-178）；现改落到高-192，坐在两行字幕之上；更新日志现 103 条（含本条）、严格降序、无重复，v2.82 置顶",
        ]),
        Entry(version: "v2.81", title: "模块深挖·Rex 0.0.9 自定义按钮", lines: [
            "Rex 模块指南上新 0.0.9（自定义按钮与条目菜单）：本地 skill 由 0.0.7 对照新版 zip 全量 diff，唯一变更即 0.0.9 两项（入口 editActions／条目 actions＋顶层回调 {message, refresh}，按钮依赖引擎 0.0.9）；App 本轮对齐落地：入口 editActions 与条目 actions 解析（缺 functionName 的 action 不显示）、回调走现有 settle 泵（支持 async）、编辑页按钮在全局参数页「模块操作」区、条目长按菜单出 actions，refresh:true 自动重载当前栏目（绕栏目缓存），message 进横幅；guide 原示例 Node 沙箱 12/12 通过（收藏开／关、刷新、async 回调）",
            "官方三模块全量自检回归（沙箱 Node 全真，HARNESS OK、零 FAIL）：bangumi 5/5（21／22／47／41／47，每日播出 21 条较 11-29 基线 24 条为当日排播变化）；music-demo 7/7，搜索 1 条；rex-tmdb 4 栏真数据、7 栏无密钥报中文属预期、片单 0 条系 TMDB 官网 CF 挑战已知限制；tmdb 示例 2 栏 NO-KEY、danmu 示例 FIXTURE",
            "字幕 isDefault 选轨复核（无改动）：播放器刷新时取 tracks 首个 isDefault、否则首条；多默认轨取模块顺序第一条，确定性规则；初始集与换集共用同一入口",
            "栏目缓存 TTL 复核：设置页已有档位选择（10 分钟／30 分钟／2 小时／24 小时）与「模块声明优先」说明；本轮补一句默认值口径——默认 30 分钟是 App 求新默认值（指南默认 86400 秒），默认值不动；更新日志现 102 条（含本条）、严格降序、无重复，v2.81 置顶",
        ]),
        Entry(version: "v2.80", title: "收官·Rex 差距清单四版", lines: [
            "更新日志核查通过：v2.70–v2.79 逐条对过第十二次通宵计划文件记录，内容对齐；全仓更新日志现 101 条（含本条）、严格降序、无重复，v2.80 置顶；v2.71 定稿时的「92 条」经数对上（92＋v2.72–v2.79 八条＝100，再加本条 101）",
            "版本口径全查通过：buildLabel、project.yml（2.80／280）、更新日志首条三处一致；全仓其余 v2.70–v2.79 字面量只剩版本注释与条目本身；设置页「更新日志」行与关于页「版本」行均从 buildLabel 自动取，不会再落后",
            "Rex 差距清单四版定稿（结论记计划文件末尾）：三版七项已对齐全部复核，行号随 R3–R10 改动更新——EmbyMovieView（Emby.swift:1439，resumeItem :1478）、catchup 正则（ConfigLoader.swift:176）、首帧分桶（Diagnostics.swift:69／139）、同名同年拆卡与报错中文（SearchView.swift:550／607／1020）、i18n 实时读与弹幕按集兜底（Modules.swift:1840／2084／2165），LiveListParser.swift:42 注释仍是准确现状；v2.72 官方三模块全量回归三条链零缺口；搜索「有响应」tried 口径（v2.75，SearchView.swift:1266）已落实，三版「R6 再写」的待办清账；直播线路级回看兜底（v2.77，LiveView.swift:131）补上三版 catchup 项的残留缺口——三分支统一返 channel.catchupDays",
            "四版仍欠：无待修缺口。平台限制仍在 10 项（动态封面只标注不播、userId／configId 无标识可注、栏目缓存默认 30 分钟有意偏差、i18n 字面量内仍取不到词典、validate.mjs 静态校验跑不起来、TMDB 片单 0 条系官网 Cloudflare 挑战、字幕 isDefault 字段警告、官方 run-module.mjs 未复跑、M3U catchup-source 逐频道属性未接、音乐模块无原生播放器页）；guide 仍为 0.0.7，未见新版（本地官方模块声明最高 0.0.7，music-demo）",
            "本轮只做收官修正，不加新功能",
        ]),
        Entry(version: "v2.79", title: "UI·Rex 细节核查", lines: [
            "玻璃常数全仓扫（v2.69 七处未回退）：卡片圆角只剩 Theme.cardRadius 20／innerCardRadius 16／posterRadius 12／smallRadius 10 四档；本轮修 6 处手写字面量——Emby 服务器切换卡与媒体库 hubRow 的 glassPanel(cornerRadius: 16) 改走 Theme.innerCardRadius，模块列表与目录卡 38px 图标圆角 9、快进预览图圆角 10、进度条预览气泡圆角 8 改走 Theme.smallRadius；其余手写圆角均为热力格 3pt、进度条 2pt、骨架占位 4–6pt 等微图形，不属卡片规格",
            "播放器玻璃复核通过（无改动）：GlassCapsuleStyle／GlassCircleStyle 是播放器控件专用的薄材质＋细描边＋小阴影（radius 6／y 2）配方，与通用 glassSurface（radius 12／y 6）有意区分；白字平铺 chrome、黑底 toast／亮度音量 HUD、字幕黑底条与 hero 文字阴影均为有意设计，非违规",
            "动画常数复核通过（无改动）：全仓手写动画字面量只剩 DiscoverView hero 自动轮播 0.45 秒（Theme.swift 注明的唯一例外，慢速轮播交叉淡入）；其余全部走 Theme.animQuick／animStandard／animFade／animChrome；无系统 sensoryFeedback 与手动 Haptics 双震动，缓存清理的 tap＋success 是点按确认与完成两段",
            "空状态文案复核通过（无改动）：全页空态均走共享 EmptyStateView，加载失败统一「没拉到数据」＋「重新加载」，零结果统一「没有搜到结果」；其余「暂无选集」「暂无简介」「还没有本机备份」均为行内占位文案，不与全页空态冲突",
            "设置页与 Rex 对照逐项核对通过（无出入）：居中大标题、2×2 玻璃快捷瓷砖、分组标题 Theme.section、分组卡片 GlassCard、行内 32pt 缩进 rexDivider、默认 iOS 开关样式；底栏为悬浮玻璃胶囊＋圆形搜索钮（ContentView floatingBar），紧凑模式仅图标；记备查：历史／下载等密集行仍用扁平 Theme.glass（无覆膜无描边），与 LightGlassCard 并置时偏灰，玻璃配方升级（shadow: false 的 glassPanel）留待用户拍板后再动",
            "全仓更新日志现 100 条（含本条）、严格降序、无重复，v2.79 置顶",
        ]),
        Entry(version: "v2.78", title: "性能深挖·冷启打点补齐", lines: [
            "冷启「发现内容」打点补两处静默缺口（真缺口）：①以前只在 trending 落定时记——trending 取失败、但本周热门等行已画出时，内容明明在屏上，打点却永不触发；现任一榜单首落即记（applyList 顶部，守卫仍只记一次）；②TMDB 开着、六个榜单全取不回来时 refresh() 静默 return，首启无缓存用户看诊断只有首帧与线路解析、缺一段像卡住了；现内容至今未出过屏时记一行「发现内容加载失败 · 6 个榜单均未取回」，已出过屏时不记（行内失败态与重试按钮已可见）",
            "冷启三打点回归通过（无改动）：v2.68 补的两条静默日志仍在——无配置时「线路解析失败 · 无可用配置」（ContentView:126）、TMDB 未开时「发现内容未启用（TMDB 未开）」（DiscoverView:126）；首帧／线路解析／发现内容三段均带启动后毫秒（msSinceStart），诊断卡与导出文本共用 timingSummary",
            "图片并行解码与内存告警阶梯复核通过（无改动）：解码仍走 Task.detached 并行（PosterStore.decodeOffActor，磁盘命中与网络取回两路都走）；in-flight 表按 URL 去重；内存告警阶梯仍为基础分档 >> 步数、下限 12MB（6 GiB 机型 160→80→40→20→12MB），上限降档后本轮启动内不再回升；自测 r8-perf-selftest.py 重跑 30 项全过，另补 v2.78 两处修复的镜像用例",
            "py 预热单发守卫复核通过（无改动）：prewarm 守卫判定＋置位仍在串行队列块内（PythonRuntime:55-57），5 路并发只 boot 一次；invoke 仍用 queue.sync 排队等在途 boot，不重复 boot；ContentView 扫描与解析并行（先 detached 扫描 \".py\" 再解析，解析后精确判定作兜底）口径未变；全仓更新日志现 99 条（含本条）、严格降序、无重复，v2.78 置顶",
        ]),
        Entry(version: "v2.77", title: "直播深挖·回看天数兜底", lines: [
            "线路级回看兜底丢天数修好（真缺口）：频道无自有模板、走线路级 catchup 时 effectiveCatchup 第三分支返回 (source, nil)，#EXTM3U 头部的列表级 catchup-days 与频道级声明都被丢掉——超期节目仍亮「回看」钮、播放器「-30 分钟」时移也不受天数约束；现三条分支统一返回 channel.catchupDays（自有声明或列表级默认值，未声明仍为 nil = 不限期），catchupExpired 与时移钮 days == 0 隐藏随之生效",
            "EPG 跨午夜节目修正（真缺口）：模板模式 JSON 节目单只给 HH:mm、按今天拼日期，23:30–00:30 的节目 end 早于 start——正在播永不显示、未播完就亮「回看」钮；现结束不晚于开始时顺延一天；XMLTV 全日期形态不受影响",
            "XMLTV 分钟精度时间戳补回退（真缺口）：只给到分钟的源（\"202511111930 +0800\" / 无时区 \"202511111930\"）旧口径解析失败、整条节目被静默丢弃、频道显示无节目；现补 yyyyMMddHHmm Z / yyyyMMddHHmm 两档回退（仍按分钟对齐），秒级格式优先不变",
            "catchup 模板回归：r2-catchup-selftest.py 重跑 24 项全过（原 19 项＋线路级兜底天数 5 项新用例：列表 7 天／频道 3 天／无声明 nil／天数 0 隐藏时移／无占位符线路模板返 None）",
            "EPG 分钟对齐与时移入口回归通过（无改动）：频道列表与节目单 sheet 共用 epgTickStart（下一个整分钟起拍、60 秒一拍），节目交接时刻正好重绘；时移钮只在有占位符的生效模板且 catchupDays != 0 时出现（LiveView.effectiveCatchup 已判 hasPlaceholder，PlayerView:1251 再验）；全仓更新日志现 98 条（含本条）、严格降序、无重复，v2.77 置顶",
        ]),
        Entry(version: "v2.76", title: "发现页深挖·hero 锚点对齐", lines: [
            "hero 锚点错位修好（真缺口）：v2.67 只修了锚点 id 消失的情形，锚点 id 仍在榜但换了位置时没修——榜单每天重排，旧锚点常在新榜里换到别的序号；scrollPosition 跟着 id 走，heroIndex 却只在 id 值变化时才更新，圆点、环境光、自动轮播三处仍指旧序号，与可见页错位。现 syncHeroPosition() 每次榜单落定都按锚点重算 heroIndex，位置变了还重开 6.5 秒自动轮播窗口，免得用户刚被换页又被自动轮播再 yank 一次",
            "榜单刷新海报缓存失效口径核对通过（无失效动作）：海报缓存按图片 URL 本身键（SHA256（URL＋尺寸），内存＋磁盘两级），TMDB 海报／背景图 URL 是内容寻址的——图变了路径必变、新路径即新键、旧文件随 150MB 淘汰清掉；刷新只换上屏的 URL，PosterImage 在 urlString 变化时重跑加载任务。口径已写进 DiscoverView.refresh() 注释",
            "hero 标题美术字缓存补 12 小时 TTL（真缺口）：TMDBClient.logoCache 按片名 id 存 logo URL 字符串、无过期，TMDB 那边换了 logo 文件、本进程内仍用旧 URL 直到重启；发现页自己的 logos 字典每次落榜都剪枝，只有这份静态缓存能活过刷新。现存入时记时间、12 小时过期（与发现页缓存新鲜度口径一致），过期重拉 /images",
            "TMDB 三级链代码侧复核通过（无改动）：App 侧 getJSON（TMDB.swift）与模块侧 tmdbResponse（Modules.swift:1872 起）仍是两级自动——配置地址（默认 api.themoviedb.org）→ JarProxy 转发（12 秒模块侧、URLSession 默认 60 秒 App 侧），api.tmdb.org 短域名只是设置页可手动填的地址选项、不走自动切换；沙箱参考实测：三路无 Key 均 1–3 秒回 TMDB 原文 401（Invalid API key），图片直连与 /tmdbimg 转发均回 404（假图名不存在、链路本身通）；JarProxy 首击曾 15 秒超时，系 Render 免费实例冷唤醒、重试即 3.1 秒回 401。另记一处观察未改：设置页 testConnection() 只测配置地址、不走转发兜底，配置地址死但转发活时探针会报失败、而发现页实际能出数据",
            "全仓更新日志现 97 条（含本条）、严格降序、无重复，v2.76 置顶",
        ]),
        Entry(version: "v2.75", title: "搜索深挖·有响应计数口径", lines: [
            "「有响应」计数口径落实（真缺口，差距清单三版唯一遗留项）：底部汇总与无结果提示此前用 total − responded 当「超时或失败」，熔断跳过的站与嗅探不出类型的站从未试过也被算成超时／失败；现新增 tried（实际试过）计数——CMS 每起 handleResult 记一次、py／JS／Jar／模块每起实际尝试记一次，嗅探本身不算尝试；汇总分母改 tried，跳过的站单列「未试」（skipped ＝ total − tried），失败数 ＝ tried − responded；已停止时不单列未试（剩余来源是没轮到）。同一组数字写进诊断日志（Diagnostics.log「搜索」，与底部汇总同一口径）",
            "模块分组折叠回归通过（无改动）：新搜即清 collapsedModules，流式到达时只折叠新到的组（modOut.count > 1 才插），手动展开／折叠不再被后到的模块组冲掉；首组默认展开、零结果模块进折叠的「模块无结果」行",
            "年份归一回归通过（无改动）：normalizedYear 取首个 (19|20)\\d{2}，「2024」「2024年」「2024-01-01」同归「2024」；同名分组键、年份筛选 chips、卡片副行三处共用归一后年份，模块四位年份天然幂等",
            "超时底部汇总回归通过（无改动）：五池失败采样均 cap 3（CMS 失败与 12 秒超时各一、py／JS／Jar／模块各一），无结果时 failureNote 列出、有结果时 finalNote 追加「超时／失败：」行；整类零响应与熔断跳过说明进括号附注；全仓更新日志现 96 条（含本条）、严格降序、无重复，v2.75 置顶",
        ]),
        Entry(version: "v2.74", title: "Emby 深挖·续播与收藏同步", lines: [
            "电影详情页续播位置改读新鲜详情（真缺口）：续播条／「继续播放」／还剩分钟数此前全读进页时的列表项 positionTicks，列表行可能是旧数据（别处看过／进页前加载的）；现详情页拉到的 itemDetail 一到就改用它的 PlaybackPositionTicks，进度条与起播位置同步变新；列表项仍作进页前的初始值",
            "收藏切换后首页收藏行即时刷新（真缺口）：Emby 首页只在切服务器时整页重载，电影页点收藏／取消收藏后回首页收藏行还是旧的；现切换成功发 embyFavoritesChanged 通知，首页只重拉收藏一行（favorites()，24 条上限），不整页重载",
            "多服务器海报隔离复核通过（无改动）：海报缓存键 emby|服务器 id|条目 id，磁盘文件名前缀 emby-<服务器 tag 12 位>-<hash>.img；删服务器时只清该服务器的海报（PosterCache.clearEmbyPosters(serverID:)），缓存页 Emby 海报用量行与清缓存按钮同口径；v2.55 前的旧文件无前缀、不动，随正常淘汰清掉",
            "剧集下载去重与完成提示回归通过（无改动）：enqueue 按下载地址去重（同地址非失败态直接返回已有项，单集页「已经下载好了」／在下中继续跟踪、整季已下完的计入批次总数）；单集与整季的完成／失败提示走 pendingDownloads 跟踪＋下载页内提示，系统通知在文件与 HLS 两路下完时都发；暂停的集不计入完成、删集后整剧下完标记失效",
            "电影下载角标复核通过（已知局限，不改）：已下载按片名匹配（vodName == 电影名），同名不同片会误判；下载地址去重在 token 轮换后可能漏判（回退直链带 api_key），改键风险大于收益，记入计划文件备查；全仓更新日志现 95 条（含本条）、严格降序、无重复，v2.74 置顶",
        ]),
        Entry(version: "v2.73", title: "播放器深挖·预解析统计", lines: [
            "下集预解析加统计（真缺口）：此前只记一条失败日志，命中率看不见；现 TimingStats 新增预解析台账（触发／命中／失败／平均耗时），诊断卡与导出文本共用 timingSummary() 一并带出——「下集预解析 N 次，命中 M 次（X%），失败 K 次，平均 Yms」；命中只在切集消费到预解析结果时记（PlayerView 以 prefetchedEpisodes 集合为准，首集初始解析与换线同步解析不算命中，换线清空集合）",
            "起播「解析」指标去污染（真缺口）：prefetchNext 的后台蜘蛛往返此前也调 recordResolve，一次冷 Jar 预解析能把起播解析平均拉高几秒；现预解析走自己的台账，解析段只记用户当下等待的三处——详情页首解析、切集、换线",
            "预解析失败不阻塞当前集复核通过：prefetchNext 在后台 Task 里跑，失败只记台账＋一条诊断日志、重 arm 一次重试（进度到阈值＋15%）；当前集播放不受影响，切集失败仍停在当前集只弹原因；三段打点链路齐全——解析（DetailView／切集／换线）、首帧（首集一次、原生／mpv×点播／直播四桶）、HLS 播放列表／分片（LocalProxyServer，缓存命中另计）",
            "弱网缓冲策略复核通过（无改动）：原生 VOD 开播前向缓冲 10 秒、起播 1 秒后长回 60 秒，直播 0 秒贴 live edge 且暂停不断网；mpv 缓存 120 秒／256 或 128MiB（按内存分级）／60 秒预读、cache-pause、流缓冲 1MiB、网络超时 30 秒＋断线重连（5 秒封顶退避）、音频时钟同步＋丢帧；看门狗分层——首卡 15 秒、恢复中 25 秒",
            "mpv 首帧画质上限复核通过（无改动）：启动即按保存的画质档设 hls-bitrate（1080=8Mbps／720=4.5Mbps／480=1.8Mbps，自动不限），与原生 preferredMaximumResolution／preferredPeakBitRate 同数；HLS 探测收窄（.m3u8 用 512KiB／1 秒、其余 2MiB／2 秒），原生 startsOnFirstEligibleVariant 先上最低码率再爬升",
            "横滑快进六参数回归核对通过（无改动，不许回退）：设置页与播放器内设置 sheet 共用 player.scrub* 六个 AppStorage 键（一屏范围 30%／封顶 600 秒／逐格粗细标准／逐格震动开／原生预览图开／mpv 关键帧跟手开），逐项对过 scrubSpan／scrubTickIfNeeded／scrubMoved 的读用处；4 分钟内短片一律整片映射，松手确认震不受逐格震动开关影响；全仓更新日志现 94 条（含本条）、严格降序、无重复，v2.73 置顶",
        ]),
        Entry(version: "v2.72", title: "模块深挖·官方模块回归", lines: [
            "官方三模块全量自检回归（沙箱 Node 全真测试，shim 与当前 Modules.swift installShim 逐行一致）：bangumi 5/5 真数据（每日播出 24、近期注目 22、排行榜 47、年度新番 41、分类 47，条数与 11-28 基线一致）；music-demo 7/7 真数据，搜索 0→1 条；rex-tmdb 4 栏真数据（近一月地区剧集／综艺各 40、热门／最新电影各 20），7 栏无密钥报中文「未配置 TMDB 密钥」属预期，片单 0 条系 TMDB 官网 Cloudflare 挑战已知限制；零 FAIL",
            "Widget API 三条链逐条对源码核实无缺口：① Widget.i18n 顶层实时读 WidgetMetadata.i18n（Modules.swift:1838 起，r5-i18n-test.js 顶层调用与入口调用双 PASS，译文均返回）；② 弹幕按集匹配兜底（2084 起注释、2165 起取集逻辑，r5-danmu-chain-test.js fixed 9/9 PASS：第 5 集拿第 5 集弹幕、有编号仍按号匹配、超范围集号 clamp 到末集）；③ globalParams 变更失效栏目缓存（保存后 load(reset:bypassCache:true) 立即重拉；缓存 key 由合并参数生成、已存全局参数必进 key，改参后旧 key 数据不会被命中）",
            "修一处过期注释：FWDStore.savedGlobalParams 文档仍写「无设置 UI 写入」，v2.39 全局参数编辑器早已写入，改述为现况；其余三条链代码零改动；全仓更新日志现 93 条（含本条）、严格降序、无重复，v2.72 置顶",
        ]),
        Entry(version: "v2.71", title: "收官·Rex 差距清单三版", lines: [
            "更新日志核查通过：v2.61–v2.70 逐条对过第十一次通宵计划文件记录，内容对齐；全仓更新日志现 92 条（含本条）、严格降序、无重复，v2.71 置顶；v2.60 定稿时的「81 条」经数对上（81＋v2.61–v2.70 十条＝91，再加本条 92）",
            "版本口径全查通过：buildLabel、project.yml（2.71／271）、更新日志首条三处一致；全仓其余 v2.61–v2.70 字面量只剩版本注释与条目本身；设置页「更新日志」行与关于页「版本」行均从 buildLabel 自动取，不会再落后",
            "Rex 差距清单三版定稿（结论记计划文件末尾）：二版六项仍欠全部清账——Emby 电影详情页（v2.61，Emby.swift:1414 起）、列表级 catchup-days 与 catchupType（v2.62，ConfigLoader.swift:104／LiveListParser.swift:42，含 ${(b)…} 带括号模板根因修复）、首帧分桶（v2.63，Diagnostics.swift:65）、同名同年拆卡与搜索报错中文（v2.64，SearchView.swift:541／1034）；另新对齐两项——Widget.i18n 顶层实时读词典、弹幕按集匹配兜底（v2.65，Modules.swift:1829／2084，源码行号已核）",
            "三版仍欠改列既定口径：搜索「有响应」计数（熔断跳过的站不采样、只记实际试过的站）是 v2.54 既定口径而非待修缺口，v2.75（R6）再把它写进代码注释与诊断；除此之外无待修缺口。平台限制仍在 10 项（动态封面只标注不播、userId／configId 无标识可注、栏目缓存默认 30 分钟有意偏差、i18n 字面量内仍取不到词典、validate.mjs 静态校验跑不起来、TMDB 片单 0 条系官网 Cloudflare 挑战、字幕 isDefault 字段警告、官方 run-module.mjs 未复跑、M3U catchup-source 逐频道属性未接、音乐模块无原生播放器页）；guide 仍为 0.0.7，未见新版",
            "本轮只做收官修正，不加新功能",
        ]),
        Entry(version: "v2.70", title: "稳定扫荡·备份白名单补齐", lines: [
            "备份白名单补齐（真缺口）：全仓 UserDefaults 键逐个对白名单核查，10 组持久化设置恢复时被悄悄丢弃、还原后无声回默认值——drpy 本地存储、触感开关、HLS 去广告上次统计、直播收藏／自定义分组／折叠与选中态（含分源 live.*.<后缀> 键）、搜索偏好与历史、紧凑底栏、追剧更新提醒开关、下载完结标记与断点续传数据、诊断日志与起播打点（含首帧分桶）。现全部进白名单；downloads.json 清单与已下载视频文件仍不进备份（清单没了媒体文件会悬空、视频本身太大）",
            "Emby 电影详情页复查通过：v2.61 新增的页面状态全是 @State 临时态（detailItem／收藏／下载提示），无新增持久化键；续播位置与 IsFavorite 每次从服务器现取，下载态由 DownloadManager 现算——备份侧无缺口，不用补",
            ".guagebak 恢复复查通过：设置全量写回、配置与模块先清后写（删线不复活）、历史按 payload 形态分流到 history-store.json／history.json 并清对端、恢复后 FWDColumnCache.clearAll 仍在（v2.59 修的旧模块栏目缓存复活未回归）",
            "诊断可见性复查通过：首帧分桶（原生／mpv × 点播／直播）由 timingSummary() 一并带出，诊断卡与导出文本共用同一行；recordFirstFrame 只在播放器首次进入播放时记一次，引擎与直播标志由 PlayerView 现场传入",
            "强制解包／主线程阻塞／超时口径全仓再扫无改动：try!／as!／显式强制解包仍为零（仅剩 WKNavigation! 协议签名与 required init 的 fatalError 桩）；无 DispatchQueue.main.sync，四处信号量等待均不在主线程（JS 串行队列、HLS 代理后台队列、SMB 代理线程、2 秒封顶的本地代理启动）；超时口径齐全——NetFetch 20／12／25 秒、Jar 15／95／60 秒、模块 tmdb 12 秒、JS 同步取数按模块 timeout＋5 秒封顶、HLS 15／8 秒、SMB 建连 30 秒／分片读 60 秒（代理线程），Emby／TMDB 走 URLSession 默认 60 秒异步超时、无无限等待",
        ]),
        Entry(version: "v2.69", title: "UI·Rex 细节核查", lines: [
            "触感双震修好（真缺口）：播放/暂停按钮先震 medium、togglePlay() 里又埋了一个 tap()，点一次震两次；自动暂停（播完/中断）无手势也跟着震一下。现 togglePlay() 不再自带触感，两个按钮的 medium() 保留，自动暂停静默。seekBy() 同病：设置页快进/快退钮自带 tap() 又撞上函数内的 tap()，现触感改由手势处各发一次（双击区与设置页按钮），函数内不再埋",
            "主动作触感对齐（真缺口）：详情页主播放钮与 Emby 电影详情页的播放/下载钮一直用轻震 tap()，而 Haptics 文档规定主动作（播放/下载/确认）用 medium——Emby 剧集页、直播回看、历史播放、模块播放早已是 medium。现三处改 medium；收藏切换仍是 tap（与详情页收藏切换一致），点按/选择/主动作三档现全仓一致",
            "四处 sheet 底改环境光（真缺口）：TMDB 详情 sheet、DLNA 投屏 sheet、直播节目单 sheet、同名分组 sheet 的根背景一直是平铺 Theme.bg，与播放器两 sheet、模块全局参数、分组编辑器用的 AmbientBackground 不一致。现四处改 AmbientBackground(imageURL: nil)，与同类 sheet 同口径；白胶囊主按钮、搜索计数徽标（橙/灰语义色）、播放器 scrub 浮层、已看勾白圆均属语义色/既定样式，不动",
            "其余复查无改动：全仓 13 个 List 逐个核对，scrollContentBackground(.hidden) 与行底色清除齐全；动效常量仍走 Theme 四档（quick/standard/fade/chrome，hero 自动轮播 0.45 秒例外），全仓无其余写死时长；「还没有…」（本地本就为空）与「没拉到数据 / 重新加载」（远程拉取失败）两套口径未串味，Emby 电影详情页的 MediaInfoCard 与演职员行空时不渲染、无空态缺口",
        ]),
        Entry(version: "v2.68", title: "性能深挖", lines: [
            "冷启动三打点补齐两处静默缺段（真缺口）：无配置时「线路解析」段整段缺席——首启（未导入任何线路）用户的日志里只有首帧，查该段时像解析卡住了；现 cfg 为 nil 时记一行「线路解析失败 · 无可用配置 · 启动后 Xms」。TMDB 未开时「发现内容」段永不触发；现 load() 的 TMDB 未开分支记一行「发现内容未启用（TMDB 未开）」，说明该段不适用而非加载失败。三段（首帧／线路解析／发现内容）现任何配置下都有交代，诊断卡最近记录与导出文本里可读",
            "冷启动三打点复查通过：首帧（ContentView.onAppear，只记一次）、线路解析（.task 里后台解析完成记站数／解析耗时／启动后毫秒）、发现内容（缓存画出或无缓存首个 trending 落定，只记一次）三处调用点齐全；三段都带启动后毫秒对照；旧数据无影响（打点只写诊断日志，不进聚合结构）",
            "滚动与图片复查通过：海报解码仍走 Task.detached 并行（v2.57，磁盘命中与网络取回两路都经 decodeOffActor，串行瓶颈未回归）；in-flight 表按 URL 去重、预取可取消（滚过站停下未开始的下载）；内存告警减半兜底触发路径核对通过——PosterCache 在主队列监听内存告警，每次告警清内存缓存并把上限减半（160→80→40→20→12MB 下限，本轮启动内不回升），磁盘层不受影响",
            "py 冷启复查通过：预热与配置解析并行（v2.57）无重复预热、无竞态——prewarm 只触发一次的守卫在运行时串行队列块内判定＋置位，两次并发 prewarm 只 boot 一次；首个 py 站打开时 invoke 用 queue.sync 排队等在途 boot 完成，不重复 boot；原始字节扫描（\".py\"，不分大小写）与 Site.kind 判定同口径，解析完成后的精确判定保留作兜底",
        ]),
        Entry(version: "v2.67", title: "发现页深挖", lines: [
            "hero 换榜错位修好（真缺口）：后台刷新把 trending 换成新榜单后，分页锚点 heroScrollID 仍指旧榜的 id——以前只在锚点为 nil 时钉一次；scrollPosition 收到不存在的 id 可能把轮播弹回第 0 页，而 heroIndex／圆点／环境光仍指另一页，三处错位。现每次榜单落定都校验锚点，不在榜内就重钉到当前 hero 页（不是第 0 页，保住用户正在看的那一页）；heroIndex 越界改按 hero 前 8 项夹回（以前按整榜长度夹，超 8 的下标漏网）；旧榜的标题美术字缓存一并清掉",
            "hero／logo／评分行按 Rex 口径代码级复查通过：540pt 全幅 hero、GeometryReader 显式页宽（v2.50 错位根因已修）、logo 上限 250×64 带阴影、无 logo 回退 30pt 重标题、元信息行（类型·年份·类型）＋TMDB 玻璃评分胶囊（非实色块、0 分不显示）、简介两行、圆点（当前页拉长成 18×7 胶囊）、6.5 秒自动轮播＋0.45 秒缓动（既定例外）、封面无播放钮（v2.50 用户定稿）、点按进 TMDB 详情、长按跨线搜索；海报行 112×168、年份＋★评分、右箭头进三列整页网格，均无改动",
            "TMDB 三级链路沙箱复测（无 Key、无 401 以外的断言，结论只作参考、不作真机结论）：直连 api.themoviedb.org 401、短域名 api.tmdb.org 401、JarProxy 转发 401，三路都在 1–3 秒内回了 TMDB 原文错误体（Invalid API key），说明三路都通到 TMDB、转发链路本身没断；图片直连 image.tmdb.org 200、经 /tmdbimg 转发 200。代码侧兜底仍是两级自动（配置地址 → JarProxy 转发），api.tmdb.org 是设置页可手动填的地址选项，不走自动切换",
            "发现缓存新鲜度复查通过：缓存（磁盘，12 小时分级画出逻辑仍在）先画出、后台六榜逐个落定即替换、generation 守卫拦住过期刷新、失败行保留已画缓存行（不弹重试、不闪空态）、缓存只在 trending 非空时重存。换榜时 hero 位置由本轮修好的 syncHeroPosition 钉住，自动轮播 6.5 秒节拍与数据替换不打架：替换只改榜单内容，不碰 lastHeroTouch，轮播按原节拍继续走",
        ]),
        Entry(version: "v2.66", title: "播放器深挖", lines: [
            "横滑快进六参数双引擎复查通过：设置页与播放器内设置 sheet 共用 player.scrub* 六个 AppStorage 键（范围/封顶/逐格粗细/逐格震动/原生预览/mpv 跟手），PlayerView 直读绑定、播放中改档立即生效；横滑手势与底部进度条拖动同走 handleDrag/scrubMoved，范围与震动对原生与 mpv 两引擎都生效，预览开关各管各引擎；逐格倍率只有细/标准/粗三档（0.5/1.0/2.0），不会出现 0 步长",
            "HLS 去广告安全阀触发留痕：此前拟移除时长超总时长一半时整片放行、拟移除量被清零后无任何记录，诊断里看不出「广告段太多、整片被放行」；现 rewrite 回值多带阀值三字段（触发与否/拟移除段数/秒数），代理在诊断日志记「安全阀触发：拟移除 N 段（约 M 秒）超总时长一半，已放行原片」。统计口径复查通过：段数与秒数（EXTINF 求和）与诊断日志、设置页「上次过滤」行同源，都是同一份移除清单；直播与主播放列表本来就不过滤",
            "睡眠定时到点释放音频会话：此前定时只调 pause、会话一直占着——控制中心仍挂着本 App 的播放卡、其他 App 的音频也被一直压住；现定时到点与播完本集两条分支停播后，原生引擎且未开画中画时停用会话（.notifyOthersOnDeactivation，让别的音频恢复）。mpv 自管音频会话、画中画期间播放器归画中画窗口所有，动会话会断续播，故这两路不动",
            "多线全灭最终报错改中文点名：此前梯子走完（重建→切引擎→逐线接力）后 toast 直接拼引擎原文，mpv 的 file-error 是英文；现按 classifyFailure 词表翻成中文原因桶（加载超时/网络/解码/引擎报错），并点名已试线路数，如「播放失败：网络（已试 3 条线路）」。解析失败分支的 reason 本身多为中文常量、其余走系统语言的 localizedDescription，本轮未动",
        ]),
        Entry(version: "v2.65", title: "模块深挖", lines: [
            "官方示例模块全量自测复跑（shim 从当前 Modules.swift 现抽）：bangumi 5/5 栏目真数据（6/22/47/41/47 条）、music-demo 7 栏＋搜索全通、rex-tmdb 4 个纯 HTTP 栏目出数据（40/40/20/20 条）；其余 7 栏无 TMDB Key 按预期报缺 key、片单栏仍是 TMDB 官网 Cloudflare 挑战 0 条（11-17 已定性）、tmdb 示例 1 栏同样无 Key；danmu 示例无真实弹幕服务，链路另用桩服务实测",
            "Widget.i18n 顶层注入修好：词典快照以前只在模块源码求值完后才设，顶层代码调 Widget.i18n 拿到的是原文（入口函数内一直正常）；现 shim 改为调用时实时读 WidgetMetadata.i18n、快照只作兜底，顶层调用与入口调用一致。限制：写在 WidgetMetadata 字面量里面的 Widget.i18n(...) 仍拿不到词典（字面量求值时元数据对象还没挂到全局）——但宿主展示文案本来就走 meta.localized 翻译，模块作者无需在字面量里调 i18n；5 个官方模块目前没有一个调用 Widget.i18n，tmdb 示例只带 en 词典不用它",
            "弹幕三段链按集匹配兜底修好：官方 danmu 示例的 findEpisodes 根本不返回 episodeNumber（还主动丢掉该字段），现行「匹配不到取首集」等于第 2 集起全播第 1 集的弹幕；现全集无编号时按集号索引取集（分集按播出顺序排列），有编号时沿用按号匹配、匹配不到仍取首集，超范围集号 clamp 到末集。桩服务实测：第 5 集拿到第 5 集弹幕、有编号回归不变",
            "动态封面（albumMotionArtwork）surface 结论：仍只标注不播。PosterImage 管线是纯图片（取数＋磁盘缓存＋降采样），接不进视频帧；网格卡内联播等于每个可见 cell 一个播放器（流量／电量／生命周期成本都大），唯一可行的形态是详情 hero 单点静音循环（需新组件＋失败回退静态海报＋与环境光取帧冲突待定）；且 5 个官方模块全查过、没有一个返回该字段，现在建 surface 没有真实内容可验，等有真实模块返回该字段时再做 hero 单点版",
        ]),
        Entry(version: "v2.64", title: "搜索补缺", lines: [
            "搜索失败不再裸露英文：shortError 非 URLError 的尾巴以前直接返回 localizedDescription，桥接／POSIX／解码类失败的原文是英文（\"Connection reset by peer\"、\"The certificate for this server is invalid\"）；现常见英文形态先翻中文（超时／连接被断开／被拒绝／证书或安全连接失败／已取消／域名解析失败／请求过于频繁／未授权／访问被拒绝／资源不存在／服务器错误／返回内容无法解析／网络连接中断），CFNetwork 域名错误按同套错误码直判，已是中文的原文原样过，认不出的保留原文、前面加「搜索失败：」前缀",
            "同名同年电影 vs 电视剧拆卡：同名同年、但一边高置信是电影、另一边高置信是剧集时，现拆成两张卡；只有组内每一条的类型都能高置信归一才拆，任一条缺类型或含糊（无类型、综艺／动漫／纪录片／短剧、裸体裁词「剧情」「动作」「喜剧」）都否决拆分、仍合并。归一化词表写进代码注释：电影类含「电影」／「影片」／movie／film 与「片」尾体裁词（纪录片、动画片单列排除），剧集类为 tv／series／「剧集」与「剧」尾词（短剧／话剧／喜剧／悲剧／正剧／歌剧／舞剧／闹剧单列排除）",
            "自测抓到的真坑已修：第一版「剧」尾裸后缀规则把体裁词「喜剧」误判成剧集、又漏了「剧集」本身不以「剧」结尾；自测脚本 73 项全过后才推仓。残留风险：单个站点把电影错标成「电视剧」时，该条会单独成一张卡（仍能点开播），否决规则已把这种情况压到最少",
        ]),
        Entry(version: "v2.63", title: "播放器打点分桶", lines: [
            "首帧耗时按引擎×内容分桶：此前原生与 mpv、直播与点播的首帧耗时混在一个平均数里（recordFirstFrame 的引擎/直播参数传了却被丢弃），慢到底是哪一路看不出来；现 TimingStats 新增四桶（原生·点播、原生·直播、mpv·点播、mpv·直播），各桶记平均耗时、样本数与慢次数（慢阈值仍是 >5 秒）",
            "诊断卡与导出同步分桶：设置 → 关于的起播打点汇总行追加「首帧分桶：各桶平均…」一段，诊断导出文本顶部同一行同步带出，不用再猜慢的是直播还是 mpv",
            "旧数据兼容：旧版已攒的首帧总汇总（次数/总耗时/慢次数）照常显示，分桶从本版起从零累计；新版首次升级后分桶行要播过片才出现，升级前播过的片只进总汇总、不回填分桶",
        ]),
        Entry(version: "v2.62", title: "直播补缺", lines: [
            "播放列表级 catchup-days 默认值：#EXTM3U 头部声明的 catchup-days（如 catchup-days=\"7\"）现作为全列表默认值，未单独声明天数的频道按列表级生效；频道级声明仍优先（频道 3 天 > 列表 7 天），两者都没有时不限期（旧行为）；回看期校验（节目单「超出回看范围」与时移范围）直接复用生效天数，不用再改",
            "catchupType 落地：shift 模式此前只解析不使用——声明了 shift 却没有 catchup-source 的频道拿不到任何回看入口；现按 SIPTV 约定自动追加 ?utc={起}&lutc={止}（Unix 秒）到频道地址，不用模板也能回看；频道同时声明了模板时仍以模板为准（append／default 与既有展开口径一致：完整 URL 直接用、查询片段拼到频道地址后）；catchup-type 是 catchup 的同义别名，现同义解析",
            "根因修复（回看链路本是死的）：真实线路 16 条 catchup 模板全是 ${(b)…}／${(e)…} 带括号写法，而 expand 与 hasPlaceholder 的正则只认不带括号的 ${b…}——占位符一个都匹配不上，buildURL 原样返回 nil，角标、节目单回看钮、时移钮全都不出；现两种写法都展开（分组序号不变），并用真实模板原文自测通过；线路级 catchup 的 type 字段与列表级 catchup／catchup-source 默认值本轮未动",
        ]),
        Entry(version: "v2.61", title: "Emby 电影详情页", lines: [
            "Emby 电影终于有详情页了：之前点电影卡直接进播放器、连简介都看不到；现与剧集页同规格——环境光海报底、Emby 评分星条、简介、媒体信息卡（来源／类型／年份／评分／分级／片长）、演职员横滑行；入口不变（首页各行与媒体库电影卡点按），剧集页与 Episode／Video 不动",
            "播放钮走现有取流链路（streamURL → 单集播放器），并把服务器的续播位置经 PlayerView resumeAt 接上：看到一半的电影显示「继续播放 · 还剩 X 分钟」并带进度条，剧集页此前没接续播位置",
            "收藏／下载复查结论：剧集页本身两者都不展示（无收藏控件、下载只走单集右键菜单）；电影无集列表可挂动作，故详情页直接补上——收藏走首页收藏行同款 setFavorite（状态取自全条目 UserData.IsFavorite，客户端新增解析），下载走剧集页同款 DownloadManager 入队（片名归档），已下载显示「已下载」不再重复入队",
        ]),
        Entry(version: "v2.60", title: "收官·全量复查与更新日志", lines: [
            "更新日志补齐第十次通宵全部 11 轮（v2.50–v2.60）：发现页三修、更新日志与版本口径复查、模块深挖、播放器深挖、搜索深挖、Emby 深挖、直播深挖、性能深挖、UI 核查、稳定扫荡、收官，全仓共 81 条、严格降序、无重复，当前版本置顶高亮",
            "Rex 差距清单二版定稿（已对齐/平台限制/仍欠，结论记计划文件）：自一版后新对齐——预告片播放入口（v2.39）、全局参数设置入口（v2.39）、模块超时点名四条可见链路（v2.39/v2.54）、栏目缓存（v2.06）、模块 HTTP 真实状态码与响应头（v2.00）、超时分层与错误分类（v2.01）、官方模块目录预置（v2.02）、fetch 兼容加固（v2.07）、tmdb 错误中文直抛与转发兜底（v2.06/v1.76）、模块卡作者·版本·栏目数与自检留卡（v1.94）；平台限制仍在——动态封面只解码不播、userId/configId 无应用级标识可注、栏目缓存默认 TTL 30 分钟（有意偏差）、Widget.i18n 顶层代码取不到词典、rex-tmdb 官方 validate 静态校验跑不起来、TMDB 片单栏目 0 条（官网 Cloudflare 挑战）、danmu 示例无 episodeNumber 只能按首集匹配、音乐模块无原生音乐播放器页；仍欠——Emby 电影无详情页、播放列表级 catchup-days 默认值未解析、首帧打点未按直播/点播与引擎分桶、同名同年电影与电视剧仍合一张卡",
            "全量复查：版本号三处一致（project.yml 2.60 / 260、buildLabel、更新日志首条）；本夜 11 轮进度记录齐全；本轮不再加新功能，只做收官修正",
            "最终包全项验包：Info.plist 版本与最低 iOS 18.0、buildLabel 新旧计数、主程序 LC_LOAD_DYLIB 的 13 个 @rpath framework 与 Payload/*.app/Frameworks/ 清单逐个对照（含 AMSMB2）",
        ]),
        Entry(version: "v2.59", title: "稳定扫荡·备份恢复三修", lines: [
            "历史备份丢热力台账（实锤已修）：HistoryStore 在 v2.15 已合并为 history-store.json（记录＋每日观看台账）并删了旧的 history.json／daily-watch.json，但备份仍只读旧 history.json——v2.15 之后每次备份都悄悄丢了热力格数据，恢复写回的旧文件在已有合并文件的手机上还会被直接忽略；现备份优先读合并文件（无则回退旧文件），恢复按内容形状分流写回对应文件并清掉对端旧文件",
            "WebDAV 自动备份能恢复了：自动备份上传的文件是 .guagebak 后缀，恢复用的文件选择器只认 .json，从网盘下回来的自动备份在 App 里根本选不上、只能改名再导；现 .guagebak 声明为 JSON 子类型，选择器直接可点（文件本身就是 AES-GCM 加密 JSON 信封，解密流程不变）",
            "恢复模块后栏目缓存失效：栏目缓存的键只有模块 id＋栏目＋参数、不含模块内容，恢复回来的模块会继续吃旧模块的缓存（用户 TTL 最长 24 小时，重启也清不掉、缓存住在 Caches 里）；恢复时模块集合是整批覆盖，现同步清掉全部栏目缓存",
            "诊断「当前 N 条」计数刷新：进关于页时重读一次，之前是初始化时读的旧数、最近记录列表会变、数字不动",
            "全仓再扫结论（无改动）：try!／as!／显式强制解包仍为零（仅剩 WKWebView 协议签名的 WKNavigation! 与 required init 的 fatalError 桩）；四处信号量等待均不在主线程（JS 专用串行队列、HLS 代理后台队列、SMB 代理线程、2 秒封顶的本地代理启动）；模块 settle 泵里的 Thread.sleep(0.002) 只在 JS 线程、RunLoop 未转动时才睡；超时口径齐全——NetFetch 20／12／25 秒、Jar 15／95／60 秒、模块 tmdb 12 秒、JS 同步取数按模块 timeout，其余异步请求走 URLSession 默认 60 秒请求超时，无无限等待；诊断可见性齐全（最近 8 条折叠记录＋分类／次数／时间、起播打点汇总、导出／清除）",
        ]),
        Entry(version: "v2.58", title: "UI 核查·触感补齐与空态统一", lines: [
            "玻璃规格全仓复查（无改动）：全部 List 均已去系统底色（plain + scrollContentBackground(.hidden) + 行底透明）、全部 19 处 sheet 内容均带环境光底（AmbientBackground 或 Theme.bg），无 systemBackground 残留；全仓实色块只剩既定语义——选中态白胶囊、橙色计数徽标（v1.33 口径）、灰色空组徽标、播放器罩层与语义状态点，无裸实色卡片",
            "触感补齐 6 处：直播频道行里的「节目单」钮（行本身已有 medium，钮漏了）、搜索海报卡点按、搜索「模块无结果 / 无结果」两处折叠头、播放设置里音轨与字幕选择行（同 sheet 的倍速行已有 selection，本轮对齐）、模块详情页「播放」主钮与选集瓷砖（对齐详情页选集的 tap 口径）、模块多线路选择行",
            "空态文案统一两处：在线字幕搜索无结果由「没搜到，换个关键词试试」改叫「没有搜到结果，换个关键词试试」，与搜索/模块/Emby 的无结果口径一致；DLNA 没找到设备由裸 Text 改走共享空态（「没有搜到结果」+ 原因进正文 + 「重新加载」重试，点按重跑一次设备发现，此前关掉 sheet 重进才能再搜）",
            "其余复查无改动：动效常量仍走 Theme 四档（quick/standard/fade/chrome，hero 自动轮播 0.45 秒例外）；「还没有…」（本地本就为空）与「没拉到数据 / 重新加载」（远程拉取失败）两套口径未串味——详情页「该线路暂无选集」是行内状态说明、日历「这天没有放送」是按天维度状态、Emby「服务器上还没有内容」与「这个媒体库还没有内容」是不同层级空态，均保留；工具栏与 alert 里的确认/取消钮不补触感（系统 chrome 自带反馈）",
        ]),
        Entry(version: "v2.57", title: "性能深挖·启动打点与图片解码", lines: [
            "冷启动打点二段复盘：v2.46 的三处打点只剩两处——「模块索引」那一处随 v2.50 模块推荐行移除而消失（发现页不再读 index.json，模块索引只在模块页打开时加载、不在启动路径上）；现补第三处「发现内容已出」打点（缓存画出或首个 trending 列表落定时记一次），首帧/线路解析/发现内容三段对照恢复，壳出与内容出的差值即首屏可交互的真实耗时；其余启动路径逐项核查无新增主线程阻塞点（App init 只记时刻与自愈标记、配置解析 v2.03 已在后台、记录/设置两页 isActive 门控、资源库刷新只读 UserDefaults 索引）",
            "图片解码并行化：海报解码此前全在 PosterStore actor 的串行执行器上排队——滚动一屏海报时每张解码（约 5–30 毫秒）都要等前面全部解完才轮到；现解码一步改走 detached utility 任务、多核并行，在途去重表与文件读写仍留在 actor 内；兜底 UIImage(data:) 是懒解码（ImageIO 拒收的数据首次绘制时才在主线程解码），现后台画进位图上下文强制解完、长边仍按 maxPixelSize 封顶，动画图与解码失败时原图返回不丢海报",
            "内存档位复核（无改动）：6 GiB 以上 160 MB、4 GiB 以上 120 MB、其余 48 MB——iPhone 15/16 Pro（8GB）160 MB、iPhone 12–15（4–6GB）120 MB、2–3GB 老机 48 MB，单张 480px 解码约 1.3 MB，档位对应约 35–120 张常驻；cost 按 bytesPerRow×height 实测；告警减半兜底（v2.46）仍在",
            "py 预热提前：预热此前等完整配置解析（700+ 站 JSON 解码）完成后才触发；现解析任务启动的同时另起 utility 任务对活动配置文件做原始字节扫描（\".py\"，与 Site.kind 判定同口径、不解码），命中即并行预热，解释器冷启与配置解析重叠；解析完成后的精确判定保留作兜底，prewarm 只触发一次的守卫不变；无 py 站的用户仍不花这份成本",
        ]),
        Entry(version: "v2.56", title: "直播深挖·回看范围与节目单节拍", lines: [
            "节目单 sheet 分钟节拍补齐：v2.23 的整分钟对齐只覆盖了频道列表，节目单 sheet 里的「正在播 / 回看 / 超出回看范围」用 Date() 现算、打开后会冻结（节目播完仍显示「正在播」无回看钮、跨过 catchup-days 起点仍留着「回看」钮）；现 sheet 的 List 也包进与频道列表同源的 TimelineView（下一个整分钟起、每 60 秒一拍），状态随分钟翻页",
            "无占位符模板不再亮回看入口：回看模板里没有任何起止时间占位符时 buildURL 本就返回 nil，但频道行仍挂「可回看」角标、播放器仍出「-30 分钟」钮，点按只会 toast 失败；现 CatchupTemplate 新增 hasPlaceholder（与 expand 处理的四种占位符一一对应：${(b)…}/${(e)…}、{utc}/{lutc}），effectiveCatchup 在此即判为无回看，角标与时移钮都不再出现",
            "时移补回看范围校验：节目单路径 v2.43 已验 catchup-days、时移路径此前无此校验；现播放器接过生效天数（catchupDays），days == 0 时不显示「-30 分钟」钮，进时移前再按 earliestDate 验一次、30 分钟前已出范围时给中文原因不切台；线路级 catchup 无天数字段、仍不限期",
            "进度条与回看角标布局复查（无改动）：频道行 VStack 里角标在上行 HStack、进度条在下行，两者天然不重叠；375pt 窄屏四件套齐全（角标＋节目单＋收藏星＋播放钮）时名称列约剩 61pt、靠 lineLimit(1) 截断，属既定行为；另记已知缺口：播放列表级 #EXTM3U catchup-days 默认值未解析、频道级 catchupType 只解析未使用（append/shift 在当前模板展开口径下行为一致），本轮未做",
        ]),
        Entry(version: "v2.55", title: "Emby 深挖·海报缓存与下载提示", lines: [
            "离线海报缓存：Emby 海报文件名现带服务器短标签（emby-<12 位哈希>-<内容哈希>.img），删除服务器时只清该台海报、不再留孤儿文件；缓存页新增「其中 Emby 海报」一行（大小＋单独清理）；换服务器隔离复查通过——缓存键 emby|服务器ID|条目ID 在浏览页五处与资源库一处均已使用，内存与磁盘两级都不串台；150 MB 上限与每 20 写一次最旧优先清理复查无改动（单批超量有限，属既有口径）",
            "剧集下载完成提示：Emby 剧集页的下载提示不再停在「已加入下载」——单集下完/失败即时改提示，整季下完汇总「整季下载完成：X 集已下好，Y 集失败」；已下好的集再点下载直接报「已经下载好了」；站内仍不发系统通知（沿用 v2.35 不主动提醒口径，单集完成通知仍只在已授权时发）",
            "下载页分组一致性：Emby 入队与站内线路同形（vodName=剧名、episodeName=第N集），按剧名分组、「已下完」角标、下载中计数均与站内一致；另修一处：下载页海报此前用带 api_key 的 Emby 图片 URL 当缓存键、换 token 即失活，现改走与浏览页相同的稳定缓存键",
            "玻璃规格：Emby 剧集详情页补齐与站内详情页同款——环境光背景改用剧集海报（强度 0.65，缓存键走稳定键）；集数行与「接下来」卡改走 glassSurface（白 0.07 tint＋超薄材质＋渐变描边），此前只有单层 Theme.glass、无 tint 与描边；季 chips 选中白底/未选玻璃与站内分段 chips 已一致，无改动；电影详情页缺失（Emby 电影只有加载器直进播放器、无详情页）记为待办，本轮未做",
        ]),
        Entry(version: "v2.54", title: "搜索深挖·年份与超时汇总", lines: [
            "同名合并年份边界实修：合并键原先直接用原始 vod_year——「2024」「2024年」「2024-01-01」三种写法并存时同一部片会被拆成两张卡；现年份统一取首个 19xx/20xx 四位数，合并键、年份筛选、年份 chips、海报卡副行四处同口径；模块条目本就取 releaseDate 前四位，不受影响；同名不同年份仍各成一张卡、同名同年不同类型（电影/电视剧）仍合一张——类型字段各站写法不统一，进键会误拆",
            "模块组折叠状态修复：每来一个模块结果就整组重算 collapsedModules，手动收起第一组后下一个模块一到又被重新展开；现只把新到的第二组及以后折叠，手动收/展不再被后续流式结果冲掉；第一组默认展开、其余默认收起不变",
            "超时中文汇总补齐：此前只有 CMS 阶段会点名失败站点，py/JS/Jar/模块超时或失败只进「有响应」计数、站名全丢；现四池与 CMS 共用同一份 errorSamples（各 3 条上限、按各池时限点名：py/JS/模块 15 秒、Jar 25 秒），零结果时进无结果页的失败说明、有结果时追加进底部汇总；熔断跳过的站不采样，只记实际试过的站",
            "排序/折叠一致性复查（无改动）：模块组按导入顺序排、置于海报网上方，两浏览器一致、单站模式下隐藏；站点组靠左侧栏筛选、无结果站与无结果模块各自默认折叠成一行计数；站点结果无逐组折叠是既有设计（栏筛选即折叠入口），模块组可逐组折叠是 v2.34 既有设计，两者机制不同但各有入口",
        ]),
        Entry(version: "v2.53", title: "播放器深挖·快进与换线修复", lines: [
            "起播三段打点复盘（无改动）：解析/首帧/HLS 三段打点链路齐全——DetailView 与 PlayerView 的 resolve、首帧、LocalProxyServer 的播放列表/分片均有记录，设置 → 关于诊断卡一行汇总（各段平均耗时、缓存命中、最慢一段）与换线统计可读；已知口径：首帧平均混了直播与点播、mpv 与原生（recordFirstFrame 的引擎/直播参数现被丢弃），后续如需分桶再拆统计结构",
            "双击快进步长实修：设置页存的是 Double（10.0/15.0/30.0），PlayerView 却用 as? Int 读——NSNumber 存 Double 时转 Int 失败，步长恒为 15 秒、改 10/30 秒无效；现改走 NSNumber.doubleValue，双击、快进/快退按钮、播放设置三处入口同修",
            "横滑快进复查通过：设置页与播放器内设置 sheet 共用 player.scrub* 六个 AppStorage 键，PlayerView 直读绑定、播放中改档立即生效；双击是固定秒数、横滑是片长比例，单位不同是设计使然不统一；另修设置页一句过时说明——双击手势层盖在双引擎之上，原生引擎同样可用，并非只走 mpv",
            "自动换线接力实修：换线后新线路解析失败（Jar 冷启动超时最常见）旧代码只弹 toast 就停了，不再试剩余线路；现失败时继续走下一条未试线路，全部试完才报最后一条的失败原因，换线账本每条线路各记一次尝试/成功",
            "换线账本分类补英文：mpv file-error 与 AVPlayer 报错原文是英文，classifyFailure 只认中文关键词、此前一律落「引擎报错」；现补 timed out/timeout、connection/network/refused/unreachable/reset by peer、decode/unsupported/invalid data 三组英文匹配；Jar describe 另补证书类错误中文（此前走默认分支露英文原文）",
        ]),
        Entry(version: "v2.52", title: "模块深挖·缓存与资源链路", lines: [
            "栏目缓存×全局参数复查：缓存键=模块ID|栏目ID|合并后参数JSON，改全局参数必换键、旧缓存永不命中；编辑器保存后立即 bypassCache 重载当前栏目；旧键残留文件靠 30 文件/5MB 上限与 24 小时清理兜底；TMDB 密钥换 key 不改数据、无 key 时栏目失败不缓存，故无需随 key 清缓存",
            "预告去重：trailerOptions 按 URL 去重——previewUrl 与 trailers[0] 常为同一条，旧代码会让预告选择器出现两个同名项，且 ForEach 以 URL 作 id 会撞键",
            "资源链路边界：loadResource 返回空数组时不再直接返回空，改为继续走 loadDetail 兜底，与调用抛错时的回退路径一致；返回非数组结果时原有回退不变",
            "官方示例自检（Node 全真 harness，shim 从当前 Modules.swift 现抽、三模块源码现拉）：bangumi 5/5、music-demo 7/7 栏目不抛错，复测 dailySchedule 9 条、trending 22 条；rex-tmdb 7 栏因本机无 key 报中文未配置密钥、片单 0 条系 TMDB 官网 CF 挑战（已知）；整轮跑时多栏 0 条系本机出口间歇性 stalls，直连复测均秒回，非模块/壳代码问题",
        ]),
        Entry(version: "v2.51", title: "更新日志补齐·版本口径复查", lines: [
            "更新日志补齐核查：v2.39–v2.50 十二条逐条对过第九夜计划文件记录，内容对齐、严格降序、无重复；全仓共 71 条（v1.78 起，v1.88/v1.89 未发版故无条目）",
            "版本口径全查：buildLabel、project.yml（2.51/251）、更新日志首条三处一致；设置页「更新日志」行与关于页「版本」行均从 buildLabel 自动取，不会再落后；全仓其余 v2.49/v2.50 字面量只剩版本注释与条目本身；README 里残留的旧版标题已清理",
            "机动池复查结论（无改动）：WebDAV 自动备份缺配置时的中文提示齐全——无服务器/无口令各有置灰原因与去处指引，选中服务器被删回落第一台；模块超时点名覆盖栏目/搜索/详情/自检四条可见链路，弹幕/资源/字幕三条按 v2.39 既定口径静默吞错",
        ]),
        Entry(version: "v2.50", title: "发现页三修", lines: [
            "发现页「模块推荐」行整个去掉：v2.45 加的行连同发现页里的模块索引加载一起移除，发现页只剩 TMDB 六行；模块入口仍在资源库「模块」页，模块本身不受影响",
            "hero 横滑分页错位修复（用户真机反馈：左缘露出相邻页剧照与半截简介、整页右偏）：根因是 v2.45 分页 ScrollView 用 containerRelativeFrame 量页宽，在嵌套 ScrollView＋顶部 ignoresSafeArea 下首帧会量到含安全区的宽度、页比可视区宽，分页落点整体右偏，且 scrollPosition 初始 nil 时没有任何对齐锚点；现改 GeometryReader 在 hero 一级量真实布局宽、每页显式定宽＋.id＋anchor: .leading，trending 首到即把位置钉到第一页，分页落点只可能是页宽的整数倍",
            "hero 封面「播放」白胶囊去掉：封面只展示；点封面进 TMDB 详情、长按菜单跨线搜索的入口不变",
        ]),
        Entry(version: "v2.49", title: "稳定扫荡·Jar 超时中文", lines: [
            "全仓强制解包复查：唯一真强制解包是 BackupCrypto 生成随机盐时的 $0.baseAddress!，现改 guard（拿不到地址即报错、不再赌它一定合法）；其余 try!/as!/显式 ! 均为零（仅剩 WKWebView 协议签名的隐式解包与 required init 的 fatalError 桩，协议与初始化约定改不了）",
            "主线程阻塞审计：启动路径（配置解析、历史解码、蜘蛛目录清理）与列表滚动路径（海报解码、栏目缓存）均已在后台；三处信号量等待（HLS 代理取流、JS 引擎、SMB 分块读）与本地代理 2 秒握手均不在主线程；其余同步读文件都是单次用户操作的小文件，或命中解析缓存不再重复解析",
            "Jar 超时中文：JarProxyClient 新增中文 describe——/run 95 秒超时与健康检查 60 秒超时不再显示英文原文，超时给「请求超时（95 秒）：可能是实例在冷启动或蜘蛛初始化太慢，稍后再试」；连不上/找不到主机/断连/无网络各有中文原因；冷启动重试仍按「超时」识别，patient 重试不受影响",
            "模块与搜索超时口径复查无改动：模块 60 秒调用预算带模块名栏目名、子请求 20 秒中文、错误分网络/脚本/超时/模块错误四类；搜索短错全中文（请求超时/网络不通/域名解析失败/服务器返回错误状态），12 秒超时与连续失败熔断提示均为中文",
        ]),
        Entry(version: "v2.48", title: "玻璃规格复查·动效与空状态统一", lines: [
            "玻璃规格复查二轮：全仓 List 逐个核对——全局参数、播放线路、在线字幕、画质、播放设置五个 sheet 的 List 原先是系统灰底，现统一走环境光背景＋玻璃；WebDAV 浏览、本地视频、SMB 共享与目录、DLNA 四处列表补内容背景隐藏；备份页、模块设置区、自动备份区复查无实色块（白底胶囊主按钮与选中白底是既定的主操作语言，保留）",
            "动效一致性复核：全仓无裸动画字面量（发现页 hero 自动轮播 0.45 秒慢切是既定例外）；展开切换与加载交叉淡入全部走 Theme 四个动画常量，手感与此前一致",
            "按压反馈统一：NavigationLink 卡片本身不震——模块推荐行、播出日历、模块卡、相关推荐卡、发现页「全部」箭头补上与资源库卡片相同的点按震动",
            "空状态文案统一：加载失败统一叫「没拉到数据」、重试统一叫「重新加载」（发现页、Emby、详情报错横条、日历、CMS/Jar 浏览页共 8 处）；空分组改叫「这个分组还没有线路」，媒体库空态改叫「这个媒体库还没有内容」",
        ]),
        Entry(version: "v2.47", title: "搜索深挖·同名合并", lines: [
            "同名合并按片名＋年份：同名同年份的多站结果折叠成一张卡（角标仍是「N 条线」，点开看各站线路），不同年份的同名片不再错并成一张；没有年份的结果按片名合在一起；「同名聚合」开关保留，关掉即展开看全部",
            "结果卡补年份·类型副行：海报下的第二行现在是「年份 · 类型」（有才显示，类型口径与搜索筛选 chips 一致——站点结果取 type_name/vod_class；模块结果取分类名，没有分类时取 movie/tv 这类媒体类型并转中文）",
            "模块搜索最后一跳：点模块卡片进模块详情页本来就通，但纯 TMDB 类命中常是只有海报简介、没有可播地址的薄条目，详情页会走到死胡同；现在无可播内容时给「跨线搜索找片源」入口，点播放失败时「没有可播放地址」提示旁也有跨线搜索按钮，一步去别的线路找同名片源",
        ]),
        Entry(version: "v2.46", title: "性能深挖·冷启动二段", lines: [
            "冷启动二段：模块索引（读模块 index.json＋解码）此前在主线程同步跑，现改走后台任务，首帧不再等它；线路解析、模块索引、首帧三处耗时记进诊断日志（设置 → 关于 → 诊断里看「冷启动」分类），配置解析本身 v2.03 已在后台",
            "py 首次加载预热：启动后配置落定、有 py 站时在后台悄悄启动 Python 解释器（只触发一次、不阻塞首屏），首个 py 站打开不再等解释器冷启；无 py 站的用户不花这份成本，预热失败不影响、打开 py 站时照常再试",
            "图片解码后台化审计：全仓查完——海报解码在 PosterStore actor 内（不在主线程）、截图 mpv 路已是异步、原生截图是唯一主线程同步解码点，现改异步生成器 API；预览图本来就是异步。主线程解码点清零",
            "内存档随压力自动降：海报内存上限仍按本机内存分档（160/120/48 MB），但每次内存告警除清空缓存外再把上限减半（下限 12 MB），本轮启动内不再回升；磁盘缓存层不受影响，图仍可从磁盘重载；缓存页显示的上限改为实际生效值，降档时注明原因",
        ]),
        Entry(version: "v2.45", title: "发现页手势·模块推荐·行内重试", lines: [
            "发现页手势冲突修掉：hero 轮播不再用分页 TabView，改横向分页 ScrollView（scrollPosition 驱动）；内层只横滑、外层只竖滑，hero 区竖滑不再误触轮播横滑，下拉刷新只在真正到顶时触发",
            "发现页加「模块推荐」行：已装模块里带推荐栏目（标题含推荐/热门/精选，或 id 含 recommend/trending/popular/hot）的各出一张玻璃卡，点按直达该模块的栏目页；没有这类模块时整行不出现",
            "各行加载失败给行内重试：TMDB 六行取数现在区分「拉取失败」与「确实为空」，失败的行保留标题、给「这一行没拉到数据 · 重试」按钮，只重拉这一行；只有六行全空时才整页显示「TMDB 没拉到数据」",
        ]),
        Entry(version: "v2.44", title: "Emby 离线海报·下载·同步时间", lines: [
            "Emby 海报离线缓存：此前海报已走 PosterCache 磁盘层，但磁盘 key 就是带 api_key 的完整图片地址，重新登录换 token 后全部缓存失效；现改走稳定的服务器隔离 key（服务器 id＋条目 id），换 token 不失效、多服务器不串图；资源库的 Emby 海报预取走同一 key，断网时库页仍有图",
            "Emby 内容接入下载页：剧集详情页集数行新增长按菜单「下载这一集」「下载整季（当前季全部）」，走现有下载引擎（PlaybackInfo 取直链，m3u8 走 HLS 下载、文件走普通下载），按剧名分组显示、已下完角标与普通下载一致；取不到地址或探到不可下载时给中文原因",
            "服务器卡加「上次同步」：设置 → 媒体服务器里每台 Emby 服务器卡下显示上次同步时间（MM-dd HH:mm，未同步过显示「尚未同步」）；首页成功拉到媒体库即记一次同步，登录新服务器也记一次",
        ]),
        Entry(version: "v2.43", title: "直播时移·频道级回看", lines: [
            "M3U 频道级回看接线：解析 #EXTINF 行的 catchup / catchup-source / catchup-days 属性；频道自带回看模板时优先于线路级 catchup，没有时回落线路级；完整 URL 模板直接用，append 模板拼到频道地址后；${(b)/(e)} 与 {utc}/{lutc} 两种占位符都展开",
            "频道行「可回看」角标按频道级或线路级任一有回看就显示；节目单里超出 catchup-days 回看期的节目不再给「回看」按钮，改显示「超出回看范围」；未声明天数的频道/线路不限期，沿用旧行为",
            "直播时移：支持回看的直播频道在播放器底部加「-30 分钟」按钮，按当前时间前推 30 分钟拼回看地址播，模板拼不出来给中文原因；时移中出现「回直播」按钮，一键回实时流；切集/换线自动回实时流",
            "回看模板展开逻辑抽成 CatchupTemplate 一处共用：线路级回看、频道级回看、播放器时移走同一份占位符规则，不再各写一份",
        ]),
        Entry(version: "v2.42", title: "快进三改可调", lines: [
            "横滑快进范围可调：设置 → 播放 → 横滑快进（播放器内设置页也有同一区），一屏走全片 20% / 30% / 50% / 整片四档（默认 30%），封顶 300 / 600 / 900 秒（默认 600）；4 分钟内的短片一律整片映射，不受档位与封顶影响",
            "逐格反馈可调：格长倍率 细 / 标准 / 粗（格长按片长 2–10 秒再乘倍率），另有「拖动逐格震动」开关；关掉后拖动无震、松手确认震保留；底部进度条拖动同规格",
            "预览图可关：原生引擎浮卡出图与 mpv 关键帧跟手各一个开关，弱机可关跟手、只看时间；关掉后拖动只显示时间与偏移量",
            "设置即时生效：六项都读 UserDefaults 现值，播放中改完立即对当前播放会话生效，不用重开播放器",
        ]),
        Entry(version: "v2.41", title: "WebDAV 自动备份·加密", lines: [
            "自动备份到 WebDAV：备份页新增「自动备份到 WebDAV」开关＋频率（每天/每周）＋保留份数（默认 3 份，超量删最旧），目标用 App 内已配好的 WebDAV 服务器（多台时可挑一台）；未配服务器或未设口令时开关置灰并说明原因",
            "加密红线：自动备份先经 CryptoKit AES-GCM 加密再上传（口令派生密钥＋随机盐，盐随文件走、口令本身不进文件），口令只存本机钥匙串；没设口令自动备份打不开，绝不悄悄传明文备份",
            "手动备份同样可选加密：导出页新增「加密导出」开关（默认开，需先设备份口令），加密文件与明文文件同为 .json 信封；恢复加密备份时先弹口令页，口令不对直接报错、不覆盖本机数据；备份口令可更换、可清除（清除即关自动备份）",
            "上次自动备份可见：备份页显示上次自动备份时间与结果（成功文件名／失败中文原因），诊断日志同步记一条；App 在后台会被系统挂起，到时检查在打开备份页时做、另有「立即备份一次」按钮；自动备份的开关／频率／保留份数随备份的设置快照一起走，换机恢复后仍在",
        ]),
        Entry(version: "v2.40", title: "动态封面·缓存时长·自检排序", lines: [
            "动态封面只标注不播：带 albumMotionArtwork 的条目，栏目网格卡与相关推荐卡右上角挂「动态」角标，详情页 hero 右上角挂「动态封面」角标（媒体信息行仍注「动态封面：视频」）；视频封面本身不内联播放",
            "栏目缓存时长做成设置：模块页新增「栏目缓存」选项（10 分钟 / 30 分钟 / 2 小时 / 24 小时，默认 30 分钟）；模块声明了 cacheDuration 时仍以模块为准，否则按这里的时长缓存栏目第 1 页",
            "模块图标与封面走 PosterImage 统一 240px 档：栏目网格与相关推荐卡此前用默认 480px 解码，现与模块图标一致改 240px；详情 hero 仍走 900px",
            "自检结果页加「上次自检时间」：自检跑完面板首行现写「上次自检：MM-dd HH:mm · N 个模块」；每模块的逐栏结果按耗时从慢到快排，最慢的栏目排在最上面，存下来的逐栏明细同顺序",
        ]),
        Entry(version: "v2.39", title: "预告片·全局参数·超时点名", lines: [
            "预告片播放入口（Rex 官方规范差距清单点名未做项）：详情数据带 previewUrl / trailers 时，详情页出现「预告」按钮，点按直接走播放器播预告（多个预告先选一个）；不走模块解析，不带弹幕与字幕，条目自带的播放请求头会随预告一起发",
            "模块全局参数设置入口：模块页右上角新增「全局参数」（仅模块声明了 globalParams 时出现，如弹幕模块的 server），逐项改已保存值、枚举型给下拉选，保存后下次调用生效并重载当前栏目；留空恢复模块默认值",
            "模块调用超时提示细化：栏目、搜索、详情、自检四条可见链路的超时错误现带模块名与栏目名（「模块『X』· 栏目『Y』调用超时（60 秒）…」），此前只写函数名；弹幕/资源/字幕三条吞错误链路无可见报错，不改",
            "loadDetail 返回字段核查：按 guide 返回数据表逐项对过，FWDItem 已解码全部 4 类字段，唯一缺口是详情合并时漏了 cover（coverUrl），现已补上；其余字段（图片/信息/播放/剧集与关联/音乐）均已实现，无改动",
        ]),
        Entry(version: "v2.38", title: "快进减速·逐格反馈·预览图", lines: [
            "横滑快进减速（用户反馈）：全屏横滑此前滑满一屏就跨完整片长，一部剧一滑到底；现一屏最多走全片 30%、且封顶 10 分钟，4 分钟内的短视频保持整片映射不变",
            "逐格触感反馈（用户反馈）：拖动快进时目标时间每跨一格就轻震一下（格长按片长自动取 2–10 秒，长片不连震），松手落点再补一下确认震动；底部进度条拖动同规格，同样逐格震",
            "落点预览图（用户反馈）：拖动时顶部浮卡上方显示目标位置的画面（原生引擎出图 168×94），时间和偏移量在图下，一眼知道快进到哪一帧；mpv 引擎无法廉价抓任意帧，改为画面直接跟手——拖动时以关键帧跟随跳动，看到的就是落点画面，松手再精确落位",
            "本版叠加在 v2.37 收官版之上：第八次通宵 12 轮内容（模块对标 Rex 官方规范、性能深挖、UI 对标、功能大件、稳定扫荡、更新日志补齐）全含",
        ]),
        Entry(version: "v2.37", title: "收官·全量复查与更新日志", lines: [
            "更新日志补齐第八次通宵全部 12 轮（v2.26–v2.37）：模块对标 Rex 官方规范四轮、性能深挖两轮、UI 对标两轮、功能大件两轮、稳定扫荡一轮，当前版本置顶高亮",
            "全量复查：版本号三处一致（project.yml 2.37 / 237、buildLabel、更新日志首条）；更新日志 57 条严格降序、无重复；计划文件 12 轮进度记录齐全；本轮不再加新功能，只做收官修正",
            "本夜对齐 Rex 官方规范的差距清单已记入通宵计划文件末尾：元数据与参数、返回字段与详情/搜索、资源与字幕/弹幕、内容类型与多语言、模块搜索并入全局搜索五大块已对齐；平台限制做不了的如实列出——预告片入口未做、动态封面只标注不播、userId/configId 无应用级标识可注入、已保存全局参数尚无设置入口、栏目缓存默认 30 分钟（与 guide 默认 86400 有意偏差）",
            "最终包全项验包：Info.plist 版本与最低 iOS 18.0、buildLabel 新旧计数、主程序 LC_LOAD_DYLIB 的 13 个 @rpath framework 与 Payload/*.app/Frameworks/ 清单逐个对照（含 AMSMB2）",
        ]),
        Entry(version: "v2.36", title: "稳定扫荡与备份补全", lines: [
            "全仓强制解包复查：try!/as! 与显式 ! 仍为零（仅剩 WKWebView 协议签名的隐式解包与 required init 的 fatalError 桩）；DLNA 的 SSDP 端口此前是唯一一处真强制解包（NWEndpoint.Port(rawValue: 1900)!），现改 guard，拿不到端口直接返回空结果、不再赌它一定合法",
            "备份补上模块：此前备份只含线路、历史与设置，恢复后已导入的模块会静默丢失（模块存在 Application Support/widgets，不在配置库里）；现备份同时打包模块 index.json 与全部 .js 源码 + fwd.* 设置（各模块存储、自检结果、内容类型自选等），恢复时写回并清掉备份里没有的旧模块文件；恢复确认框的概要数字与实际恢复内容对齐（线路按实际写回数、模块只计 .js 文件）",
            "恢复改为真覆盖：此前恢复只往 configs 目录里写文件，备份里删掉的线路文件会残留在本机；现恢复前先清掉备份里没有的旧线路文件",
            "诊断页可见性：崩溃自愈、蜘蛛错误分类、起播三段耗时此前只在导出文本里能查到，App 内只能看到一条汇总与计数；现设置 → 关于的诊断卡下方直接列出最近 8 条折叠记录（分类、次数、时间），不用导出也能定位",
            "主线程阻塞复核通过：四处信号量等待均不在主线程（JS 专用串行队列、代理后台队列、SMB 代理线程、2 秒封顶的本地代理启动，SpiderBridge 与 SMB 的 ensureStarted 调用点已在 v2.24 改走后台）；海报缓存分级（160/120/48 MB）、mpv 分级缓存、JarProxy patient 重试三条路径代码级核查通过，无改动",
            "模块运行时回归通过：JS 异常分类（超时/网络/脚本/其他四类，中文）、单次调用 60 秒封顶（定时器异常探针提前失败）、子请求 20 秒封顶、存储按模块 id 隔离（sharedCache 按命名空间共享，符合规范），均逐项核对无改动",
        ]),
        Entry(version: "v2.35", title: "播出日历与追剧联动", lines: [
            "播出日历今日标记：周条上今天所在的周芯片下方挂强调色圆点，一眼能定位今天；选中态切换走 animQuick，不再瞬间跳变；日历条目点按进模块详情的链路复核通过（FWDDetailView 既有链路），详情加载失败时除重试外新增「跨线搜索」兜底——拿片名直接去全局搜索找其他线路的同名资源",
            "追剧联动：追剧的剧在 bangumi 每日放送有当日更新时，追剧页卡片挂绿色「今日更新」胶囊，汇总行同步计数；与站点备注变化的「有更新」是两个独立信号，两者同时成立时并列显示；无 bangumi 模块时静默不显示、不报错；标题比对只做归一化相等或包含（较短一方 ≥4 字才认包含），不做模糊猜测",
            "下载页与追剧页信息互通：追剧卡片的副行显示「已下载 N 集」（按 vodName 与下载页分组同一口径精确匹配，0 集不显示）；下载页多集分组整剧下完时组头挂绿色「已下完」角标",
            "下载完成提醒只在 App 内：整剧下完时在下载页组头与记录 tab 右上角红点提示，打开记录页即视为已读、红点消失；不发系统通知（守用户「不主动提醒」的口径）；入队新集或删光已下完集时下完标记失效；单集下载行此前已有「已下载 · 大小」状态行，本轮不另加角标",
            "直播回看入口：线路 lives 带 catchup 字段的频道（用户线路 571 条里 16 条带该字段，如最强国内直播系列，模板为 append + ${b/e} 起止时间）显示回看入口——频道行挂「可回看」角标，节目单里已播完的节目出现「回看」按钮，按节目起止时刻（UTC）展开模板拼出回看地址、走同一播放器播；正在播与未开播的节目没有回看；不带 catchup 的线路维持原样。M3U 文件内的 catchup-source 逐频道属性本轮未接（需运行时抓包验证，见计划记录）",
        ]),
        Entry(version: "v2.34", title: "模块搜索并入全局搜索", lines: [
            "全局搜索新增模块来源：已导入且带 searchFunction 的模块并行参与跨线搜索，结果按模块单独成组、排在站点海报网格上方同一滚动页内；卡片复用搜索页海报样式（橙色角标改挂模块名），点按走模块既有链路 FWDDetailView（loadDetail → loadResource），不新造页面",
            "模块结果组可折叠/展开：每组带模块名与结果数角标，默认只展开第一组、其余折叠；0 结果的模块收进组底「模块无结果」折叠行（与站点无结果区同一口径），超时/失败的模块不进该区、只计入底部汇总",
            "超时与熔断沿用搜索框架口径：模块阶段在 CMS/py/JS/Jar 之后串行跑，每模块硬 15 秒上限、连续 3 个超时或失败跳过剩余模块；单模块报错只记该模块一次 miss，不污染整页；模块数计入 (已搜/总数) 进度与「搜完 N 个来源」汇总，命中数含模块结果",
            "关键词转义复核：关键词以 Swift 字符串进参数表、由 FWDRuntime.call 经 JSON 序列化后再拼进 JS 调用，引号/反斜杠/换行等符号出不了字符串字面量；官方 harness 实测：带引号、反斜杠、空格与单引号的关键词原样到达模块、issues 为 []；tmdb.js 官方示例同法复测通过",
            "点播链路端到端复核：自写 R9 测试模块（search + loadDetail + loadResource）跑官方 run-module.mjs 离线全通、issues 全为 []——搜索出条目、详情带集数与相关推荐、取流回两条线路（system/app 各一）；validate.mjs 校验该模块 0 问题",
            "模块搜索调用与模块页自身搜索同一套参数组合（fwdCombineParams：keyword/query/searchKeyword 三别名、第 1 页、已保存全局参数），模块在哪个搜索框被搜到、行为一致；无搜索入口的模块不参与；只有模块、没有站点配置时搜索页也可正常工作",
        ]),
        Entry(version: "v2.33", title: "播放器与动效收尾", lines: [
            "动画时长全仓统一：此前 0.18 / 0.2 / 0.22 / 0.25 / 0.3 / 0.35 六档字面量散在 16 个文件，同一手势各页手感不一；现收进 Theme 四个常量（animQuick 0.2 展开/切换、animStandard 0.25 内容切换与加载交叉淡入淡出、animFade 0.35 图片淡入、animChrome 0.25 播放器 chrome/HUD/toast），数值与旧版一致、只换名；唯一例外是发现页 hero 自动轮播的 0.45 秒慢切（定时轮播，不参与手势统一）",
            "播放器 chrome 复核：横屏控制层与选集态逐项核对——竖屏紧凑度量（图标 32pt、间距收窄）与横屏宽松度量此前 v1.57 已分档，本轮复核无溢出；chrome/HUD/toast 此前用无参 withAnimation（系统默认曲线），现统一走 animChrome；选集面板的分段 chips 与正倒序切换此前瞬间跳变，现加 animQuick 过渡；详情页选集分段与正倒序同步加动画",
            "骨架屏闪烁点清零：v2.24「19 处统一加淡出」核查发现只在发现页与 jar 页真正落地，其余骨架分支（Emby、CMS/py/JS 浏览页、搜索页、播出日历）出现与消失都是硬切；现过渡直接长在三个骨架组件本体上（SkeletonPosterGrid / SkeletonRowList / SkeletonHero），各父页已有的 loading 动画驱动交叉淡入淡出；骨架 hero 的浅色占位条此前手写白 0.25/0.18（浅色底上几乎看不见），改走主题文字透明度",
            "触感矩阵复核：播放器此前整条底栏与顶栏按钮都没有触感（播放/切集/换引擎/倍速/画质/选集/截图/PiP/设置），现按五类补齐（播放/投屏等主操作 medium、切集/选集/倍速 selection、普通点按 tap）；设置页的倍速行、线路行、快进快退与画质选项同步补上；缓存页三处清理（点按 tap、清完 success）、DLNA 设备行、SMB 视频行、备份生成/恢复此前零触感一并补上；复核无双震：历史页分支内 tap/medium 只走其一、模块 chips 与直播分组各只震一次；语音搜索是纯识别类、无界面按钮，不补",
            "空态与错误态文案统一：同一情况同一句——加载失败六处（模块页、Emby 媒体库/剧集页、直播页、播出日历）此前各写各的（「模块没拉到数据」「媒体库没拉到」「直播列表打不开」「今天的放送没拉到」），现统一为「没拉到数据」，原因进正文、重试统一「重新加载」；无结果三处统一为「没有搜到结果」（Emby 搜索的关键词保留在正文里）；JS/py/Jar 三类浏览页的错误前缀此前是「加载失败\\n\\n原因」双行，现统一为「XX 加载失败：原因」单行；Emby「没连上」是服务器不可达、与列表拉取失败不是同一情况，文案保留",
            "玻璃对比度复核：播放器顶栏线路名（白 0.7）与状态条分辨率（白 0.75）在亮画面上偏淡，各提亮一档到 0.85；其余小字抽查通过——Theme.textDim 0.55 在深色环境光底上对比约 6:1、浅色底上约 7:1，均在可读线之上，未动全局值",
        ]),
        Entry(version: "v2.32", title: "Rex 细节核查", lines: [
            "发现页 hero 补播放入口：Rex hero 有白色播放胶囊，旧版只有点按进详情、长按菜单才有跨线搜索；现简介下方直接放白色「播放」胶囊，点即跨线搜索该片",
            "详情页播放资源卡规格行合并：集数与画质/格式原来是两行小字，现合成一行「共 12 集 · HLS · 1080P」；卡面改走共享 glassPanel，选中态描边改用新常量 Theme.glassStrokeStrong，不再手写 0.45/0.12 两档白边",
            "玻璃规格全仓收编：Theme 新增 smallRadius（10）、glassStrokeStrong（选中描边）两个常量；全仓手写圆角 10/12/14/16/20 共 30 余处全部改成 Theme.cardRadius/innerCardRadius/posterRadius/smallRadius（数值不变，只换名）；手写白底 0.05/0.07/0.08、Divider 白 0.12、播放器 chrome 描边白 0.15 全部改走 Theme.cardTint/Theme.glass/Theme.glassStroke；详情页删掉与 Theme 共用的 starBar 私有实现，改调共享 StarBarView",
            "资源库源卡复核：LightGlassCard 的手写 20pt 圆角与 0.05 白底改走 Theme.cardRadius/Theme.cardTint；选中描边圆角同步常量化；状态点（绿点=当前线路）与新鲜度、站点计数三处逐项核对无改动，规格已达标",
            "设置四宫格复核：图标与文案（播放/音画/操控/字幕）与子页对应关系逐项核对无误；标题色由 text 85% 提为全色，与图标同级；关于页两处手写 Divider 白 0.12 改走 Theme.glassStroke",
            "模块页对标：自检面板与模块卡的自检行此前全是灰字、通过失败一眼看不出；现按状态着色（✓ 绿 / ✗ 红 / △ 黄，未自检仍灰）；模块卡与官方目录卡的 12pt 手写圆角改走 Theme.posterRadius",
            "我的页对标复核：热力格空格与图例此前手写白 0.07（浅色模式下几乎看不见），改走 Theme.glass；周历非当日文字此前手写白字（浅色模式白底上看不见），改走主题文字；分割线改走 Theme.glassStroke；热力格、周历、连续天数与近 7 天柱状图的排版密度逐项核对，与 Rex 个人页口径一致无改动",
            "直播页观感统一：频道行此前是扁平 Theme.glass 底 + 手写 14pt 圆角，现改走共享 glassPanel（无阴影，密集行不掉帧）；搜索框圆角改走 Theme.posterRadius；分组折叠圆钮改走 glassCircle；台标（PosterImage 240px 限流缓存）、当前节目进度条（主题色填充）与分组头三处逐项核对，与全 App 玻璃规格一致",
        ]),
        Entry(version: "v2.31", title: "播放与网络深挖", lines: [
            "起播三段打点落地：解析（spider playerContent / 解析接口整段）、首帧（打开播放器到首次进入播放状态）、HLS 代理（播放列表与分片上游取回）三段耗时分别计数进诊断聚合（慢阈值：解析 >3 秒、首帧 >5 秒、HLS >2 秒），设置 → 关于新增一行起播打点汇总（各段平均耗时、缓存命中数、最慢一段一目了然），诊断导出文本顶部同步带上这行汇总；最慢一段针对性优化见下两条",
            "HLS 去广告代理加缓存与预取：播放列表内存缓存（直播 2 秒、点播 300 秒，引擎高频轮询不再每次重拉上游）；分片整段内存缓存（上限 32 段 / 48 MB、最旧先淘汰、300 秒 TTL，Range 请求命中整段缓存后由代理再切片）；点播播放列表改写完即后台预取前 3 个分片（预取失败不阻塞播放列表返回）；分片与播放列表请求各走独立后台线程，直播播放列表刷新不再阻塞分片取回（逐项复核：分片请求不在串行队列上）",
            "自动换线打点：换线触发记一次尝试（原因分类：加载超时 / 网络 / 解码 / 引擎报错，看门狗的「加载超时」单独成桶不再被误读成解码错），新线路解析出播放地址记一次成功；诊断汇总显示尝试次数、成功次数与各原因计数，换线成功率可查；误判口径：无解析器的裸地址线路换线即记成功（换线本身就是成功），有解析器时以解析出地址为准",
            "弱网自适应复核与实修：原生与 mpv 的 HLS 码率档位此前并不对齐——原生在建 item 时就读保存的画质上限，mpv 只在播放器内切换画质时才生效，设置里存好的 720p 上限在 mpv 首载时被忽略；现 mpv 启动配置里同样读保存的上限（两引擎同档：1080=8Mbps、720=4.5Mbps、480=1.8Mbps，auto 时两边都自由适配）；原生 startsOnFirstEligibleVariant（低码率先出首帧）与 mpv 自适应选档、原生 automaticallyWaitsToMinimizeStalling 与 mpv cache-pause 逐项核对一致，无需再改",
            "JarProxy 冷启动衔接补齐：跨线搜索此前从不预热（浏览与详情页进页都预热），首个 jar 搜索调用直接撞上冷代理的两轮预算；现搜索开始即预热当前线路（TTL 门控，不重复发）；jar 详情页的播放解析（playerContent）改走 patient 模式（300 秒重试预算，与浏览类调用同口径），冷代理唤醒期间不再两次尝试就判死",
        ]),
        Entry(version: "v2.30", title: "启动内存与缓存治理", lines: [
            "模块栏目缓存改文件化：原来 30 条 × 30 行整坨写进 UserDefaults（每次栏目访问整 blob 重编码重写、启动时整份 plist 跟着加载），现在每条一个小文件存 Caches/fwd-columns/，本时段命中只读内存、写盘走后台单文件；上限 30 条 / 5 MB、最旧先淘汰、超 24 小时自动清理；旧 blob 首次访问时一次性迁移后删除",
            "TMDB 搜索缓存加 200 条上限：此前无上限整表重写，满 200 时清掉最早 50 条，blob 不再无限长大",
            "资源库首帧：单文件线路的直开路由原来在卡片 body 里逐卡解析配置（每求值一次解析一次），现在每次刷新时预计算一次、body 只查表",
            "缓存管理页新增「模块与发现缓存」区：海报磁盘 / 模块栏目 / 发现页三项分开显示占用与上限，可一键清理；内存海报缓存上限按本机内存档位实测显示（6 GiB 以上 160 MB、4 GiB 以上 120 MB、以下 48 MB）",
            "启动链路二轮盘点：配置解析、历史解码、发现缓存读取、设置/记录页磁盘统计此前几轮已全部移出主线程或加 isActive 门，本轮逐项复核无新增主线程同步工作；双引擎内存回收复核通过（mpv 切走/退出即销毁句柄与渲染上下文、原生引擎 teardown 摘掉时间观察者）；模块 JSContext 复核通过（原生回调均不强引上下文、异常处理弱引 self，用完即释）",
        ]),
        Entry(version: "v2.29", title: "模块内容类型与多语言对齐", lines: [
            "内容类型按 Rex 官方规范（guide 0.0.7 内容类型章）落地：模块声明的 contentType（video/music/audiobook/shortDrama）在模块卡上显示角标；未声明时由用户长按卡片自选（声明有效时声明优先，自选不生效）；albumMotionArtwork 解码进详情媒体信息行",
            "多语言按 guide i18n 章落地：模块标题、栏目名、参数名、选项与占位提示按完整语言代码 → 文字体系（zh-TW → zh-Hant）→ 基础语言 → 原文的顺序取词典译文；返回数据本身不翻译；运行时补 Widget.i18n(\"文案\")（真实 JS 已用 Node 抽测：zh-TW 取 zh-Hant、en 取 en、缺词回原文）",
            "音乐模块按 guide 音乐章落地：官方 music-demo.js 全入口 harness 实测通过（专辑 tracks/兼容双格式、歌单、流派、电台、歌手资料与搜索）；详情页专辑/歌单的曲目区改称「曲目」，曲行显示歌手与时长（秒数转 m:ss）；流派/电台/歌手卡片点按钻进模块自身的 genreId/radioId/peopleId 入口，不再错进跨线搜索；albumList 详情区改称「专辑」",
            "连播偏好落地：模块声明 continuousPlay 或内容类型为音乐/听书时，本次播放会话强制自动连播（播放器新增单会话覆盖，不动用户全局「自动播放下一集」开关；声明 false 是 guide 默认值，不会关掉用户设置）",
            "官方示例进模块目录：music-demo / tmdb.js / danmu.js 三个示例一键导入，自检覆盖全部已导入模块（含示例）；订阅（.fwd）批量导入改为逐链路结果：重复 id 覆盖同名旧版、失败链接不拖垮其余、导入结果逐条列出（导入个数/覆盖个数/失败原因）",
            "全量回归：validate.mjs 对 tmdb.js、danmu.js、music-demo.js、bangumi.js 均为 0 问题；rex-tmdb.js 官方静态校验仍跑不起来（元数据非字面量，R1 已记，以 App 侧校验为准）；harness 离线跑通 tmdb.js 三入口与 danmu.js 三段链；bangumi 官方 live 脚本在本机沙箱被代理 DNS 拦截，未复跑（v2.06 自建 harness 曾 5/5 通过）；rex-tmdb live 需用户 TMDB 密钥，本轮未复跑",
        ]),
        Entry(version: "v2.28", title: "模块资源字幕与弹幕对齐", lines: [
            "资源与字幕按 Rex 官方规范（guide 0.0.7 资源与字幕章）逐项对齐：loadResource 只认 id/functionName/type 三元组全对的入口（裸 type: stream 换名入口不再被调用）；返回的播放线路数组全解析（name/url/description/playerType/customHeaders），多线路时详情页弹出线路选择器；playerType 落实到播放器（system 走原生引擎、app 走 mpv，手动切引擎与失败换引擎仍优先）；取流参数按 guide 上下文表全改字符串、缺字段不传、title 只给字幕与弹幕入口",
            "字幕接通播放器：条目 externalSubtitles 与 loadSubtitle 入口（三元组识别）合并去重进播放器，isDefault 轨道自动加载（否则首条），字幕菜单新增「模块自带字幕」分组置于在线搜索之上（优先级：模块自带 > OpenSubtitles），点任意轨道即下载（带 customHeaders）解析显示；loadSubtitle 返回 {subtitles:[…]} 包裹也认",
            "弹幕按 guide 弹幕章重写三段链：searchDanmu → getDetail（按集号匹配 episodeId，缺集号字段时取首集）→ getComments（commentId 终于传分集 id，不再错传番剧 id）；另支持 getCommentsWithSegmentTime 分段探针与旧版 getCommentsById/getDanmuWithSegmentTime 兜底；{danmuku:[[时间,位置,颜色,\"\",文本]]} 形状此前在字幕解析字典分支被丢掉，已补上",
            "弹幕设置复核：偏移秒数新增（-5~+5 秒滑杆，正在播放的弹幕立即生效），屏蔽词（DanmakuStore.load 过滤）与显示区域（DanmakuView 车道数）核查确认对模块弹幕同样生效；官方 harness 实测 danmu.js 三段链全通、资源/字幕测试模块 0 issues，validate.mjs 对 danmu.js 与测试模块均为 0 问题",
        ]),
        Entry(version: "v2.27", title: "模块·返回字段与详情搜索对齐", lines: [
            "返回字段按 Rex 官方规范（guide 0.0.7 返回数据章）逐项补齐解码：subtitle（卡片副标题）、backdropPaths（剧照组）、detailPoster、coverRatio、duration（秒数）、genreItems、language、season、previewUrl、trailers、playerType、customHeaders/headers、外挂字幕 externalSubtitles、音乐 tracks；peoples 补 id 与 avatar，演职员行有头像时显示头像、无头像时仍显示首字圆圈",
            "详情按 guide 详情章复核：loadDetail 只收裸 link 字符串（已是现状，harness 实测 argument 为纯字符串）；TMDB 条目带 link 时详情结果合并进列表条目、不再整项替换（旧逻辑会丢掉海报与评分）；loadDetail 返回空数组 [] 视为“无补充详情”不再弹错，只返回 null 才报错；详情页集数优先用 tracks、回退 episodeItems/childItems",
            "搜索按 guide 搜索章复核：keyword/page 经同一组合规则传入（harness 实测 argument {keyword, page: \"1\", language}）；修掉搜索后“加载更多”错跑栏目翻页的 bug——搜索翻页走自己的 searchPage，失败回滚页码；搜索无 page 参数声明时不显示加载更多",
            "详情页加料：集数卡加副行（集副标题或时长）、相关推荐卡无年份评分时用卡片副标题兜底不留空、详情标题下显示副标题、媒体信息加语言行；列表卡显示卡片副标题；直出 videoUrl 与 loadResource/loadDetail 取流时带上条目自带的 customHeaders",
            "官方 harness（离线 fixtures）实测 tmdb.js 三入口全通：loadPopular / loadDetail / search 均 0 issues，validate.mjs 校验 0 问题；loadDetail 返回的 backdropPaths、genreItems、relatedItems 三个字段是本轮之前未解码的，已补齐",
        ]),
        Entry(version: "v2.26", title: "模块·元数据与参数规则对齐", lines: [
            "模块元数据与参数按 Rex 官方规范（guide 0.0.7）逐条对齐：belongTo 分组（隐藏参数不显示、不补默认值，显式保存值仍传入）、enumeration/input/count/page/offset/folder/constant 各类默认值、globalParams 注入顺序、language/timezone 仅声明时注入、page 按 startPage 换算、全部参数值改传字符串",
            "参数组合收进统一函数 fwdCombineParams，栏目、自检、搜索三处同规则；栏目参数 UI 按 belongTo 隐藏；搜索入口同样走组合规则，不再只拼 keyword/page",
            "元数据解析补齐 requiredVersion/contentType/detailCacheDuration/continuousPlay/i18n，入口补 subtitle/iconurl 与每入口 cacheDuration（栏目缓存 TTL 改按入口声明值，旧顶层误读移除；应用默认仍 30 分钟，与 guide 默认 86400 的偏差已记录）",
            "导入模块时即跑元数据校验（App 侧，官方 validate.mjs 因 rex-tmdb 元数据非字面量解析不了）：错误级阻断导入并给中文三段式清单（哪个字段、什么问题、怎么改），警告级留在模块卡上提示；bangumi 官方校验 0 问题通过",
        ]),
        Entry(version: "v2.25", title: "收官·全量复查与更新日志", lines: [
            "更新日志补齐第七次通宵全部 11 轮（v2.15–v2.25）：性能三轮、模块对标 Rex 两轮、UI 对标 Rex 两轮、功能补强两轮、稳定扫荡一轮，当前版本置顶高亮",
            "全量复查：版本号三处一致（project.yml 2.25 / 225、buildLabel、更新日志首条），11 轮进度记录齐全；本轮不再加新功能，只做收官修正",
            "最终包全项验包：Info.plist 版本与最低 iOS 18.0、buildLabel 新旧计数、主程序 LC_LOAD_DYLIB 的 13 个 @rpath framework 与 Payload/*.app/Frameworks/ 清单逐个对照（含 AMSMB2）",
        ]),
        Entry(version: "v2.24", title: "稳定扫荡三轮", lines: [
            "全仓强制解包复查：try!/as!/显式 ! 仍为零（仅剩 required init?(coder:) 里那个约定俗成的 fatalError 桩）；SMB.swift 与 AMSMB2 调用点专项检查——AMSMB2 单次操作默认 60 秒超时，现建连接时改 30 秒，死 NAS 不再等满一分钟才报错；超时/拒连/找不到主机/账号无权/共享不存在五类失败改报中文原因，不再是英文 POSIX 原文",
            "主线程阻塞审计：四处信号量等待逐个核过——JS 串行队列（guage.jsruntime）与 HLS 代理后台队列、SMB 60 秒分块读（代理全局后台队列）均不在主线程；揪出一处真问题：本机代理首次启动的 2 秒封顶等待被两个调用点直接同步等在主线程上（py 蜘蛛首次加载的 ensureProxyBase、SMB 播放准备的 prepare），现改为后台启动、就绪后再绑定/再取地址，首屏与点按不再有最长 2 秒的卡顿窗口；JS 同步取数的等待此前无上限（会话中途被拆会永久卡住 JS 串行队列），现按请求超时 +5 秒封顶、超时报中文「请求超时」而不是空的假 200",
            "低内存与弱网三条路径回归：海报缓存内存分级（6GB 以上 160MB、4GB 以上 120MB、其余 48MB）与内存警告只清内存层、磁盘 150MB 最旧优先淘汰均复核无误；mpv 缓存按内存分级（≥4GB 用 256MiB、以下 128MiB）与 120 秒缓存、cache-pause 均复核无误；JarProxy 冷启动 patient 模式（浏览类调用 300 秒重试预算、其余两次尝试）复核无误",
        ]),
        Entry(version: "v2.23", title: "直播与下载补强", lines: [
            "直播 EPG 进度条刷新对齐到整分钟：节目起止都在整分钟上，此前 TimelineView 从进页那一刻起每 60 秒一拍，「正在播」在节目交接后最多晚一分钟才翻页、进度条也跟着跳变；现节拍从下一个整分钟起拍，交接时刻正好重绘",
            "直播分组折叠与当前分组按源分别持久化：此前全源共用一个折叠开关，在 A 源折叠会把 B 源也折叠起来、选中分组每次进页都回到第一组；现每个直播源各存各的折叠状态与选中分组（源名 + 源地址区分同名源），重进回到上次停的分组",
            "下载断点续传补上 HLS 重连：重启 App 时只重连了文件下载会话，HLS 下载即使还在后台会话里跑也被误判「失败」，跑完后完成事件还因任务表是空的被丢掉、.movpkg 孤儿留在磁盘；现重启时两个会话都查、HLS 任务重新挂回并恢复进度轮询，无任务的才按有无断点 blob 标暂停或失败",
            "追剧更新检查节流收到一处：追剧页与记录页收藏分段各管各的、每次进页都全量重拉一遍 CMS 详情，来回切换等于反复打全套请求；现 6 小时节流统一放在 HistoryStore 里，两处自动检查共用一把锁，手动点「检测更新」仍立即跑（两页的手动按钮都已改 force）",
            "已核查无需改动：全集下载 3 并发分块解析 + 单集失败重试一次（DetailView.downloadWholeLine 逐段核对）；批量重试/删除（v2.10）与单条点按重试、断点续传文案；文件下载断点 blob 存取与重启后标暂停的路径；热力格点按当天时长、继续观看重看即置顶（v2.22 已做）",
        ]),
        Entry(version: "v2.22", title: "搜索与历史补强", lines: [
            "跨线搜索慢站不再拖整页：未知类型站点的嗅探由串行改 6 路并行（每站仍 6 秒超时），一个死站此前要卡 6 秒才放行 py/JS 搜索、多个死站能拖近一分钟，现并行嗅探、逐站回进度；Jar 串行池补上与 py/JS 同款熔断——连续 3 个超时或失败即跳过剩余 Jar 站，JarProxy 卡住时不再逐站烧满 25 秒",
            "搜索进度提示细化到站数与阶段：每站回答后进度行都带阶段名与「已搜 d/t 站」，CMS 长阶段此前只有「已找到 N 部 · 已搜 d/t 站」、看不出在搜哪类站，现四阶段（CMS / 识别站点 / py / JS / Jar）全程带名",
            "搜索历史三件套补齐最后一件：上限 10 条、单条删除早已有，点「清空」此前一点即删、无确认，现弹确认框再清",
            "历史页继续观看排序：重看一部旧剧现在立即浮到顶部——此前 record() 只原地合并、要等播放心跳 5 秒后才浮顶，刚重看完打开记录页会发现它还埋在下面；进度条仍按 position/duration 显示",
            "已核查无需改动：搜索结果逐站到达即上屏（CMS 12 并发、每站 12 秒超时）、无结果折叠区随回答实时长大、py/JS 3 连 miss 熔断、热搜与历史 chips、热力格点按出当天时长（有看显示「M月d日 · 观看 X 分钟/小时」，没看显示「没看」）",
        ]),
        Entry(version: "v2.21", title: "动效与手感", lines: [
            "页面转场：发现页 TMDB 详情 sheet 的内容 0.3 秒淡入（sheet 本身仍走系统滑入，不硬造共享元素过渡）；发现页 hero 轮播 0.45 秒缓动、点按海报已有轻触感均复核无误；资源库三处 NavigationLink（Python 分组卡、点播源卡、直播源卡）与追剧页行跳转此前点按无触感，现补轻触感",
            "触感统一：点按用轻触感、选择类（分类 chips、筛选值、季选择、模块 chips、Emby 类型筛选）用 selection 刻度、播放类（播放/续播/Emby 集数播放）用 medium、完成用 success、失败用 error；补上此前全仓漏掉的：底栏与 iPad 侧栏的搜索悬浮钮、线路卡点按、分类/筛选 chips、搜索热搜与历史 chips（含单条删除 ×）、追剧页提醒开关与检测更新、热力格点按、播放器剩余时间切换、Emby 搜索/清空/排序/播放、TMDB 测试连接（成功 success、失败 error）、播放失败阶梯走到头（换线也无路可走时）补 error 震动",
            "滥用收敛：播放器视频区点按显隐 chrome 不加震动——这是全 App 点得最频繁的手势，每次都震是噪音；其余 HistoryView 的 14 处轻触感逐条核对，均在真实点按/选择动作上，无空转调用",
            "底栏与胶囊复核：切换 0.22 秒 easeInOut、紧凑模式（只图标）、搜索悬浮钮开关均已实现且无改动；胶囊选中态在切换动画内同步变色",
            "骨架屏不闪烁：全 App 19 处骨架统一加淡出——SkeletonHero / SkeletonPosterGrid / SkeletonRowList / ColdStartSpinner 出现与消失均为 0.25 秒 easeOut 交叉淡入淡出；覆盖发现页、CMS/py/JS/jar 四个浏览页（含详情加载骨架）、搜索页、模块页、直播页、Emby 首页/搜索/媒体库/剧集页/播放取流页、播出日历、WebDAV、DLNA、SMB 两页",
        ]),
        Entry(version: "v2.20", title: "Rex 细节核查三轮", lines: [
            "玻璃规格收进同一套 Theme 值：新增 cardRadius 20 / innerCardRadius 16 / posterRadius 12 与 cardTint 淡白覆膜，GlassCard、GlassPanel、posterFrame 与媒体信息卡全部走这套常量；详情页「播放资源」线路卡由 14 改 16、补淡白覆膜，媒体信息卡同样补覆膜——之前两处是扁平 Theme.glass + 细描边，放在资源库的 LightGlassCard 旁边像灰色实块",
            "发现页 hero 指示点改当前页拉长胶囊（18×7），其余仍为 7pt 圆点；一排等大圆点扫一眼看不出停在哪页",
            "设置子页的分组标题由 Theme.textDim 改 Theme.section，与设置主页面分组标题同色；之前子页标题无故暗一档",
            "设置页「更新日志」行的版本号由写死的 v1.86 改成从 buildLabel 自动取，之前落后了 34 个版本；更新日志页本身的「当前版本」置顶高亮仍按 entries 首条判定，补 v2.20 条目后自动跟上",
            "评分红线复查：发现页与详情页的评分只走 TMDB vote_average、0 分隐藏，Emby 评分标「Emby 评分」；模块详情页把无依据的「TMDB 评分」改回中性「评分」——模块的 rating 字段是模块自带数字，只有 rex-tmdb 那路恰好是 TMDB vote_average，不能给所有模块都盖 TMDB 的章",
            "已核查无需改动：播放器 chrome 按 Rex 参考播放器有意平铺白字、无玻璃（注释已写明，黑底胶囊只用于视频上的 toast/亮度音量 HUD）；资源库双列源卡与线路卡已是 LightGlassCard 全套玻璃配方；环境光浓度发现/资源库 0.45、详情页 0.65 是按页有意的分档；详情页播放钮两行、动作胶囊三键、播放资源双列卡、选集轨 176×99 均符合 Rex 规格",
        ]),
        Entry(version: "v2.19", title: "模块兼容加固三轮", lines: [
            "Widget.http 四路径逐一桩测补齐：重定向跟随回报最终 URL、redirect: 0 时回 3xx 与 Location（响应头同时给原大小写与小写两份，两种读法都命中）；Set-Cookie 解析进 cookies[] 字段、跨请求自动带回（共享 cookie jar），多条 Set-Cookie 不再被逗号拼坏；GBK 页面没传 encoding 时按响应 charset 自动解码、传了则按指定编码；表单 POST 的 data 字典与预编码字符串两种形态都发得出、值里的 & = + ? 不再拆字段",
            "自写测试模块 + 本地服务器端到端跑通 loadDetail 与 loadResource：列表 2 条、搜索 1 条、详情带 videoUrl 与 2 集、取流 POST 回流地址与 Referer，全 20 项桩测通过（含重定向/Set-Cookie/GBK/表单）",
            "模块页体验收口：搜索失败后「重新加载」重跑同一关键词的搜索（原来是重载栏目、失败原样回来）；详情页 loadDetail 失败不再静默——页面内显中文原因横幅、可点重试",
            "已核查无需改动：栏目加载骨架、空结果空态、加载更多失败回滚页码与报错横幅（v2.06 已有，规格与 App 其余页面一致）",
        ]),
        Entry(version: "v2.18", title: "Rex 官方模块全量自测三轮", lines: [
            "Node 沙盒全量复测两官方模块 17 个栏目：bangumi 5/5 通过（每日播出 23 条、近期注目 22 条、排行榜 47 条、年度新番 41 条、分类 47 条）；rex-tmdb 走 Widget.http 的 5 栏全过（地区剧集/综艺各 40 条、热门/最新电影各 20 条，片单 0 条是 TMDB 官网对服务器抓取回 Cloudflare 挑战页的老问题）",
            "rex-tmdb 其余 7 个 tmdb.get 栏目无密钥时仍报中文「未配置 TMDB 密钥（设置 → TMDB）」、0–1ms 快速失败，没有英文 TypeError；用无效密钥桩测有密钥路径：直连与 JarProxy 转发两路都返回 TMDB 401「Invalid API key」，错误对象被原样抛出、不再是 TypeError；转发线路实测可达（401 证明代理已通 TMDB）",
            "模块自检升级为逐栏自检：原来只测每模块首栏、其余栏目死掉也看不见，现全部栏目逐个实跑、逐栏计时（毫秒/秒），结果行带「✓/△/✗ 栏目名：N 条 · 用时」，模块卡片留「X/Y 栏 · 共 N 条 · 总用时」；逐栏明细随自检结果持久化，重启后仍在",
            "官方模块源与 11 月 21 日版逐字节一致（md5 相同），本次无模块自身改动；harness 逐栏耗时已记入 result.json",
        ]),
        Entry(version: "v2.17", title: "播放器起播与切集二轮", lines: [
            "mpv 起播探测按容器分流：HLS（.m3u8）播放列表是纯文本、TS 分片几 KB 即可探明，探测收紧到 512KB / 1 秒，首帧更快；MP4 等容器保持 2MB / 2 秒，探测过浅漏流反而要重试",
            "下集预解析失败不再整集作废：进度到阈值 +15%（短剧 65%、长剧 85%）时重试一次，重试也失败才放弃，切集不再等同步解析；失败记一条诊断日志，命中率可查",
            "HLS 去广告代理超时分开算：播放列表 8 秒、分片 15 秒（原来统一 20 秒），死链分片快速 502、引擎重试接手，不再拖满整段播放；分片多连接仍由代理后台队列并发拉取",
            "已核查无需改动：短集 50% / 长剧 70% 预解析阈值、原生引擎 10 秒起播后回长到 60 秒前向缓冲、mpv 内存分级缓存上限与 60 秒预读（均为 v2.05 已实现，数值复核无误）",
        ]),
        Entry(version: "v2.16", title: "滚动与图片二轮", lines: [
            "海报按显示尺寸分级解码：详情大图、TMDB 详情横幅与模块详情背景升到 900px；演职员头像、模块图标、直播台标与 46pt 小缩略图降到 240px；其余网格保持 480px，环境光仍为 240px",
            "海报内存缓存按设备物理内存分级：6GB 以上 160MB、4GB 以上 120MB、其余 48MB；内存警告仍整清内存层、磁盘层不受影响",
            "长列表预取改方向感知：发现页行出现时预取滚动方向上的下一行、hero 轮播预取下一页大图，离开页面或新批次到达时取消未开始的预取；资源库 Emby 预取同样走可取消批次",
        ]),
        Entry(version: "v2.15", title: "冷启动与首屏二轮", lines: [
            "启动路径再审计：设置页的缓存容量统计与记录页的存储用量统计不再冷启动时跑，点开对应 tab 才算；App 启动时的崩溃自愈目录清理改后台线程",
            "发现页缓存策略复核：过期缓存照样先出屏（不再先看骨架）、缓存读写离主线程；六个 TMDB 栏目到一个上屏一个，不再等最慢的那个；hero 标题图改并发拉取",
            "历史记录与每日观看台账合并成单个 history-store.json：冷启动一次读盘一次解码，旧两文件首次启动自动迁移；播放心跳写盘节流到 30 秒一次",
            "已核查无需改动：配置后台加载、JarProxy 预热后台化、订阅配置后台刷新、发现页 12 小时分级加载与海报预取节流（均为 v2.03 已实现）",
        ]),
        Entry(version: "v2.14", title: "SMB/NAS 播放", lines: [
            "新增 SMB/NAS 支持：设置 → 媒体服务器里添加 SMB 服务器（主机/用户名/密码，只存本机），资源库「本地与网络」出现入口",
            "进服务器先列共享文件夹，逐层浏览目录，视频文件带大小显示，点按直接播放",
            "播放走本机代理转发（AMSMB2 开源库，LGPL 合规动态链接）：按 HTTP Range 分块取流，支持拖动进度；mkv 等格式仍自动走 mpv 引擎",
            "SMB 服务器配置纳入备份与恢复范围",
        ]),
        Entry(version: "v2.13", title: "稳定扫荡与更新日志", lines: [
            "全仓复查：强制解包与 try!/as! 仍为零（仅剩 WKWebView 协议签名的隐式解包）；三处信号量等待均不在主线程（JS 专用串行队列、代理后台队列、2 秒封顶的本地代理启动）",
            "WebDAV 文件夹浏览与 Emby 单片解析页的整页裸转圈换成与页面结构一致的骨架屏；其余加载态已在前面各轮统一",
            "更新日志补齐 v2.03–v2.13 全部版本条目，当前版本置顶高亮",
        ]),
        Entry(version: "v2.12", title: "底栏设置与详情页对齐", lines: [
            "外观与交互新增底栏设置：紧凑底栏（仅图标）、搜索按钮显隐；记录/资源库开关不变，搜索关掉后仍可从发现页「跨线搜索」进入",
            "Emby 剧集详情页对齐点播详情页规格：评分五星条、展开式「媒体信息」卡（服务器/类型/年份/评分/分级/季数/片长）、「演职员」横滑行",
            "模块详情页同样对齐：评分五星条、「媒体信息」卡（来源模块/类型/年份/评分/时长）、「演职员」改带标题的横滑行（原为一行纯文本）",
            "加载态最后一轮统一：CMS/py/JS 浏览页、详情加载页、直播页、DLNA 搜索页、搜索页的裸转圈全部换成与页面结构一致的骨架屏；加载更多与状态行转圈不变",
        ]),
        Entry(version: "v2.11", title: "备份列表与历史批量清理", lines: [
            "备份页新增「本机备份」列表：每次生成备份自动在本机留一份，每条带备份时间与大小，可分享、恢复、删除；只存本机，不走云同步",
            "恢复前先确认：点恢复会先显示这份备份的内容（备份时间、线路条数、设置项数、有无观看历史），确认后才覆盖本机数据；从文件导入同样先确认",
            "历史页新增批量管理：多选后批量删除；「清已看完」一键清理看到 95% 以上的记录，已收藏的剧不受影响",
            "追剧页有更新的剧海报右上角挂红点；排序复核：有更新的置顶，其余按最近观看排序；进详情页后红点清除",
        ]),
        Entry(version: "v2.10", title: "弹幕外观与批量管理", lines: [
            "弹幕外观独立成页：字号、透明度、滚动速度、显示区域、描边，改动立即生效（正在播放的弹幕也会跟着变），附实时预览",
            "直播页新增频道搜索：输入名字跨全部分组找频道；分组 chips 可折叠收起",
            "下载页新增批量管理：多选后批量删除、批量重试失败/暂停的任务；分组头可整组勾选",
        ]),
        Entry(version: "v2.09", title: "播出日历与搜索筛选", lines: [
            "模块页新增「播出日历」：bangumi 每日放送周视图（今天 + 周一…周日），点哪天拉哪天，栏目结果 30 分钟缓存，重进即出屏",
            "搜索页新增年份/类型筛选：只在结果确实带年份或类型时出现，筛空后有清除筛选入口",
            "详情页「播放资源」卡补规格行：线路名带画质（如 1080P）或首集是 m3u8/MP4 时显示，数据里没有就不显示；媒体信息卡同步补「画质」行",
        ]),
        Entry(version: "v2.08", title: "Rex 细节核查与玻璃修正", lines: [
            "发现页 hero 与 TMDB 详情页评分徽章由实色蓝块改玻璃胶囊",
            "我的页周历修真 bug：按行号标星期跨月会算错，改真日期推算；热力格定宽改 flexible 列，窄屏不再溢出",
            "详情选集轨当前集加白边高亮，刚开播没有已看勾时也能定位",
        ]),
        Entry(version: "v2.07", title: "模块兼容加固", lines: [
            "Widget.http 透传 encoding/buffer/redirect/data：gbk 站不再乱码、redirect: 0 能拿到 3xx 与 Location、表单 POST 能发出去；响应新增最终重定向后地址",
            "设置页清空网盘凭证后猫源不再用旧 cookie；删模块时同步清其存储与栏目缓存",
            "FWENC 加密模块拒绝提示补原因与出路",
        ]),
        Entry(version: "v2.06", title: "模块全量自测与栏目缓存", lines: [
            "Node 沙盒全量复跑两官方模块：bangumi 5/5 栏目、rex-tmdb 走 http 的 5 栏全过（片单 0 条是 TMDB 官网 Cloudflare 挑战，已知）",
            "Widget.tmdb.get 遇 TMDB 错误对象直接报中文原因，不再是看不懂的 TypeError",
            "栏目结果缓存 30 分钟：重进栏目即出屏，手动重新加载绕缓存；加载更多失败回滚页码并出横幅报错重试",
        ]),
        Entry(version: "v2.05", title: "播放器起播与弱网", lines: [
            "mpv 探测收窄、缓存上限按内存分级；原生引擎起播前向缓冲 10 秒、起播 1 秒后长回 60 秒",
            "卡死看门狗分层：首卡 15 秒、恢复中 25 秒即触发恢复；拖动手势更灵敏（最小距离与方向锁定收窄，亮度/音量满程缩短）",
            "短集（15 分钟内）下一集预解析阈值 70% 提前到 50%",
        ]),
        Entry(version: "v2.04", title: "滚动流畅度与海报管线", lines: [
            "海报按尺寸分级解码（网格 480px、hero 900px、环境光背景 240px）；资源库玻璃卡去每卡阴影，滚动少一次离屏渲染",
            "直播重名分组不再折叠；CMS 跨线搜索并发上限 12，取消即停",
        ]),
        Entry(version: "v2.03", title: "启动提速与首屏分级加载", lines: [
            "配置改后台异步加载，预热/刷新延后 1.5 秒，历史记录启动解码改后台；冷启动到首屏可交互的阻塞点逐个拆掉",
            "发现页 12 小时磁盘缓存分级加载：先出旧数据、后台再刷新；海报预取 14 张减到 10 张；启动屏加深色底",
        ]),
        Entry(version: "v2.02", title: "官方模块目录预置", lines: [
            "模块页新增「官方模块目录」：未下载的 Rex 官方模块（Rex TMDB、动漫数据）先展示卡片，含作者、版本、栏目数与简介，点「下载」一键启用",
            "已导入的模块不再出现在目录里；Rex TMDB 卡片会提示需先在设置 → TMDB 填入自己的密钥",
        ]),
        Entry(version: "v2.01", title: "模块超时分层与错误分类", lines: [
            "Widget.http 单请求超时封顶 20 秒，超时与断网分开报错，不再转满 60 秒才报",
            "模块报错带【网络失败/脚本异常/超时】分类前缀；定时器回调异常不再闷满 60 秒",
        ]),
        Entry(version: "v2.00", title: "模块 HTTP 真实状态码", lines: [
            "Widget.http 不再恒报 200：返回真实 HTTP 状态码与响应头，404/403/Cloudflare 挑战页不再被误判为成功",
            "请求失败（断网/超时）返回状态 0 并带中文错误原因；正常返回的 body 解析行为不变",
        ]),
        Entry(version: "v1.99", title: "更新日志与全量复查", lines: [
            "更新日志补齐本轮全部版本条目（v1.90–v1.99），当前版本置顶高亮",
            "全量复查：底部胶囊四入口与设置页各行入口均有目标页；全仓无占位文案，面向用户英文仅剩专有名词",
        ]),
        Entry(version: "v1.98", title: "稳定扫荡", lines: [
            "全仓复查：强制解包与 try!/as! 已清零（仅剩 WKWebView 协议签名的隐式解包），主线程阻塞点逐项核过",
            "截图不再卡界面：mpv Metal 截图等文件时改异步等待，点截图后播放器操作不再卡住约半秒",
            "各页空状态与中文文案已统一走共享空状态，英文提示已清查",
        ]),
        Entry(version: "v1.97", title: "选集卡集标题副行", lines: [
            "播放器选集面板集卡：主行只显示集数，原始集名里的标题部分（如「第1集 归来」里的「归来」）显示为小字副行",
            "无标题数据的线路（纯数字/EP 编号）只显示集名，不再把原始编号当副行",
        ]),
        Entry(version: "v1.96", title: "搜索无结果折叠", lines: [
            "搜索左侧栏新增「无结果」折叠区：有响应但 0 结果的站点收在这里，默认折叠只露一行计数，点按展开看站名",
            "每站结果数橙色徽标与「全部」进度计数不变；超时/失败的站不进无结果区，仍只计入底部汇总",
        ]),
        Entry(version: "v1.95", title: "下载按剧分组", lines: [
            "下载页同剧多集收进一组（剧名 · 共 N 集 · 已下载 M 集），点按展开/折叠",
            "单集的剧仍是原来一条；组内集数按创建时间排序，左滑删除单集不变",
        ]),
        Entry(version: "v1.94", title: "模块卡自检结果", lines: [
            "模块卡副行已有作者 · 版本 · 栏目数；自检结果现留在卡上（上次自检时间 + 结论）",
            "自检结果按模块持久化，重启仍在；删除模块时一并清除",
        ]),
        Entry(version: "v1.93", title: "观看统计加强", lines: [
            "我的页新增连续观看天数（按每日观看台账往回数，今天没看从昨天起算）",
            "近 7 天观看时长柱状图（今天高亮，分钟数标在柱顶）",
        ]),
        Entry(version: "v1.92", title: "直播节目进度条", lines: [
            "直播频道行底部加当前节目细进度条（按 EPG 起止算已播比例，60 秒一拍推进）",
            "无当前节目时不显示进度条",
        ]),
        Entry(version: "v1.91", title: "Emby 服务器计数", lines: [
            "资源库「Emby 媒体库」卡片新增「电影：x · 剧集：y」计数行（Emby /Items/Counts 取数）",
            "服务器取不到数时对应位置显示 —",
        ]),
        Entry(version: "v1.90", title: "演职员跨线搜索", lines: [
            "详情页点演职员头像/名字 → 在自有线路上跨线搜索该演员",
            "与「相似推荐」点按共用同一搜索弹窗",
        ]),
        Entry(version: "v1.87", title: "线路长按更新", lines: [
            "资源库长按线路卡 →「更新线路」：立即拉取远程配置并给出结果提示",
            "资源库右上角 ↻ 一键更新全部远程线路，汇总已更新/已是最新/失败条数",
            "线路卡新鲜度改按上次更新时间显示；我的页热力格点按某天显示当天观看时长",
        ]),
        Entry(version: "v1.86", title: "更新日志与全量复查", lines: [
            "设置页新增「更新日志」页，内置近几版改动清单",
            "全量复查：各页空状态、图标与文案一致性（媒体服务器图标去重）",
        ]),
        Entry(version: "v1.85", title: "稳定扫荡与空状态补齐", lines: [
            "全仓强制解包清零，播放器图层改可选链/guard",
            "历史/下载/搜索/直播空状态统一共享 EmptyStateView",
            "直播台标改走 PosterImage 限流缓存",
        ]),
        Entry(version: "v1.84", title: "下载页存储用量", lines: [
            "存储用量卡：已下载总大小 + 海报缓存大小",
            "一键清理缓存（只清海报与内存缓存，不动已下载视频）",
        ]),
        Entry(version: "v1.83", title: "模块角标与相关推荐", lines: [
            "带弹幕模块的卡片加玻璃胶囊「弹幕」角标",
            "详情页相关推荐卡补年份·★评分行",
        ]),
        Entry(version: "v1.82", title: "播放器画质与画面", lines: [
            "右下角画质文本钮：显示当前分辨率，点开切 HLS 质量上限",
            "「画面」文本钮：适应/填充一键切，点播与直播共用同一入口",
        ]),
        Entry(version: "v1.81", title: "资源库排序与站点数", lines: [
            "配置排序切换：名称 / 站点数 / 最近使用",
            "分组头显示站点数（「分组名 · N 站」）",
        ]),
        Entry(version: "v1.80", title: "搜索页热搜与历史", lines: [
            "热搜 chips：TMDB 当日热门前 10，点即搜",
            "搜索历史单条删除（清空按钮保留）",
        ]),
        Entry(version: "v1.79", title: "我的页观看热力格", lines: [
            "近 12 周热力格按每日观看时长渲染（5 档强度）",
            "本周/本月观看统计：总时长 + 看了几天",
        ]),
        Entry(version: "v1.78", title: "详情页收尾", lines: [
            "底部「媒体信息」玻璃展开卡（来源站点/线路/集数/类型/年份等）",
            "TMDB 评分改五星条可视化",
        ]),
    ]

    var body: some View {
        SettingsPage(title: "更新日志") {
            Text("更新日志页内置近几版改动清单，只列已交付的内容。")
                .font(.footnote).foregroundStyle(Theme.textDim)
            ForEach(Self.entries) { entry in
                GlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(entry.version).font(.headline).foregroundStyle(Theme.text)
                            Text(entry.title).font(.subheadline).foregroundStyle(Theme.textDim)
                            Spacer()
                            if entry.version == Self.entries.first?.version {
                                Text("当前版本").font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Theme.glass, in: Capsule())
                                    .foregroundStyle(Theme.text)
                            }
                        }
                        ForEach(entry.lines, id: \.self) { line in
                            HStack(alignment: .top, spacing: 6) {
                                Text("·").foregroundStyle(Theme.textDim)
                                Text(line).font(.footnote).foregroundStyle(Theme.text)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 关于呱壳 — version and both runtime statuses live here (moved out
/// of the settings list at the user's request).
/// Result box for the Python ping race in AboutView: the ping
/// itself can hang forever on a wedged queue, so the checker
/// polls the box after a fixed sleep instead of awaiting it.
final class PingBox: @unchecked Sendable {
    var done = false
    var ok = false
}

struct AboutView: View {
    @State private var diagCount = Diagnostics.entries().count
    @State private var pyHealth = ""
    /// v2.36: short clock for the in-app recent-log list below.
    private static let diagTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        SettingsPage(title: "关于呱壳") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    aboutRow("应用", "呱壳 GuageTV")
                    Divider().background(Theme.glassStroke)
                    aboutRow("版本", SettingsView.buildLabel)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    aboutRow("Python 运行时", PythonRuntime.shared.statusText)
                    HStack(spacing: 10) {
                        Button("Python 健康检查") {
                            pyHealth = "检查中…"
                            Task {
                                let box = PingBox()
                                Task.detached {
                                    box.ok = (try? PythonRuntime.shared.invoke("ping", [])) != nil
                                    box.done = true
                                }
                                try? await Task.sleep(nanoseconds: 3_000_000_000)
                                if !box.done {
                                    pyHealth = "3 秒无响应：队列可能被某个蜘蛛占死，重启呱壳恢复"
                                } else {
                                    pyHealth = box.ok ? "响应正常" : "调用失败（看诊断日志）"
                                }
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Theme.glass, in: Capsule())
                        .foregroundStyle(Theme.text)
                        Button("重置蜘蛛熔断") {
                            SpiderBridge.shared.resetBreaker()
                            pyHealth = "熔断已重置"
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Theme.glass, in: Capsule())
                        .foregroundStyle(Theme.text)
                    }
                    if !pyHealth.isEmpty {
                        Text(pyHealth).font(.footnote).foregroundStyle(Theme.textDim)
                    }
                    Divider().background(Theme.glassStroke)
                    aboutRow("JS 运行时", "drpy2 3.9.52 · JavaScriptCore")
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("诊断日志").font(.headline).foregroundStyle(Theme.text)
                    Text("记录最近的 py 蜘蛛报错、模块失败、播放失败与崩溃自愈（最多 200 条，重复的折叠成一行）。哪个站挂了，把日志导出发出来就能直接定位。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    Text(Diagnostics.timingSummary())
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    // v2.36: the log used to be export-only — the
                    // self-heal record, the spider error class and
                    // the R6 playback timing were all "in the
                    // diagnostics" but invisible in the app. Show
                    // the latest folded groups here so a failure
                    // names itself without an export round-trip.
                    let recentDiag = Diagnostics.foldedEntries()
                        .sorted { $0.last > $1.last }.prefix(8)
                    if !recentDiag.isEmpty {
                        Divider().background(Theme.glassStroke)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("最近记录").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                            ForEach(Array(recentDiag.enumerated()), id: \.offset) { _, f in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(f.c).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                                        if f.count > 1 {
                                            Text("×\(f.count)").font(.caption).foregroundStyle(Theme.textDim)
                                        }
                                        Spacer()
                                        Text(Self.diagTime.string(from: Date(timeIntervalSince1970: f.last)))
                                            .font(.caption).foregroundStyle(Theme.textDim)
                                    }
                                    Text(f.m).font(.caption).foregroundStyle(Theme.textDim).lineLimit(2)
                                }
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        ShareLink(item: Diagnostics.exportText()) {
                            Text("导出日志").font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .background(Theme.glass, in: Capsule())
                                .foregroundStyle(Theme.text)
                        }
                        Button("清除") {
                            Diagnostics.clear()
                            diagCount = 0
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Theme.glass, in: Capsule())
                        .foregroundStyle(Theme.text)
                        Text("当前 \(diagCount) 条").font(.footnote).foregroundStyle(Theme.textDim)
                    }
                }
            }
            .onAppear { diagCount = Diagnostics.entries().count }
            Text("个人自用壳：内容来自你自己导入的线路与文件，呱壳不提供任何影视内容。")
                .font(.footnote).foregroundStyle(Theme.textDim)
        }
    }

    private func aboutRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(title).foregroundStyle(Theme.text)
            Spacer()
            Text(value).foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Setting pages (all functional, persisted via AppStorage)

struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 40)
        }
        .background(AmbientBackground(imageURL: nil))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 播放： default player engine — "auto" picks by file extension.
struct PlaySettingsView: View {
    @AppStorage("enginePreference") private var engine = "auto"
    @AppStorage("skipIntroSeconds") private var skipIntroSeconds = 0
    @AppStorage("skipOutroSeconds") private var skipOutroSeconds = 0
    @AppStorage("mpvRenderer") private var mpvRenderer = "auto"
    /// v2.92: mpv decode mode (see MPVController.hwdecValue).
    @AppStorage("player.mpvHwdec") private var mpvHwdec = "hw"
    @AppStorage("player.showSpeed") private var showSpeed = true
    @AppStorage("player.showResolution") private var showResolution = true
    @AppStorage("player.showPiPButton") private var showPiPButton = true
    @AppStorage("player.showAirPlayButton") private var showAirPlayButton = true
    @AppStorage("player.showEpisodeButton") private var showEpisodeButton = true
    @AppStorage("player.longPressBoost") private var longPressBoost = true
    @AppStorage("player.autoNext") private var autoNext = true
    @AppStorage("player.showClock") private var showClock = true
    @AppStorage("player.showScreenshot") private var showScreenshot = true
    @AppStorage("player.showGravity") private var showGravity = true
    @AppStorage("player.showRate") private var showRate = true
    @AppStorage("player.showEpisodeSwitch") private var showEpisodeSwitch = true
    @AppStorage("player.showStats") private var showStats = false
    @AppStorage("player.backgroundAudio") private var backgroundAudio = true
    @AppStorage("player.hlsAdblock") private var hlsAdblock = true
    @AppStorage("hlsAdblock.lastRemovedSegments") private var lastRemovedSegments = 0
    @AppStorage("hlsAdblock.lastRemovedSeconds") private var lastRemovedSeconds = 0.0
    @AppStorage("hlsAdblock.lastFilteredAt") private var lastFilteredAt = 0.0
    @AppStorage("gesture.boostRate") private var boostRate = 2.0
    @AppStorage("player.scrubFraction") private var scrubFraction = 0.3
    @AppStorage("player.scrubCapSeconds") private var scrubCapSeconds = 600.0
    @AppStorage("player.scrubGridScale") private var scrubGridScale = 1.0
    @AppStorage("player.scrubHaptics") private var scrubHaptics = true
    @AppStorage("player.scrubPreviewNative") private var scrubPreviewNative = true
    @AppStorage("player.scrubPreviewMPV") private var scrubPreviewMPV = true
    @AppStorage("danmaku.enabled") private var danmakuEnabled = false
    @AppStorage("danmaku.apiTemplate") private var danmakuAPI = ""
    @AppStorage("danmaku.blockWords") private var danmakuBlockWords = ""

    /// 上次去广告过滤的统计行（v1.67）；无记录时提示尚未过滤过。
    private var lastAdFilterText: String {
        guard lastRemovedSegments > 0, lastFilteredAt > 0 else {
            return "尚未过滤过广告段——打开一部点播片后，这里会显示上次过滤结果。"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let when = formatter.string(from: Date(timeIntervalSince1970: lastFilteredAt))
        return "上次过滤：移除 \(lastRemovedSegments) 段（约 \(Int(lastRemovedSeconds)) 秒）· \(when)"
    }

    var body: some View {
        SettingsPage(title: "播放") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("默认播放引擎").font(.headline).foregroundStyle(Theme.text)
                    Picker("引擎", selection: $engine) {
                        Text("自动").tag("auto")
                        Text("原生").tag("native")
                        Text("增强 mpv").tag("mpv")
                    }
                    .pickerStyle(.segmented)
                    Text("自动：m3u8/mp4 用原生引擎（省电硬解），mkv/flv 等用 mpv 增强引擎。原生播不了的片，改成「增强 mpv」强制走 mpv。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("mpv 渲染方式").font(.headline).foregroundStyle(Theme.text)
                    Picker("渲染", selection: $mpvRenderer) {
                        Text("Metal（GPU）").tag("auto")
                        Text("软件").tag("sw")
                    }
                    .pickerStyle(.segmented)
                    Text("Metal：画面由 GPU 直出，省电不发热，4K 和 HDR 更好；个别片源画面异常时切回「软件」。下次打开播放器生效。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("mpv 解码").font(.headline).foregroundStyle(Theme.text)
                    Picker("解码", selection: $mpvHwdec) {
                        Text("硬解").tag("hw")
                        Text("自动").tag("auto")
                        Text("软解").tag("sw")
                    }
                    .pickerStyle(.segmented)
                    Text("硬解走 VideoToolbox，省电；个别片源硬解花屏/绿屏时切软解。当前解码方式显示在播放页左上角的规格药丸里（HW / SW）。下次打开播放器生效。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("跳过片头片尾").font(.headline).foregroundStyle(Theme.text)
                    SkipSecondsEditor(title: "片头跳过", seconds: $skipIntroSeconds)
                    SkipSecondsEditor(title: "片尾跳过", seconds: $skipOutroSeconds)
                    Text("每集开始自动快进片头设定的秒数；片尾剩余不足设定秒数时自动切下一集。0 = 关闭。续播时以续播位置为准，不再叠加跳片头。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("按钮与功能").font(.headline).foregroundStyle(Theme.text)
                    Toggle("网速显示", isOn: $showSpeed)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("分辨率显示", isOn: $showResolution)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("画中画按钮", isOn: $showPiPButton)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("投屏按钮", isOn: $showAirPlayButton)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("选集按钮", isOn: $showEpisodeButton)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("长按倍速", isOn: $longPressBoost)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("自动播放下一集", isOn: $autoNext)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("当前时间显示", isOn: $showClock)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("截图按钮", isOn: $showScreenshot)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("画面适配按钮", isOn: $showGravity)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("倍速按钮", isOn: $showRate)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("切集按钮（上一集/下一集）", isOn: $showEpisodeSwitch)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("播放统计浮层", isOn: $showStats)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("后台音频播放", isOn: $backgroundAudio)
                    Toggle("HLS 去广告", isOn: $hlsAdblock)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("点播 m3u8 经本地代理过滤广告片段（异域名插播 / 标记广告段）；某部片播不了时关掉它再试。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    Text(lastAdFilterText)
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    Text("关掉的项不再出现在播放页，对应功能同时停用；下次打开播放器生效。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("手势").font(.headline).foregroundStyle(Theme.text)
                    Text("长按倍速的倍数").font(.subheadline).foregroundStyle(Theme.text)
                    Picker("倍速", selection: $boostRate) {
                        Text("1.5x").tag(1.5)
                        Text("2x").tag(2.0)
                        Text("3x").tag(3.0)
                    }
                    .pickerStyle(.segmented)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("横滑快进").font(.headline).foregroundStyle(Theme.text)
                    Text("一屏范围").font(.subheadline).foregroundStyle(Theme.text)
                    Picker("一屏范围", selection: $scrubFraction) {
                        Text("20%").tag(0.2)
                        Text("30%").tag(0.3)
                        Text("50%").tag(0.5)
                        Text("整片").tag(1.0)
                    }
                    .pickerStyle(.segmented)
                    Text("封顶秒数").font(.subheadline).foregroundStyle(Theme.text)
                    Picker("封顶秒数", selection: $scrubCapSeconds) {
                        Text("300 秒").tag(300.0)
                        Text("600 秒").tag(600.0)
                        Text("900 秒").tag(900.0)
                    }
                    .pickerStyle(.segmented)
                    Text("逐格粗细").font(.subheadline).foregroundStyle(Theme.text)
                    Picker("逐格粗细", selection: $scrubGridScale) {
                        Text("细").tag(0.5)
                        Text("标准").tag(1.0)
                        Text("粗").tag(2.0)
                    }
                    .pickerStyle(.segmented)
                    Toggle("拖动逐格震动", isOn: $scrubHaptics)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("原生预览图", isOn: $scrubPreviewNative)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Toggle("mpv 关键帧跟手", isOn: $scrubPreviewMPV)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("横滑一屏走多远：默认 30% 且封顶 600 秒；选「整片」回到旧版一滑到底。4 分钟内的短片一律整片映射。关掉逐格震动后拖动无震、松手确认震保留；弱机可关预览图或跟手。播放中改完立即生效，不用重开播放器。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("弹幕").font(.headline).foregroundStyle(Theme.text)
                    Toggle("弹幕总开关", isOn: $danmakuEnabled)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("在线弹幕接口模板").font(.subheadline).foregroundStyle(Theme.text)
                    TextField("https://…/danmaku?title={title}&ep={ep}", text: $danmakuAPI)
                        .font(.footnote)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius))
                    Text("填一个返回弹幕数据的接口地址，用 {title} 和 {ep} 占位剧名和集数；返回 B 站式 XML 或 JSON 数组都能解析。留空则只能在播放页手动加载弹幕文件。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    // v2.10: 字号/透明度/速度/区域/描边移入独立的
                    // 弹幕外观页，这里只留开关、接口与屏蔽词。
                    NavigationLink { DanmakuSettingsView() } label: {
                        HStack {
                            Text("弹幕外观").font(.subheadline).foregroundStyle(Theme.text)
                            Spacer()
                            Text("字号 · 透明度 · 区域 · 描边").font(.caption).foregroundStyle(Theme.textDim)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textDim)
                        }
                    }
                    .buttonStyle(.plain)
                    Text("屏蔽词").font(.subheadline).foregroundStyle(Theme.text)
                    TextField("词与词之间用逗号隔开，含词的弹幕不显示", text: $danmakuBlockWords)
                        .font(.footnote)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius))
                }
            }
        }
    }

}

/// 音画： kernel choice cards on top (the same enginePreference
/// key the 播放 page writes), then the 画面 rows — fit mode, the
/// player's own brightness, and the two HDR behaviours the mpv
/// GPU path honours. Layout follows the reference settings page:
/// one card of selectable kernel rows with descriptions and a
/// checkmark, quiet footnote explanations under each card.
struct AVSettingsView: View {
    @AppStorage("enginePreference") private var engine = "auto"
    @AppStorage("videoGravity") private var gravity = "aspect"
    @AppStorage("player.keepBrightness") private var keepBrightness = false
    @AppStorage("player.brightness") private var playerBrightness = 0.7
    @AppStorage("player.hdrMapping") private var hdrMapping = "auto"
    @AppStorage("player.hdrLayer") private var hdrLayer = "auto"

    var body: some View {
        SettingsPage(title: "音画") {
            GlassCard {
                VStack(spacing: 0) {
                    kernelRow(tag: "auto", title: "自动选择",
                              desc: "按片源格式自动选引擎：m3u8/mp4 走直通引擎，其余走 App 内核；某个引擎播不了时会自动回退另一个。")
                    Divider().overlay(Theme.glassStroke)
                    kernelRow(tag: "mpv", title: "内核 1.0",
                              desc: "使用 App 自带播放内核（mpv），支持音轨、字幕和更完整的播放控制，格式兼容最全，推荐默认使用。")
                    Divider().overlay(Theme.glassStroke)
                    kernelRow(tag: "native", title: "内核 2.0",
                              desc: "新一代直通引擎：原生杜比视界与杜比全景声、更快的拖动响应；异常时自动回退 App 内核。")
                }
            }
            Text("不同播放内核对起播速度、格式兼容性和字幕能力的表现不同，切换后重新进入播放器生效。")
                .font(.footnote).foregroundStyle(Theme.textDim)

            Text("画面").font(.headline).foregroundStyle(Theme.text)
                .padding(.top, 4)
            GlassCard {
                VStack(spacing: 0) {
                    menuRow(title: "画面适配方式",
                            value: gravity == "fill" ? "填充屏幕" : "适应屏幕") {
                        Button("适应屏幕") { gravity = "aspect" }
                        Button("填充屏幕") { gravity = "fill" }
                    }
                    Divider().overlay(Theme.glassStroke)
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("单独调整播放亮度", isOn: $keepBrightness)
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Text("播放时使用独立亮度；结束播放后，恢复原来的屏幕亮度。")
                            .font(.footnote).foregroundStyle(Theme.textDim)
                        if keepBrightness {
                            HStack(spacing: 10) {
                                Image(systemName: "sun.min").foregroundStyle(Theme.textDim)
                                Slider(value: $playerBrightness, in: 0.1...1.0, step: 0.05)
                                    .tint(Theme.accent)
                                Image(systemName: "sun.max.fill").foregroundStyle(Theme.textDim)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                    Divider().overlay(Theme.glassStroke)
                    menuRow(title: "HDR 动态映射",
                            value: hdrModeLabel(hdrMapping)) {
                        Button("自动") { hdrMapping = "auto" }
                        Button("开") { hdrMapping = "on" }
                        Button("关") { hdrMapping = "off" }
                    }
                    Divider().overlay(Theme.glassStroke)
                    menuRow(title: "HDR 增强层",
                            value: hdrModeLabel(hdrLayer)) {
                        Button("自动") { hdrLayer = "auto" }
                        Button("开") { hdrLayer = "on" }
                        Button("关") { hdrLayer = "off" }
                    }
                }
            }
            Text("HDR 动态映射与增强层需要逐帧处理，仅对 App 内核（mpv · GPU 渲染）生效，播放时更耗电、更易发热；选「自动」时按片源决定。")
                .font(.footnote).foregroundStyle(Theme.textDim)
        }
    }

    private func hdrModeLabel(_ value: String) -> String {
        switch value { case "on": return "开"; case "off": return "关"; default: return "自动" }
    }

    /// One selectable kernel row: title, honest description, and
    /// a blue checkmark on the current choice.
    private func kernelRow(tag: String, title: String, desc: String) -> some View {
        Button { engine = tag } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title3.weight(.medium)).foregroundStyle(Theme.text)
                    Text(desc).font(.subheadline).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if engine == tag {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold)).foregroundStyle(.blue)
                        .padding(.top, 4)
                }
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A settings row whose value is picked from a menu, value
    /// and up/down chevron on the right (reference-page style).
    private func menuRow<Content: View>(title: String, value: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 10) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                Spacer()
                Text(value).font(.subheadline).foregroundStyle(Theme.textDim)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.textDim)
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
    }
}

/// 操控： double-tap seek step on the mpv surface; single tap toggles play.
struct ControlSettingsView: View {
    @AppStorage("seekStep") private var step = 15.0

    var body: some View {
        SettingsPage(title: "操控") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("双击快进/快退").font(.headline).foregroundStyle(Theme.text)
                    Picker("步长", selection: $step) {
                        Text("10 秒").tag(10.0)
                        Text("15 秒").tag(15.0)
                        Text("30 秒").tag(30.0)
                    }
                    .pickerStyle(.segmented)
                    Text("播放页单击画面 = 播放/暂停；双击左半屏快退、右半屏快进，双引擎通用。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
    }
}

/// 字幕： subtitle scale applied by the mpv engine (libass rendering).
struct SubtitleSettingsView: View {
    @AppStorage("subtitleScale") private var scale = 1.0
    @AppStorage("subtitles.osKey") private var osKey = ""

    var body: some View {
        SettingsPage(title: "字幕") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("外挂字幕 · OpenSubtitles").font(.headline).foregroundStyle(Theme.text)
                    SecureField("API Key", text: $osKey)
                        .font(.footnote)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius))
                    Text("播放页 → 播放设置 → 外挂字幕 → 在线搜索字幕 用它搜字幕。Key 在 opensubtitles.com 免费注册后、于 API consumers 里自建，只存本机。本地字幕文件（srt/vtt/ass）不需要 Key。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("字幕大小（mpv 引擎）").font(.headline).foregroundStyle(Theme.text)
                    Slider(value: $scale, in: 0.5...2.0, step: 0.1)
                        .tint(Theme.text)
                    HStack {
                        Text("小").font(.caption).foregroundStyle(Theme.textDim)
                        Spacer()
                        Text(String(format: "%.0f%%", scale * 100))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                        Spacer()
                        Text("大").font(.caption).foregroundStyle(Theme.textDim)
                    }
                    Text("对 ASS/SRT 等字幕生效，下次播放时应用。原生引擎的字幕大小跟随系统设置。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
    }
}

/// Per-second skip editor: a 0–300 s slider (1 s steps) plus preset
/// chips. Used by 播放 settings and by the in-player skip sheet, both
/// bound to the same AppStorage keys, so a change anywhere applies
/// everywhere (outro checks read the value live).
struct SkipSecondsEditor: View {
    let title: String
    @Binding var seconds: Int
    private let presets = [0, 30, 60, 90, 120, 180]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.subheadline).foregroundStyle(Theme.text)
                Spacer()
                Text(seconds == 0 ? "关" : "\(seconds) 秒")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    .monospacedDigit()
            }
            Slider(value: Binding(get: { Double(seconds) },
                                  set: { seconds = Int($0.rounded()) }),
                   in: 0...300, step: 1)
                .tint(Theme.accent)
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { preset in
                    Button(preset == 0 ? "关" : "\(preset)") { seconds = preset }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(seconds == preset ? Theme.accent : Theme.glass, in: Capsule())
                        .foregroundStyle(seconds == preset ? .white : Theme.text)
                }
            }
        }
    }
}
