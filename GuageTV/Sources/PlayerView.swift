import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Playback page — dual engine under ONE custom chrome (v8, modelled on
/// the reference layout the user picked):
///  - top-left: close + [rotate, lock] pill; top-right: [aspect,
///    screenshot, PiP/AirPlay] pill
///  - bottom: title/episode block, thin seek bar with a round knob,
///    [play/pause + time pill] … [episode list, rate, more] pill
///  - single tap toggles chrome, double tap left/right seeks ∓step
/// Engines: AVPlayer via AVPlayerLayer (HLS/MP4 — hardware decode) or
/// libmpv (MKV/FLV/TS/… — FFmpeg). Engine by extension, forceable in
/// 播放设置 or per-session from the ••• menu.
struct PlayerView: View {
    struct EpisodeRef: Identifiable {
        let name: String
        let url: String
        var id: String { name + "|" + url }
    }

    /// Outcome of resolving one episode: the playable URL plus its
    /// headers, or the resolver's own failure text (spider errors
    /// surface verbatim, per the v1.20 diagnostics rule).
    enum ResolveResult {
        case ok(url: String, header: [String: String])
        case failed(String)

        /// v2.31: lets call sites record resolve timing without
        /// re-switching on the outcome.
        var isOK: Bool {
            if case .ok = self { return true }
            return false
        }
    }

    /// Resolves one episode (line, episode) to a playable URL —
    /// DetailView builds it from the site's playerContent / parse
    /// path. Spider lines hand the player only raw episode ids, so
    /// next-episode and line switches resolve on demand through it.
    typealias Resolver = (Int, Int) async -> ResolveResult

    @State private var episodes: [EpisodeRef]
    var pic: String = ""
    let baseHeader: [String: String]
    var title: String = ""
    /// Live channel playback (set by LiveView): skip the forward
    /// buffer so a live stream stays close to real time.
    let isLive: Bool
    /// All play lines (names + raw episode lists) for in-player
    /// line switching; empty for single-shot players.
    let lineNames: [String]
    let lineEpisodes: [[EpisodeRef]]
    let episodeResolver: Resolver?
    /// (line, episode, resolvedURL, header) — DetailView refreshes
    /// the history entry when playback moves to another episode.
    let onEpisodeChange: ((Int, Int, String, [String: String]) -> Void)?
    /// Module danmaku (v1.61): when set, each episode's comments
    /// come from this loader (Forward danmu modules of the same
    /// package) instead of the API template. danmakuForced shows
    /// them even when the global "弹幕" switch is off; turning the
    /// in-player toggle off clears it for this session.
    let danmakuLoader: ((Int) async -> Data?)?
    @State private var danmakuForced: Bool = false
    /// v2.28 (guide 资源与字幕章): the winning resource's /
    /// item's playerType — "system" prefers the native engine,
    /// "app" the software (mpv) one, empty means auto. A manual
    /// engine switch / recovery step (engineOverride) still wins
    /// over it, so the failure ladder can always move engines.
    let modulePlayerType: String
    /// v2.28: module subtitles — the opening episode's tracks
    /// (item externalSubtitles + loadSubtitle entry) and a
    /// per-episode loader for later episodes. The player
    /// auto-loads the isDefault track (else the first) and
    /// lists the rest in the subtitle menu, grouped above
    /// OpenSubtitles (priority: module > online search).
    let initialSubtitles: [FWDSubtitle]
    let subtitleLoader: ((Int) async -> [FWDSubtitle])?
    /// v2.29 (guide 内容类型章): a per-session auto-next
    /// override from the module (continuousPlay, or music /
    /// audiobook content). Non-nil forces auto-next ON for
    /// this session; nil leaves the user's global
    /// "自动播放下一集" switch in charge.
    let autoNextOverride: Bool?
    /// v2.43: 直播时移——生效的回看模板与拼模板用的原始频道
    /// 地址（回看地址本身不能再当模板底）。有模板时播放器
    /// 底部出现「-30 分钟」回退钮；无模板时不显示。
    let catchupTemplate: String?
    let catchupBaseURL: String?
    /// v2.56: 生效的回看天数（频道级 catchup-days；线路级无此字段
    /// 时为 nil = 不限期）。days == 0 时「-30 分钟」时移钮不显示，
    /// 30 分钟前已出回看期。
    let catchupDays: Int?
    /// 时移中正在播的回看地址（nil = 实时直播流）；时移起点
    /// 时刻只用于 toast 文案。
    @State private var timeshiftURL: String?
    @State private var timeshiftStart: Date?
    @State private var availableModuleSubtitles: [FWDSubtitle] = []
    @State private var moduleSubtitleLoadedFor: Int?
    /// Toggle binding for the in-player settings sheet: on =
    /// global switch or this session's forced module danmaku;
    /// off clears both.
    private var danmakuToggle: Binding<Bool> {
        Binding(get: { danmakuEnabled || danmakuForced },
                set: { value in
                    danmakuEnabled = value
                    if !value { danmakuForced = false }
                })
    }
    @State private var activeLine: Int
    @State private var resolved: [Int: (url: String, header: [String: String])]
    @State private var resolvingEpisode = false
    let initialLine: Int
    let initialIndex: Int

    /// Effective play header for the current episode: its own
    /// resolved header when it went through a resolver, else the
    /// header the player was opened with.
    var header: [String: String] { resolved[index]?.header ?? baseHeader }
    /// When set, playback reports its position to HistoryStore and
    /// resumes at resumeAt once the duration is known.
    var historyID: String?
    var resumeAt: Double = 0

    @State private var index: Int
    @StateObject private var mpv = MPVController()
    @StateObject private var native = NativeController()
    @State private var engineOverride: Bool?
    @State private var showChrome = true
    @State private var chromeGeneration = 0
    @State private var showEpisodes = false
    @State private var episodeSegment = 0
    @State private var episodeReversed = false
    @State private var showPlayerSettings = false
    @State private var showQualitySheet = false
    @State private var showDLNA = false
    /// Screen brightness captured when the player's own
    /// brightness setting （设置 → 音画 → 单独调整播放亮度） takes
    /// over, restored verbatim when the player closes.
    @State private var brightnessBeforePlay: CGFloat?
    @State private var rotationLocked = false
    /// Device battery for the status strip (Rex shows it next to
    /// the net speed). -1 = unknown. Refreshed on appear and by
    /// the 5-second progress loop.
    @State private var batteryLevel: Float = -1
    @State private var toast: String?
    @State private var dragMode: DragMode?
    @State private var dragStartTime: Double = 0
    @State private var dragStartLevel: Double = 0
    @State private var dragLevel: Double = 0
    @State private var scrubTarget: Double = 0
    @State private var hudVisible = false
    @State private var previewImage: UIImage?
    @State private var previewTask: Task<Void, Never>?
    @State private var lastPreviewTarget: Double = -10
    /// v2.38: scrub haptic ticks — the last step bucket the target
    /// crossed, plus the mpv live-follow throttle stamp.
    @State private var lastScrubTickBucket: Int?
    @State private var lastFollowAt = Date.distantPast
    @State private var showRemaining = false
    @State private var didResume = false
    @State private var hudGeneration = 0
    /// Where a freshly (re)built engine should land: set on engine
    /// switches and failure recovery so playback continues at the
    /// same position instead of restarting from zero.
    @State private var pendingStart: Double?
    /// Failure recovery ladder: 0 = rebuild same engine, 1 = switch
    /// engine, 2 = surface the error. Reset by progress / episode
    /// change / manual engine switch.
    @State private var recoveryStep = 0
    @State private var lastFailureAt: Date?
    @State private var boostActive = false
    @State private var rateBeforeBoost: Double = 1
    @State private var toastGeneration = 0
    /// Stall watchdog state (see watchdogTick).
    @State private var stallTicks = 0
    @State private var lastWatchTime: Double = -1
    /// v2.31 起播打点：播放器打开时刻与首帧是否已记（只记
    /// 本次打开的首播首帧，切集/换线不再重复记）。
    @State private var playOpenedAt: Date?
    @State private var firstFrameRecorded = false
    /// v2.31 自动换线打点：最近一次失败原文（分类用）与
    /// 是否正处在一次换线触发的 switchLine 中。
    @State private var lastFailureMessage: String?
    @State private var failoverInFlight = false
    /// P4 音频中断恢复：中断开始时记下当时是否在播，中断结束
    /// 且系统建议恢复时用它决定要不要续播。
    @State private var wasPlayingBeforeInterruption = false

    private enum DragMode { case scrub, brightness, volume, episodeSwipe }
    @Environment(\.dismiss) private var dismiss

    init(urlString: String, header: [String: String] = [:], title: String = "", isLive: Bool = false,
         catchupTemplate: String? = nil, catchupBaseURL: String? = nil, catchupDays: Int? = nil) {
        _episodes = State(initialValue: [EpisodeRef(name: "", url: urlString)])
        self.baseHeader = header
        self.title = title
        self.isLive = isLive
        self.catchupTemplate = catchupTemplate
        self.catchupBaseURL = catchupBaseURL
        self.catchupDays = catchupDays
        self.lineNames = []
        self.lineEpisodes = []
        self.episodeResolver = nil
        self.onEpisodeChange = nil
        self.danmakuLoader = nil
        _danmakuForced = State(initialValue: false)
        self.modulePlayerType = ""
        self.initialSubtitles = []
        self.subtitleLoader = nil
        self.autoNextOverride = nil
        self.initialLine = 0
        self.initialIndex = 0
        _activeLine = State(initialValue: 0)
        _resolved = State(initialValue: [:])
        _index = State(initialValue: 0)
    }

    init(episodes: [EpisodeRef], startIndex: Int, header: [String: String] = [:], title: String = "",
         historyID: String? = nil, resumeAt: Double = 0, pic: String = "",
         lineNames: [String] = [], lineIndex: Int = 0, lineEpisodes: [[EpisodeRef]] = [],
         initialResolved: (url: String, header: [String: String])? = nil,
         resolver: Resolver? = nil,
         onEpisodeChange: ((Int, Int, String, [String: String]) -> Void)? = nil,
         danmakuLoader: ((Int) async -> Data?)? = nil,
         danmakuForced: Bool = false,
         isLive: Bool = false,
         modulePlayerType: String = "",
         initialSubtitles: [FWDSubtitle] = [],
         subtitleLoader: ((Int) async -> [FWDSubtitle])? = nil,
         autoNextOverride: Bool? = nil,
         catchupTemplate: String? = nil, catchupBaseURL: String? = nil, catchupDays: Int? = nil) {
        let start = min(max(startIndex, 0), max(episodes.count - 1, 0))
        _episodes = State(initialValue: episodes)
        self.baseHeader = header
        self.title = title
        self.isLive = isLive
        self.historyID = historyID
        self.resumeAt = resumeAt
        self.pic = pic
        self.lineNames = lineNames
        self.lineEpisodes = lineEpisodes
        self.episodeResolver = resolver
        self.onEpisodeChange = onEpisodeChange
        self.danmakuLoader = danmakuLoader
        _danmakuForced = State(initialValue: danmakuForced)
        self.modulePlayerType = modulePlayerType
        self.initialSubtitles = initialSubtitles
        self.subtitleLoader = subtitleLoader
        self.autoNextOverride = autoNextOverride
        self.catchupTemplate = catchupTemplate
        self.catchupBaseURL = catchupBaseURL
        self.catchupDays = catchupDays
        self.initialLine = lineIndex
        self.initialIndex = start
        _activeLine = State(initialValue: lineIndex)
        _resolved = State(initialValue: initialResolved.map { [start: $0] } ?? [:])
        _index = State(initialValue: start)
    }

    /// Engine heuristic (auto mode): the HLS/MP4 family stays on
    /// the native engine (Dolby Vision / HDR + battery), every
    /// other container goes to mpv, and extension-less URLs (proxy
    /// play links) default native — the recovery ladder switches
    /// engines if the first pick can't play.
    private static let nativeExtensions: Set<String> = ["m3u8", "mp4", "mov", "m4v"]

    private static let mpvExtensions: Set<String> = [
        "mkv", "flv", "avi", "wmv", "rmvb", "rm", "ts", "mpg", "mpeg",
        "m2ts", "webm", "3gp", "asf", "vob", "f4v",
    ]

    private var current: EpisodeRef {
        let raw = episodes[min(index, episodes.count - 1)]
        // v2.43 时移中播的是回看地址（两个引擎都监听 playURL
        // 变化重载，见 engineLayer / MPVPlayerView.onChange）。
        if let timeshiftURL {
            return EpisodeRef(name: raw.name, url: timeshiftURL)
        }
        if let hit = resolved[index] {
            return EpisodeRef(name: raw.name, url: hit.url)
        }
        return raw
    }

    private var isMPV: Bool {
        if let engineOverride { return engineOverride }
        // v2.28: the module's playerType preference ("system" /
        // "app") sits between a manual override and the user's
        // saved engine preference.
        if modulePlayerType == "system" { return false }
        if modulePlayerType == "app" { return true }
        switch UserDefaults.standard.string(forKey: "enginePreference") ?? "auto" {
        case "mpv": return true
        case "native": return false
        default:
            guard let url = URL(string: current.url) else { return false }
            let ext = url.pathExtension.lowercased()
            if Self.nativeExtensions.contains(ext) { return false }
            return Self.mpvExtensions.contains(ext)
        }
    }

    private var isPlaying: Bool { isMPV ? mpv.isPlaying : native.isPlaying }
    private var isBuffering: Bool { isMPV ? mpv.isBuffering : native.isBuffering }
    private var netSpeedBytes: Double { isMPV ? mpv.netSpeedBytes : native.netSpeedBytes }
    private var specText: String { isMPV ? mpv.specText : native.specText }
    @AppStorage("skipIntroSeconds") private var skipIntroSeconds = 0
    @AppStorage("skipOutroSeconds") private var skipOutroSeconds = 0
    /// Player feature switches (设置 → 播放 writes these; default on).
    @AppStorage("player.showSpeed") private var showSpeedPill = true
    @AppStorage("player.showResolution") private var showResolutionPill = true
    @AppStorage("player.showPiPButton") private var showPiPButton = true
    @AppStorage("player.showAirPlayButton") private var showAirPlayButton = true
    @AppStorage("player.showEpisodeButton") private var showEpisodeButton = true
    @AppStorage("player.longPressBoost") private var longPressBoostEnabled = true
    @AppStorage("player.autoNext") private var autoNextEnabled = true
    /// Second wave of button switches (v1.35): every small chrome
    /// button gets its own toggle in 设置 → 播放.
    @AppStorage("player.showClock") private var showClock = true
    @AppStorage("player.showScreenshot") private var showScreenshotButton = true
    @AppStorage("player.showGravity") private var showGravityButton = true
    @AppStorage("player.showRate") private var showRateButton = true
    @AppStorage("player.showEpisodeSwitch") private var showEpisodeSwitch = true
    /// R5 (v1.82): bottom-right quality text button — shows the
    /// current resolution (e.g. 1080P), opens the HLS cap sheet.
    @AppStorage("player.showQuality") private var showQualityButton = true
    /// v1.40 additions: HLS quality cap, stats overlay, gesture
    /// tuning, portrait swipe-to-switch, danmaku and subtitles.
    @AppStorage("player.hlsQuality") private var hlsQuality = "auto"
    @AppStorage("player.showStats") private var showStats = false
    @AppStorage("gesture.boostRate") private var boostRateSetting = 2.0
    @AppStorage("player.swipeEpisodesPortrait") private var swipeEpisodesPortrait = true
    /// v2.42: horizontal-scrub tuning — read live via @AppStorage
    /// so a change in the in-player settings sheet applies to the
    /// current session without reopening the player.
    @AppStorage("player.scrubFraction") private var scrubFraction = 0.3
    @AppStorage("player.scrubCapSeconds") private var scrubCapSeconds = 600.0
    @AppStorage("player.scrubGridScale") private var scrubGridScale = 1.0
    @AppStorage("player.scrubHaptics") private var scrubHapticsEnabled = true
    @AppStorage("player.scrubPreviewNative") private var scrubPreviewNativeEnabled = true
    @AppStorage("player.scrubPreviewMPV") private var scrubPreviewMPVEnabled = true
    @AppStorage("danmaku.enabled") private var danmakuEnabled = false
    @AppStorage("danmaku.apiTemplate") private var danmakuAPITemplate = ""
    @StateObject private var danmakuStore = DanmakuStore()
    @State private var externalCues: [SubCue] = []
    @State private var externalSubName = ""
    @State private var externalCues2: [SubCue] = []
    @State private var externalSubName2 = ""
    @State private var showSubPicker2 = false
    @State private var showDanmakuPicker = false
    @State private var showSubPicker = false
    @State private var showSubSearch = false
    @State private var sleepDeadline: Date?
    @State private var sleepAtEpisodeEnd = false
    @State private var triedLines: Set<Int> = []
    @State private var prefetching: Set<Int> = []
    /// v2.73: 哪些集号的 resolved 确由 prefetchNext 填入——
    /// 命中统计只认这个集合。首集初始解析（DetailView 传入
    /// initialResolved）与换线同步解析也写 resolved，但不进
    /// 此集合，误算不成命中；换线时整集清空（见 switchLine）。
    @State private var prefetchedEpisodes: Set<Int> = []
    /// P5: which episode index the 70% prefetch has already fired
    /// for — set once per episode so a failed resolve doesn't
    /// re-trigger on every progress tick past 70%.
    @State private var prefetchTriggeredForEpisode: Int?
    /// v2.17: which episode's prefetch failed — the progress
    /// handler re-arms exactly one retry once playback passes
    /// threshold + 15%, so a transient spider failure doesn't
    /// leave the cut to a synchronous resolve at episode end.
    @State private var prefetchFailedForEpisode: Int?
    /// v2.17: which episode already spent its one retry — stops
    /// a twice-failed prefetch from re-firing on every tick past
    /// the retry threshold.
    @State private var prefetchRetryUsedForEpisode: Int?
    /// Same key 设置 → 音画 writes; the in-player settings sheet
    /// offers it too (mpv applies it on the next load).
    @AppStorage("videoGravity") private var videoGravity = "aspect"
    @State private var didSkipIntro = false
    private var currentTime: Double { isMPV ? mpv.currentTime : native.currentTime }
    private var duration: Double { isMPV ? mpv.duration : native.duration }
    /// v2.53: Settings stores seekStep as a Double (AppStorage
    /// 10.0/15.0/30.0); the old `as? Int` cast never matched an
    /// NSNumber holding a Double, so the step was stuck at 15s
    /// whatever the user picked. Read via NSNumber so both
    /// stored shapes work.
    private var seekStep: Double {
        (UserDefaults.standard.object(forKey: "seekStep") as? NSNumber)?.doubleValue ?? 15
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                engineLayer
                    .id(isMPV ? "mpv" : "av")
                gestureLayer(size: geo.size)
                VolumeHost()
                    .frame(width: 2, height: 2)
                    .opacity(0.02)
                    .allowsHitTesting(false)
                if hudVisible, dragMode == .scrub {
                    // v2.93: the pill used to hang at the top
                    // centre, right on top of the title bar and
                    // the stats strip (user screenshot: the time
                    // bubble covers the title, the +offset sits
                    // on the PiP icon). It now rides above the
                    // bottom bar, and the chrome hides for the
                    // duration of the drag (see the chrome gate
                    // below), so nothing competes with it.
                    VStack { Spacer(); scrubPill }
                } else if hudVisible {
                    hud
                }
                if danmakuEnabled || danmakuForced, !danmakuStore.items.isEmpty {
                    DanmakuView(store: danmakuStore, mpv: mpv, native: native, isMPV: isMPV)
                        .allowsHitTesting(false)
                }
                if !externalCues.isEmpty {
                    SubtitleOverlayView(cues: externalCues, mpv: mpv, native: native, isMPV: isMPV)
                        .allowsHitTesting(false)
                }
                if !externalCues2.isEmpty {
                    SubtitleOverlayView(cues: externalCues2, mpv: mpv, native: native, isMPV: isMPV,
                                        bottomPadding: 148, fontSize: 13.5)
                        .allowsHitTesting(false)
                }
                if showStats {
                    statsOverlay
                        .allowsHitTesting(false)
                }
                if isBuffering || resolvingEpisode {
                    bufferingDots
                } else if !isPlaying && duration > 0 {
                    // Paused: one big plain play glyph in the centre
                    // (reference-player style — no glass, no card).
                    Button { Haptics.medium(); togglePlay() } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 54, weight: .medium))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 10)
                            .frame(width: 96, height: 96)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if showChrome, dragMode != .scrub {
                    chrome(isLandscape: geo.size.width > geo.size.height)
                }
                if let toast {
                    Text(toast)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.black.opacity(0.7), in: Capsule())
                        .transition(.opacity)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if UserDefaults.standard.bool(forKey: "player.keepBrightness") {
                brightnessBeforePlay = UIScreen.main.brightness
                let saved = UserDefaults.standard.object(forKey: "player.brightness") as? Double
                UIScreen.main.brightness = CGFloat(saved ?? Double(UIScreen.main.brightness))
            }
            UIDevice.current.isBatteryMonitoringEnabled = true
            batteryLevel = UIDevice.current.batteryLevel
            if playOpenedAt == nil { playOpenedAt = Date() }
            LocalProxyServer.shared.startInBackground()
            loadDanmakuForCurrentEpisode()
            refreshModuleSubtitles()
            // P5: no immediate prefetch here any more — the next
            // episode is pre-resolved once playback passes 70%
            // (see the currentTime change handler below).
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            mpv.onFailure = { handlePlaybackFailure($0) }
            mpv.onEnded = { advanceToNext() }
            native.onFailure = { handlePlaybackFailure($0) }
            native.onEnded = { advanceToNext() }
            scheduleChromeHide()
            applyStatsSamplingFlags()
        }
        .onChange(of: duration) { _ in
            applyPendingStartIfNeeded()
            applyResumeIfNeeded()
            applyIntroSkipIfNeeded()
        }
        .onChange(of: isPlaying) { _, playing in
            // v2.31: first time the engine reports playing after
            // the player opened = first frame (approx). Only the
            // first episode of the session is timed — later
            // episodes' starts include their resolve time and
            // would pollute the start-up metric.
            if playing, !firstFrameRecorded, let openedAt = playOpenedAt {
                firstFrameRecorded = true
                Diagnostics.recordFirstFrame(
                    ms: Int(Date().timeIntervalSince(openedAt) * 1000),
                    engine: isMPV ? "mpv" : "原生", isLive: isLive)
            }
        }
        .onChange(of: currentTime) { _ in
            if currentTime > 3, recoveryStep != 0 { recoveryStep = 0; triedLines.removeAll() }
            checkOutroSkip()
            // P5: prefetch the next episode once playback passes
            // the threshold (was: immediately on appear /
            // episode change, i.e. at 0% — a spider round trip
            // even for episodes abandoned seconds in). duration
            // <= 0 (live / unknown) never triggers; the flag makes
            // it once per episode so a failed resolve doesn't
            // re-fire on every tick past the threshold. v2.05:
            // short episodes (< 15 min, e.g. short dramas) fire
            // at 50% — at 70% a slow spider resolve can still be
            // running when the episode ends; long episodes stay
            // at 70% so the resolve isn't wasted on abandonment.
            // v2.17 retry: the old code left a failed prefetch
            // dead for the rest of the episode (the trigger flag
            // was already set), so the cut resolved synchronously
            // and the user waited. One retry is re-armed once
            // progress passes threshold + 15% (65% short / 85%
            // long); the retry-used flag is set when it fires, so
            // a twice-failed prefetch never loops on later ticks.
            let prefetchThreshold = duration < 900 ? 0.50 : 0.70
            let prefetchRetryThreshold = min(prefetchThreshold + 0.15, 0.90)
            if duration > 0 {
                let progress = currentTime / duration
                if progress >= prefetchThreshold,
                   prefetchTriggeredForEpisode != index {
                    prefetchTriggeredForEpisode = index
                    prefetchNext()
                } else if progress >= prefetchRetryThreshold,
                          prefetchFailedForEpisode == index,
                          prefetchRetryUsedForEpisode != index {
                    prefetchFailedForEpisode = nil
                    prefetchRetryUsedForEpisode = index
                    prefetchTriggeredForEpisode = index
                    prefetchNext()
                }
            }
        }
        .onChange(of: showStats) { _ in applyStatsSamplingFlags() }
        .onChange(of: showSpeedPill) { _ in applyStatsSamplingFlags() }
        .task { await saveProgressLoop() }
        .onDisappear {
            saveProgress(accumulate: false)
            // F3: stop the mpv poll timer and the native progress
            // observer; with PiP off, also drop the engine
            // callbacks so the controllers can deallocate instead
            // of ticking on a dismissed player (the .task loop
            // above is cancelled by SwiftUI automatically).
            mpv.stop()
            native.teardown()
            if !native.isPiPActive {
                mpv.onFailure = nil
                mpv.onEnded = nil
                native.onFailure = nil
                native.onEnded = nil
            }
            if let brightnessBeforePlay {
                UIScreen.main.brightness = brightnessBeforePlay
            }
            brightnessBeforePlay = nil
        }
        // P4 音频中断恢复：订阅走 .onReceive，生命周期跟视图走，
        // 视图消失即取消订阅，无需手动移除，不泄漏。
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            handleAudioInterruption(note)
        }
        .onChange(of: index) { _ in
            didSkipIntro = false
            pendingStart = nil
            recoveryStep = 0
            stallTicks = 0
            pokeChrome()
        }
        .sheet(isPresented: $showEpisodes) { episodeSheet }
        .sheet(isPresented: $showPlayerSettings) { playerSettingsSheet }
        .sheet(isPresented: $showQualitySheet) { qualitySheet }
        .sheet(isPresented: $showDLNA) {
            DLNACastView(mediaURL: current.url, title: title) { message in
                showToast(message)
            }
        }
        .sheet(isPresented: $showSubSearch) {
            SubSearchView(title: title) { cues, name in
                externalCues = cues
                externalSubName = name
                showSubSearch = false
                showToast("字幕已加载：\(name)")
            }
        }
        .fileImporter(isPresented: $showDanmakuPicker,
                      allowedContentTypes: [.xml, .json, .plainText],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    danmakuStore.load(data: data)
                    showToast(danmakuStore.items.isEmpty ? "弹幕文件没解析出内容" : "弹幕已加载（\(danmakuStore.items.count) 条）")
                }
            }
        }
        .fileImporter(isPresented: $showSubPicker,
                      allowedContentTypes: [.plainText, .text],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let cues = SubtitleParser.parse(data: data, fileName: url.lastPathComponent)
                    if cues.isEmpty {
                        showToast("字幕文件没解析出内容（支持 srt / vtt / ass）")
                    } else {
                        externalCues = cues
                        externalSubName = url.lastPathComponent
                        showToast("字幕已加载：\(url.lastPathComponent)")
                    }
                }
            }
        }
        .fileImporter(isPresented: $showSubPicker2,
                      allowedContentTypes: [.plainText, .text],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let cues = SubtitleParser.parse(data: data, fileName: url.lastPathComponent)
                    if cues.isEmpty {
                        showToast("副字幕文件没解析出内容（支持 srt / vtt / ass）")
                    } else {
                        externalCues2 = cues
                        externalSubName2 = url.lastPathComponent
                        showToast("副字幕已加载：\(url.lastPathComponent)")
                    }
                }
            }
        }
        .onChange(of: hlsQuality) { _, _ in applyHLSQuality() }
    }

    // MARK: engine layers

    /// Where a (re)load should land: an explicit pending start
    /// (engine switch / recovery / line switch) wins; the history
    /// resume point applies ONLY to the episode the player was
    /// opened with — before the resident-engine refactor every
    /// episode rebuild re-applied it to the wrong episode.
    private var effectiveStartAt: Double {
        if let pendingStart { return pendingStart }
        return (activeLine == initialLine && index == initialIndex) ? resumeAt : 0
    }

    @ViewBuilder
    private var engineLayer: some View {
        // VOD m3u8 goes through the HLS ad filter when enabled;
        // every other URL loads exactly as resolved.
        let playURL = HLSAdFilter.proxyURL(for: current.url, header: header,
                                           isLive: isLive)
        if let url = URL(string: playURL) {
            if isMPV {
                MPVPlayerView(url: url, header: header,
                              startAt: effectiveStartAt, controller: mpv)
            } else {
                AVPlayerLayerView(player: native.player,
                                  onLayer: { native.setupPiP(layer: $0) })
                    .ignoresSafeArea()
                    .onAppear { native.load(url: url, header: header, isLive: isLive) }
                    .onChange(of: playURL) { _ in
                        if let next = URL(string: playURL) {
                            native.load(url: next, header: header, isLive: isLive)
                        }
                    }
                    .onDisappear { native.pause() }
            }
        } else {
            Text("播放地址无效").foregroundStyle(.secondary)
        }
    }

    // MARK: gestures

    private func gestureLayer(size: CGSize) -> some View {
        HStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                // v2.88: the double-tap seek and the single-tap
                // chrome toggle used to recognise the same taps
                // independently — one double-tap fired the single
                // tap first (chrome flipped + one buzz) and then
                // the double tap (seek + a second buzz). Exclusive
                // composition: the single tap only fires once the
                // double tap has failed, so a double-tap seeks
                // once, buzzes once, and leaves chrome alone.
                .gesture(TapGesture(count: 2).onEnded {
                    Haptics.tap(); seekBy(-seekStep); showSeekToast(delta: -seekStep)
                }.exclusively(before: TapGesture(count: 1).onEnded { toggleChrome() }))
            Color.clear
                .contentShape(Rectangle())
                .gesture(TapGesture(count: 2).onEnded {
                    Haptics.tap(); seekBy(seekStep); showSeekToast(delta: seekStep)
                }.exclusively(before: TapGesture(count: 1).onEnded { toggleChrome() }))
        }
        .simultaneousGesture(
            // v2.05: 8pt minimum distance + a 6pt direction lock
            // (was 14/10) — the scrub/brightness/volume drag
            // engages sooner, closer to the reference player's feel.
            DragGesture(minimumDistance: 8)
                .onChanged { value in handleDrag(value, size: size) }
                .onEnded { value in endDrag(value) }
        )
        // Hold to fast-forward (mainstream player behaviour): a
        // deliberate 2-second hold anywhere boosts to 2x until
        // release. The threshold is long on purpose — the drag
        // gesture needs real movement, a hold stays put — so a
        // scrub never trips the boost by accident; handleDrag also
        // stands down while boosting. Engagement happens in
        // `perform` (fires only once the full 2 s has elapsed);
        // `pressing` only watches for the release edge.
        .onLongPressGesture(minimumDuration: 2.0, maximumDistance: 12, pressing: { isPressing in
            if !isPressing { releaseBoost() }
        }) {
            engageBoost()
        }
    }

    /// v2.88: single-tap chrome toggle, extracted so both
    /// halves of gestureLayer share the one exclusive tap.
    private func toggleChrome() {
        Haptics.tap()
        withAnimation(Theme.animChrome) { showChrome.toggle() }
        if showChrome { scheduleChromeHide() }
    }

    private func engageBoost() {
        guard longPressBoostEnabled, !boostActive, isPlaying else { return }
        boostActive = true
        rateBeforeBoost = currentRate
        setRate(boostRateSetting, persist: false)
        showToast("2 倍速播放中，松开恢复")
    }

    private func releaseBoost() {
        guard boostActive else { return }
        boostActive = false
        setRate(rateBeforeBoost, persist: false)
    }

    /// One drag, three jobs (mainstream player behaviour): horizontal
    /// scrubs, vertical on the left half is brightness, on the right
    /// half volume. Direction locks on first clear movement; a HUD
    /// shows the value only while adjusting — nothing stays on screen.
    private func handleDrag(_ value: DragGesture.Value, size: CGSize) {
        if boostActive { return }
        let dx = value.translation.width
        let dy = value.translation.height
        if dragMode == nil {
            guard abs(dx) > 6 || abs(dy) > 6 else { return }
            if abs(dx) > abs(dy) {
                dragMode = .scrub
                dragStartTime = currentTime
                scrubTarget = currentTime
                lastScrubTickBucket = nil
            } else if swipeEpisodesPortrait, size.height > size.width, episodes.count > 1 {
                // Portrait (short-drama) mode: a vertical swipe
                // switches episodes instead of riding brightness /
                // volume; the switch itself fires in endDrag.
                dragMode = .episodeSwipe
            } else if value.startLocation.x < size.width / 2 {
                dragMode = .brightness
                dragStartLevel = Double(UIScreen.main.brightness)
                dragLevel = dragStartLevel
            } else {
                dragMode = .volume
                dragStartLevel = VolumeControl.current()
                dragLevel = dragStartLevel
            }
            if dragMode != .episodeSwipe {
                hudGeneration += 1
                withAnimation(Theme.animChrome) { hudVisible = true }
            }
        }
        switch dragMode {
        case .scrub:
            guard duration > 0 else { return }
            // v2.38: a full-width swipe used to cross the whole
            // film — the user asked for a slower scrub. One full
            // swipe now covers at most 30% of the runtime, capped
            // at 10 minutes; short videos keep the full mapping.
            // v2.42: both numbers are user-settable (Settings →
            // 播放 → 横滑快进， or the in-player settings sheet);
            // 整片档 (fraction 1.0) restores the old full mapping.
            let span = scrubSpan(for: duration)
            let delta = Double(dx) / Double(size.width) * span
            scrubTarget = min(max(dragStartTime + delta, 0), duration)
            scrubTickIfNeeded()
            scrubMoved(to: scrubTarget)
        case .brightness:
            // v2.05: 180pt of vertical travel covers the full range
            // (was 220) — brightness/volume track the finger faster.
            let level = min(max(dragStartLevel - Double(dy) / 180, 0.05), 1)
            dragLevel = level
            UIScreen.main.brightness = CGFloat(level)
        case .volume:
            let level = min(max(dragStartLevel - Double(dy) / 180, 0), 1)
            dragLevel = level
            VolumeControl.set(level)
        case .episodeSwipe:
            break   // resolved on release in endDrag
        case .none:
            break
        }
    }

    private func endDrag(_ value: DragGesture.Value) {
        if dragMode == .scrub, duration > 0 { Haptics.tap(); seek(to: scrubTarget) }
        if dragMode == .episodeSwipe {
            let dy = value.translation.height
            if dy < -70 { nextEpisode() } else if dy > 70 { prevEpisode() }
        }
        clearPreview()
        dragMode = nil
        hudGeneration += 1
        let gen = hudGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if gen == hudGeneration { withAnimation(Theme.animChrome) { hudVisible = false } }
        }
    }

    /// Scrub feedback: a floating card above the bottom bar
    /// (v2.93: moved down from the top centre — see the render
    /// gate) — the target frame on top when the native engine can render one
    /// (v2.38: the user asked to see where the scrub lands), then
    /// target / total and the signed offset from the drag start.
    /// mpv follows the drag with live keyframe seeks instead, so
    /// its card stays text-only and the picture itself previews.
    private var scrubPill: some View {
        VStack(spacing: 5) {
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 168, height: 94)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.smallRadius))
            }
            VStack(spacing: 2) {
                Text("\(timeLabel(scrubTarget)) / \(timeLabel(duration))")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                Text(deltaLabel)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.text.opacity(0.75))
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Color(white: 0.16).opacity(0.88), in: RoundedRectangle(cornerRadius: 18))
        .padding(.bottom, 84)
    }

    private var deltaLabel: String {
        let delta = Int(scrubTarget - dragStartTime)
        return (delta >= 0 ? "+" : "-") + timeLabel(Double(abs(delta)))
    }

    @ViewBuilder
    private var hud: some View {
        VStack(spacing: 8) {
            switch dragMode {
            case .scrub, .episodeSwipe:
                EmptyView()
            case .brightness:
                hudBar(icon: "sun.max.fill", level: dragLevel)
            case .volume:
                hudBar(icon: dragLevel == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", level: dragLevel)
            case .none:
                EmptyView()
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: Theme.innerCardRadius))
    }

    private func hudBar(icon: String, level: Double) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title3)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25)).frame(width: 110, height: 4)
                Capsule().fill(Color.white).frame(width: 110 * level, height: 4)
            }
            Text("\(Int(level * 100))%")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
        }
    }

    // MARK: chrome

    private func chrome(isLandscape: Bool) -> some View {
        VStack(spacing: 2) {
            statusStrip(compact: !isLandscape)
            topBar(isLandscape: isLandscape)
            Spacer()
            bottomBar(compact: !isLandscape)
        }
        .transition(.opacity)
    }

    /// Reference-player (Rex) status strip: plain white text and
    /// glyphs straight on the picture — clock at the far left,
    /// resolution / net speed / battery at the far right. No glass.
    private func statusStrip(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            if showClock { clockText }
            Spacer(minLength: 4)
            if showResolutionPill, !specText.isEmpty {
                Text(specText)
                    .font(.system(size: compact ? 11 : 12))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            if showSpeedPill {
                Text(Self.formatSpeed(netSpeedBytes))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Image(systemName: batterySymbol)
                .font(.system(size: compact ? 14 : 16))
                .foregroundStyle(.white.opacity(0.9))
        }
        .padding(.horizontal, compact ? 14 : 22)
        .padding(.top, 8)
    }

    /// Playback stats overlay (v1.40): resolution / bitrate /
    /// fps / dropped frames / cache, for tuning and diagnosis.
    private var statsOverlay: some View {
        VStack {
            HStack {
                Text(statsText)
                    .font(.system(size: 10.5).monospaced())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                Spacer()
            }
            Spacer()
        }
        .padding(.top, 58)
        .padding(.leading, 14)
    }

    private var statsText: String {
        if isMPV {
            return [specText, mpv.fpsText, mpv.dropText, mpv.cacheText,
                    Self.formatSpeed(netSpeedBytes)]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return [specText, native.bitrateText, Self.formatSpeed(netSpeedBytes)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func applyHLSQuality() {
        native.applyQualityCap(hlsQuality)
        mpv.applyHLSBitrate(hlsQuality)
    }

    /// R5 (v1.82): bottom-right quality button label — the
    /// current height from specText ("1920×1080 · H.264" →
    /// "1080P"); "画质" while the resolution is still unknown
    /// (live start / non-video / spec not sampled yet).
    private var qualityButtonLabel: String {
        let height = currentResolutionHeight
        return height.map { "\($0)P" } ?? "画质"
    }

    /// Height parsed out of specText ("W×H" or "W×H · codec"),
    /// nil when no size has been sampled yet.
    private var currentResolutionHeight: Int? {
        let parts = specText.split(separator: "×", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let digits = parts[1].prefix(while: { $0.isNumber })
        guard let height = Int(digits), height > 0 else { return nil }
        return height
    }

    /// R5 (v1.82): HLS quality cap sheet — same four caps as
    /// the settings sheet's "画质（HLS 多码率）" section, plus
    /// the live resolution on top. Glass list styling matches
    /// playerSettingsSheet; switching applies immediately to
    /// the running item (native preferredMaximumResolution /
    /// mpv hls-bitrate) and persists via player.hlsQuality.
    private var qualitySheet: some View {
        NavigationStack {
            List {
                if let height = currentResolutionHeight {
                    Section {
                        HStack {
                            Text("当前分辨率").foregroundStyle(Theme.text)
                            Spacer()
                            Text(specText).foregroundStyle(Theme.textDim)
                        }
                    } header: {
                        Text("正在播放")
                    } footer: {
                        Text("当前为 \(height)P。切换上限后正在播的流即时重选码率。")
                    }
                }
                Section {
                    ForEach([("auto", "自动"), ("1080", "最高 1080p"), ("720", "最高 720p"), ("480", "最高 480p")], id: \.0) { option in
                        Button {
                            Haptics.selection()
                            hlsQuality = option.0
                            applyHLSQuality()
                            showToast(option.0 == "auto" ? "画质：自动" : "画质上限：\(option.1)")
                        } label: {
                            HStack {
                                Text(option.1).foregroundStyle(Theme.text)
                                Spacer()
                                if hlsQuality == option.0 {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                    }
                } header: {
                    Text("画质上限（HLS 多码率）")
                } footer: {
                    Text("仅对 HLS 多码率流生效；单码率 / MP4 不受影响。")
                }
                Section {
                    Button {
                        toggleGravity()
                    } label: {
                        HStack {
                            Label(videoGravity == "fill" ? "填充屏幕" : "适应屏幕",
                                  systemImage: "aspectratio")
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(Theme.textDim)
                        }
                    }
                } header: {
                    Text("画面")
                } footer: {
                    Text("点播与直播共用同一入口，点按即切换。")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AmbientBackground(imageURL: nil))
            .navigationTitle("画质")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showQualitySheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    /// F3: stats sampling follows the overlay toggle; the speed
    /// pill keeps the native access-log sampler alive on its own.
    /// Opening the overlay refreshes once immediately so it is
    /// not blank until the next 1s tick.
    private func applyStatsSamplingFlags() {
        mpv.statsSamplingEnabled = showStats
        native.statsSamplingEnabled = showStats
        native.speedSamplingEnabled = showSpeedPill || showStats
        if showStats {
            mpv.refreshStatsNow()
            native.refreshBitrateStat()
        }
    }

    private var batterySymbol: String {
        guard batteryLevel >= 0 else { return "battery.100" }
        switch batteryLevel {
        case 0.875...: return "battery.100"
        case 0.625...: return "battery.75"
        case 0.375...: return "battery.50"
        case 0.125...: return "battery.25"
        default: return "battery.0"
        }
    }

    /// Title row in the reference layout: plain ✕ + "剧名 第N集" on
    /// the left, a row of plain white function icons on the right
    /// （画面适配 / 截图 / 选集 / 画中画 / 投屏 / 播放设置）. Rotation
    /// and its lock moved into the settings sheet — the reference
    /// chrome carries neither.
    private func topBar(isLandscape: Bool) -> some View {
        // Portrait phones are narrow (360–430pt): six 38pt icons
        // plus the close button and title used to sum wider than
        // the screen and push the last icons off the right edge
        // (v1.57 device report). Compact metrics keep every icon
        // on screen; landscape keeps the roomy reference metrics.
        let compact = !isLandscape
        return HStack(spacing: compact ? 6 : 12) {
            Button { Haptics.tap(); dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: compact ? 38 : 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // P2 (v1.69): line name under the title so the viewer
            // always knows which play line is active. Derived
            // from the @State activeLine, so a manual or automatic
            // line switch updates it in the same render pass.
            VStack(alignment: .leading, spacing: 1) {
                Text(titleLine)
                    .font(.system(size: compact ? 15 : 16, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let lineName = activeLineName {
                    Text(lineName)
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                // v2.43: 时移中在标题下挂「回看中 · HH:mm」，
                // 一眼知道现在看的不是实时流。
                if let start = timeshiftStart, timeshiftURL != nil {
                    Text("回看中 · \(Self.clockFormatter.string(from: start))")
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            HStack(spacing: compact ? 6 : 14) {
                if showGravityButton {
                    Button { Haptics.selection(); toggleGravity(); pokeChrome() } label: {
                        topIcon("aspectratio", compact: compact)
                    }
                    .buttonStyle(.plain)
                }
                if showScreenshotButton {
                    Button { Haptics.tap(); saveSnapshot() } label: {
                        topIcon("camera", compact: compact)
                    }
                    .buttonStyle(.plain)
                }
                if showEpisodeButton, episodes.count > 1 {
                    Button { Haptics.tap(); showEpisodes = true; pokeChrome() } label: {
                        topIcon("film", compact: compact)
                    }
                    .buttonStyle(.plain)
                }
                if !isMPV {
                    if showPiPButton, AVPictureInPictureController.isPictureInPictureSupported() {
                        Button { Haptics.tap(); native.togglePiP() } label: {
                            topIcon(native.isPiPActive ? "pip.exit" : "pip.enter", compact: compact)
                        }
                        .buttonStyle(.plain)
                    }
                    if showAirPlayButton {
                        RoutePickerView()
                            .frame(width: compact ? 34 : 40, height: 40)
                            .contentShape(Rectangle())
                    }
                }
                Button { Haptics.tap(); showPlayerSettings = true; pokeChrome() } label: {
                    topIcon("ellipsis", compact: compact)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, compact ? 10 : 18)
        .padding(.top, 2)
    }

    /// Generous hit frame (the v1.36-proven 44pt height — the Rex
    /// restyle shrank these to 30pt and the end buttons stopped
    /// feeling taps on device) with an explicit content shape so
    /// the whole frame is hot, glyph unchanged at 19pt. Width is
    /// 38 so six icons plus the close button still fit a portrait
    /// screen without clipping the edges.
    private func topIcon(_ name: String, compact: Bool = false) -> some View {
        Image(systemName: name)
            .font(.system(size: 19, weight: .regular))
            .foregroundStyle(.white)
            .frame(width: compact ? 32 : 38, height: 44)
            .contentShape(Rectangle())
    }

    private var titleLine: String {
        let epName = guageEpisodeDisplayName(current.name, index: index)
        if title.isEmpty { return epName }
        if current.name.isEmpty || current.name == title { return title }
        return "\(title) \(epName)"
    }

    /// P2 (v1.69): name of the line currently playing, or nil
    /// when the player was opened without line info (plain URL
    /// playback) or the name is blank — the subtitle row hides.
    private var activeLineName: String? {
        guard lineNames.indices.contains(activeLine) else { return nil }
        let name = lineNames[activeLine].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Bottom chrome in the reference layout: elapsed time at the
    /// far left of the seek row, total at the far right (tap it to
    /// flip to remaining), then a control row — transport icons
    /// bottom-left, plain-text buttons bottom-right （引擎 / 选集 /
    /// 倍速， where the reference shows 原画 / 选集 / 倍速）.
    private func bottomBar(compact: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: compact ? 8 : 12) {
                Text(timeLabel(currentTime))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                SeekBar(value: currentTime, duration: duration,
                        preview: previewImage,
                        onDrag: { scrubMoved(to: $0) }) { seconds in
                    seek(to: seconds)
                    clearPreview()
                }
                Text(showRemaining
                     ? "-\(timeLabel(max(duration - currentTime, 0)))"
                     : timeLabel(duration))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .onTapGesture { Haptics.tap(); showRemaining.toggle(); pokeChrome() }
            }
            HStack(spacing: compact ? 10 : 24) {
                Button { Haptics.medium(); togglePlay(); pokeChrome() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: compact ? 36 : 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Episode stepping sits bottom-left in the
                // reference layout. Shown whenever the title has
                // episodes at all (v1.36 behaviour kept); the
                // arrows dim at the bounds.
                if showEpisodeSwitch, !episodes.isEmpty {
                    Button { Haptics.selection(); prevEpisode(); pokeChrome() } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(index > 0 ? .white : .white.opacity(0.35))
                            .frame(width: compact ? 36 : 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { Haptics.selection(); nextEpisode(); pokeChrome() } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(index < episodes.count - 1 ? .white : .white.opacity(0.35))
                            .frame(width: compact ? 36 : 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                // v2.43 直播时移：有回看模板的直播频道才出现。
                // v2.56: 回看天数为 0 时 30 分钟前已出回看期，不出钮。
                // 时移中「回直播」与「-30 分钟」并列：前者回
                // 实时流，后者按新的「现在」重算 30 分钟前。
                if isLive, let catchupTemplate, !catchupTemplate.isEmpty, catchupDays != 0 {
                    Button { Haptics.selection(); enterTimeshift(); pokeChrome() } label: {
                        Text("-30 分钟")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    if timeshiftURL != nil {
                        Button { Haptics.selection(); exitTimeshift(); pokeChrome() } label: {
                            Text("回直播")
                                .font(.system(size: compact ? 14 : 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button { Haptics.selection(); switchEngine(manual: true); pokeChrome() } label: {
                    Text(isMPV ? "MPV" : "原生")
                        .font(.system(size: compact ? 14 : 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                if showEpisodeButton, episodes.count > 1 {
                    Button { Haptics.tap(); showEpisodes = true; pokeChrome() } label: {
                        Text("选集")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                if showRateButton {
                    Button { Haptics.selection(); cycleRate(); pokeChrome() } label: {
                        Text(currentRate == 1 ? "倍速" : "倍速 \(String(format: "%.2g", currentRate))")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                // R5 (v1.82): bottom-right quality text button —
                // current resolution (e.g. 1080P) when known, else
                // "画质"; tap opens the HLS cap sheet. Shown for
                // VOD and live alike (no isLive/episode gating).
                if showQualityButton {
                    Button { Haptics.tap(); showQualitySheet = true; pokeChrome() } label: {
                        Text(qualityButtonLabel)
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                // R5 (v1.82): fill mode as a bottom-row text
                // button — the same entry for VOD and live
                // (previously only the top-right icon + the
                // settings Picker; the icon can be hidden and
                // competes for space in portrait). Shares the
                // "画面适配按钮" toggle with the top icon.
                if showGravityButton {
                    Button { Haptics.selection(); toggleGravity(); pokeChrome() } label: {
                        Text(videoGravity == "fill" ? "填充" : "适应")
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, compact ? 14 : 22)
        .padding(.bottom, 16)
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Current wall-clock time — far left of the status strip in
    /// the reference layout, plain text, no capsule. TimelineView
    /// re-renders it on a slow tick.
    private var clockText: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            Text(Self.clockFormatter.string(from: context.date))
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
        }
    }

    /// Buffering indicator in the reference style: three white
    /// dots cycling in the centre of the picture — no card, no
    /// caption. The phase derives from the timeline clock so it
    /// animates without any state of its own.
    private var bufferingDots: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let phase = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Color.white)
                        .frame(width: 10, height: 10)
                        .opacity(i == phase ? 1 : 0.25)
                }
            }
        }
    }

    static func codecName(_ subType: FourCharCode) -> String {
        let bytes: [UInt8] = [UInt8((subType >> 24) & 0xff), UInt8((subType >> 16) & 0xff),
                              UInt8((subType >> 8) & 0xff), UInt8(subType & 0xff)]
        let code = String(bytes: bytes, encoding: .ascii) ?? ""
        switch code {
        case "avc1": return "H.264"
        case "hvc1", "hev1": return "H.265"
        case "vp09": return "VP9"
        case "av01": return "AV1"
        case "mp4v": return "MPEG-4"
        default: return code
        }
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        let kb = bytesPerSec / 1024
        if kb < 1024 { return "\(Int(kb.rounded())) KB/s" }
        return String(format: "%.1f MB/s", kb / 1024)
    }

    /// Episode picker, Rex-aligned (v1.75): glass sheet with
    /// 30-per-segment tabs, a 正序/倒序 switch and episode tiles —
    /// the playing one filled white like the reference's selected
    /// card border. (Line episodes carry no stills, so the cards
    /// are text tiles rather than 16:9 thumbnails; each tile shows
    /// the episode number with the episode title (parsed from the
    /// raw name) as a small subtitle line, or just the number when
    /// the line carries no title (v1.97).
    private var episodeSheet: some View {
        let display = episodeReversed ? Array(episodes.indices.reversed())
                                      : Array(episodes.indices)
        let segCount = max(1, (display.count + 29) / 30)
        let seg = min(episodeSegment, segCount - 1)
        let visible = Array(display.dropFirst(seg * 30).prefix(30))
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        if segCount > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(0..<segCount, id: \.self) { s in
                                        Text("\(s * 30 + 1)–\(min((s + 1) * 30, episodes.count))")
                                            .font(.caption.weight(s == seg ? .semibold : .regular))
                                            .padding(.horizontal, 11).padding(.vertical, 6)
                                            .background(s == seg ? Color.white : Theme.glass, in: Capsule())
                                            .foregroundStyle(s == seg ? .black : Theme.text.opacity(0.85))
                                            .onTapGesture {
                                                withAnimation(Theme.animQuick) { episodeSegment = s }
                                                Haptics.selection()
                                            }
                                    }
                                }
                            }
                        }
                        Spacer()
                        Button {
                            withAnimation(Theme.animQuick) {
                                episodeReversed.toggle()
                                episodeSegment = 0
                            }
                            Haptics.selection()
                        } label: {
                            Label(episodeReversed ? "倒序" : "正序",
                                  systemImage: "arrow.up.arrow.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(Theme.glass, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                              spacing: 10) {
                        ForEach(visible, id: \.self) { i in
                            episodeTile(i)
                        }
                    }
                }
                .padding(16)
            }
            .background(AmbientBackground(imageURL: nil))
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showEpisodes = false }
                }
            }
            .onAppear { episodeSegment = index / 30 }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func episodeTile(_ i: Int) -> some View {
        let current = i == index
        // Rex-aligned card (v1.97): main line is just the episode
        // number, the title part of the raw name (if any) sits below
        // as a small subtitle; lines with no title data show only
        // the episode name (the old raw-name subtitle, e.g. "01",
        // was redundant noise, not a title).
        let parts = guageEpisodeNameParts(episodes[i].name)
        let displayName = guageEpisodeDisplayName(parts.marker, index: i)
        return Button {
            Haptics.selection()
            showEpisodes = false
            goToEpisode(i)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(current ? Color.black : Theme.text)
                    .lineLimit(1)
                if let title = parts.title {
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(current ? Color.black.opacity(0.6) : Theme.textDim)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(current ? Color.white : Theme.glass,
                        in: RoundedRectangle(cornerRadius: Theme.smallRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius)
                .stroke(current ? Color.white : Theme.glassStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    /// One track picker section （音轨 / 字幕）: hidden entirely
    /// when the stream has no such tracks; 字幕 gets a 关闭 row.
    @ViewBuilder
    private func trackSection(title: String, tracks: [PlayerTrack], current: Int,
                                allowOff: Bool, select: @escaping (Int) -> Void) -> some View {
        if !tracks.isEmpty {
            Section(title) {
                if allowOff {
                    Button { Haptics.selection(); select(-1) } label: {
                        HStack {
                            Text("关闭").foregroundStyle(Theme.text)
                            Spacer()
                            if current == -1 {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                ForEach(tracks) { track in
                    Button { Haptics.selection(); select(track.id) } label: {
                        HStack {
                            Text(track.label).foregroundStyle(Theme.text).lineLimit(1)
                            Spacer()
                            if track.id == current {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
            }
        }
    }

    /// In-player settings (the bottom-right gear): everything the
    /// old ellipsis menu held — rate, seek steps, engine switch —
    /// plus the live feature toggles and the fill mode, bound to
    /// the same AppStorage keys 设置 → 播放 / 音画 write.
    private var playerSettingsSheet: some View {
        NavigationStack {
            List {
                Section("投屏") {
                    Button {
                        showPlayerSettings = false
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            showDLNA = true
                        }
                    } label: {
                        HStack {
                            Label("DLNA 投到电视", systemImage: "tv")
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(Theme.textDim)
                        }
                    }
                }
                if isMPV {
                    trackSection(title: "音轨", tracks: mpv.audioTracks,
                                 current: mpv.currentAudioID, allowOff: false) {
                        mpv.selectAudio($0)
                    }
                    trackSection(title: "字幕", tracks: mpv.subTracks,
                                 current: mpv.currentSubID, allowOff: true) {
                        mpv.selectSub($0)
                    }
                    trackSection(title: "副字幕（双字幕）", tracks: mpv.subTracks,
                                 current: mpv.currentSecondarySubID, allowOff: true) {
                        mpv.selectSecondarySub($0)
                    }
                } else {
                    trackSection(title: "音轨", tracks: native.audioTracks,
                                 current: native.currentAudioID, allowOff: false) {
                        native.selectAudio($0)
                    }
                    trackSection(title: "字幕", tracks: native.subTracks,
                                 current: native.currentSubID, allowOff: true) {
                        native.selectSub($0)
                    }
                }
                if lineNames.count > 1 {
                    Section("播放线路") {
                        ForEach(lineNames.indices, id: \.self) { i in
                            Button {
                                Haptics.selection()
                                showPlayerSettings = false
                                switchLine(i)
                            } label: {
                                HStack {
                                    Text(lineNames[i]).foregroundStyle(Theme.text)
                                    Spacer()
                                    if i == activeLine {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("倍速 · 当前 \(String(format: "%.2g", currentRate))x") {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button {
                            Haptics.selection()
                            setRate(rate); pokeChrome()
                        } label: {
                            HStack {
                                Text("\(rate, specifier: "%.2g")x").foregroundStyle(Theme.text)
                                Spacer()
                                if rate == currentRate {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                    }
                }
                Section("画面方向") {
                    Button {
                        Haptics.tap()
                        if !rotationLocked {
                            rotate(toLandscape: !UIDevice.current.orientation.isLandscape)
                        }
                        showPlayerSettings = false
                    } label: {
                        Label("切换横竖屏", systemImage: "rotate.right")
                            .foregroundStyle(Theme.text)
                    }
                    Button { rotationLocked.toggle() } label: {
                        HStack {
                            Label("旋转锁定", systemImage: rotationLocked ? "lock.fill" : "lock.open.fill")
                                .foregroundStyle(Theme.text)
                            Spacer()
                            if rotationLocked {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                Section("快进快退") {
                    Button { Haptics.tap(); seekBy(-seekStep); pokeChrome() } label: {
                        Label("快退 \(Int(seekStep)) 秒", systemImage: "gobackward")
                            .foregroundStyle(Theme.text)
                    }
                    Button { Haptics.tap(); seekBy(seekStep); pokeChrome() } label: {
                        Label("快进 \(Int(seekStep)) 秒", systemImage: "goforward")
                            .foregroundStyle(Theme.text)
                    }
                }
                Section("横滑快进") {
                    Picker("一屏范围", selection: $scrubFraction) {
                        Text("20%").tag(0.2)
                        Text("30%").tag(0.3)
                        Text("50%").tag(0.5)
                        Text("整片").tag(1.0)
                    }
                    .pickerStyle(.segmented)
                    Picker("封顶秒数", selection: $scrubCapSeconds) {
                        Text("300 秒").tag(300.0)
                        Text("600 秒").tag(600.0)
                        Text("900 秒").tag(900.0)
                    }
                    .pickerStyle(.segmented)
                    Picker("逐格粗细", selection: $scrubGridScale) {
                        Text("细").tag(0.5)
                        Text("标准").tag(1.0)
                        Text("粗").tag(2.0)
                    }
                    .pickerStyle(.segmented)
                    Toggle("拖动逐格震动", isOn: $scrubHapticsEnabled)
                    Toggle("原生预览图", isOn: $scrubPreviewNativeEnabled)
                    Toggle("mpv 关键帧跟手", isOn: $scrubPreviewMPVEnabled)
                    Text("改完立即对当前播放生效；4 分钟内的短片一律整片映射，不受档位与封顶影响。关掉逐格震动后拖动无震、松手确认震保留。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
                Section("跳过片头片尾") {
                    Stepper(value: $skipIntroSeconds, in: 0...600, step: 5) {
                        Text("片头跳过 \(skipIntroSeconds) 秒").foregroundStyle(Theme.text)
                    }
                    Stepper(value: $skipOutroSeconds, in: 0...600, step: 5) {
                        Text("片尾跳过 \(skipOutroSeconds) 秒").foregroundStyle(Theme.text)
                    }
                }
                Section("引擎") {
                    Button {
                        switchEngine(manual: true)
                        showPlayerSettings = false
                    } label: {
                        Label(isMPV ? "当前 FFmpeg 引擎 · 切换到原生引擎"
                                    : "当前原生引擎 · 切换到 FFmpeg 引擎",
                              systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(Theme.text)
                    }
                    Picker("画面适配", selection: $videoGravity) {
                        Text("适应屏幕").tag("aspect")
                        Text("填充屏幕").tag("fill")
                    }
                    .foregroundStyle(Theme.text)
                }
                Section("画质（HLS 多码率）") {
                    ForEach([("auto", "自动"), ("1080", "最高 1080p"), ("720", "最高 720p"), ("480", "最高 480p")], id: \.0) { option in
                        Button {
                            Haptics.selection()
                            hlsQuality = option.0
                            applyHLSQuality()
                        } label: {
                            HStack {
                                Text(option.1).foregroundStyle(Theme.text)
                                Spacer()
                                if hlsQuality == option.0 {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                    }
                }
                Section("弹幕") {
                    Toggle("弹幕", isOn: danmakuToggle)
                    if danmakuEnabled || danmakuForced {
                        Button {
                            showPlayerSettings = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showDanmakuPicker = true }
                        } label: {
                            Label("加载弹幕文件（XML / JSON）", systemImage: "doc.badge.plus")
                                .foregroundStyle(Theme.text)
                        }
                        if !danmakuStore.items.isEmpty {
                            Button(role: .destructive) {
                                danmakuStore.clear()
                            } label: {
                                Label("清除弹幕（当前 \(danmakuStore.items.count) 条）", systemImage: "trash")
                            }
                        }
                        if danmakuLoader != nil {
                            Text("模块弹幕已接通：同包弹幕模块自动匹配，关掉上方开关可隐藏。")
                                .font(.caption).foregroundStyle(Theme.textDim)
                        }
                        Text(danmakuAPITemplate.isEmpty
                             ? "在线弹幕：在「设置 → 播放」里填弹幕接口模板（含 {title} 和 {ep} 占位符）后自动匹配。"
                             : "在线弹幕接口已配置，每集自动拉取。")
                            .font(.caption).foregroundStyle(Theme.textDim)
                    }
                }
                Section("外挂字幕") {
                    // v2.28 (guide 资源与字幕章 + R3 加料): module
                    // subtitles sit above online search — priority
                    // is module > OpenSubtitles; a tap loads that
                    // track (headers included), replacing the
                    // current external subtitle.
                    if !availableModuleSubtitles.isEmpty {
                        Text("模块自带字幕（优先于在线搜索）")
                            .font(.caption).foregroundStyle(Theme.textDim)
                        ForEach(availableModuleSubtitles, id: \.url) { track in
                            Button {
                                showPlayerSettings = false
                                Task { await loadModuleSubtitle(track) }
                            } label: {
                                HStack {
                                    Text(track.displayName).foregroundStyle(Theme.text)
                                    Spacer()
                                    if externalSubName == "模块字幕 · \(track.displayName)" {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                        }
                    }
                    Button {
                        showPlayerSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSubPicker = true }
                    } label: {
                        Label("加载字幕文件（srt / vtt / ass）", systemImage: "doc.badge.plus")
                            .foregroundStyle(Theme.text)
                    }
                    Button {
                        showPlayerSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSubSearch = true }
                    } label: {
                        Label("在线搜索字幕（OpenSubtitles）", systemImage: "magnifyingglass")
                            .foregroundStyle(Theme.text)
                    }
                    if !externalCues.isEmpty {
                        Button(role: .destructive) {
                            externalCues = []
                            externalSubName = ""
                        } label: {
                            Label("清除外挂字幕（\(externalSubName)）", systemImage: "trash")
                        }
                    }
                    Button {
                        showPlayerSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showSubPicker2 = true }
                    } label: {
                        Label("加载副字幕文件（双字幕）", systemImage: "doc.badge.plus")
                            .foregroundStyle(Theme.text)
                    }
                    if !externalCues2.isEmpty {
                        Button(role: .destructive) {
                            externalCues2 = []
                            externalSubName2 = ""
                        } label: {
                            Label("清除副字幕（\(externalSubName2)）", systemImage: "trash")
                        }
                    }
                }
                Section("睡眠定时") {
                    ForEach([0, 15, 30, 60], id: \.self) { minutes in
                        Button {
                            sleepAtEpisodeEnd = false
                            sleepDeadline = minutes == 0 ? nil : Date().addingTimeInterval(Double(minutes) * 60)
                            showToast(minutes == 0 ? "睡眠定时已关" : "\(minutes) 分钟后自动暂停")
                        } label: {
                            HStack {
                                Text(minutes == 0 ? "关" : "\(minutes) 分钟").foregroundStyle(Theme.text)
                                Spacer()
                                if minutes == 0, sleepDeadline == nil, !sleepAtEpisodeEnd {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                    }
                    Button {
                        sleepDeadline = nil
                        sleepAtEpisodeEnd = true
                        showToast("播完本集后暂停")
                    } label: {
                        HStack {
                            Text("播完本集").foregroundStyle(Theme.text)
                            Spacer()
                            if sleepAtEpisodeEnd {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
                Section("按钮与功能") {
                    Toggle("播放统计浮层", isOn: $showStats)
                    Toggle("竖屏上下滑切集", isOn: $swipeEpisodesPortrait)
                    Toggle("网速显示", isOn: $showSpeedPill)
                    Toggle("分辨率显示", isOn: $showResolutionPill)
                    Toggle("画中画按钮", isOn: $showPiPButton)
                    Toggle("投屏按钮", isOn: $showAirPlayButton)
                    Toggle("选集按钮", isOn: $showEpisodeButton)
                    Toggle("长按倍速", isOn: $longPressBoostEnabled)
                    Toggle("自动播放下一集", isOn: $autoNextEnabled)
                    Toggle("当前时间显示", isOn: $showClock)
                    Toggle("截图按钮", isOn: $showScreenshotButton)
                    Toggle("画面适配按钮", isOn: $showGravityButton)
                    Toggle("画质按钮", isOn: $showQualityButton)
                    Toggle("倍速按钮", isOn: $showRateButton)
                    Toggle("切集按钮", isOn: $showEpisodeSwitch)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AmbientBackground(imageURL: nil))
            .navigationTitle("播放设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showPlayerSettings = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    // MARK: transport plumbing

    private var currentRate: Double { isMPV ? mpv.speed : Double(native.rate) }

    /// v2.69: no haptic in here — both play/pause buttons fire
    /// medium() at the call site, and the auto-pause callers
    /// must stay silent; the old embedded tap() buzzed twice
    /// on every tap and once on every automatic pause.
    private func togglePlay() { isMPV ? mpv.togglePlay() : native.toggle() }

    /// v2.66: 睡眠定时停播后释放后台音频会话——只暂停不释放时，
    /// 控制中心仍挂着本 App 的播放卡、其他 App 的音频也被一直
    /// 压住。原生引擎且未开画中画时才停用（.notifyOthersOnDeactivation
    /// 让别的音频恢复）；mpv 自管音频会话、画中画期间播放器归
    /// 画中画窗口所有，动会话会断续播，故不动。
    private func releaseAudioSessionForSleepTimer() {
        guard !isMPV, !native.isPiPActive else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// P4 音频中断恢复（来电 / 闹钟 / Siri 打断时系统暂停音频会话）：
    /// 中断开始记下当时是否在播；中断结束且系统建议恢复（shouldResume）
    /// 时，若中断前在播就续播。只对原生引擎续播；mpv 引擎仅记录
    /// 状态（mpv 核心自己管暂停 / 恢复，App 侧不替它按播放）。
    private func handleAudioInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
        case .ended:
            defer { wasPlayingBeforeInterruption = false }
            guard let rawOptions = info[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume),
                  wasPlayingBeforeInterruption, !isMPV else { return }
            native.toggle()
        @unknown default:
            break
        }
    }
    private func seek(to seconds: Double, tolerant: Bool = false) {
        if isMPV { mpv.seek(to: seconds) } else { native.seek(to: seconds, tolerant: tolerant) }
    }
    /// v2.69: same as togglePlay — haptic lives at the gesture
    /// (double-tap zones and the settings-sheet buttons each
    /// fire their own tap()); the old embedded tap() doubled
    /// with the sheet buttons.
    private func seekBy(_ delta: Double) { isMPV ? mpv.seekRelative(delta) : native.seekRelative(delta) }
    /// P1 (v1.62): playback speed survives episode changes and
    /// player reopens — the chosen rate is stored in UserDefaults
    /// under this key. Both engines restore it when a fresh core /
    /// item starts (NativePlayer.load, MPVController.start); the
    /// long-press 2x boost deliberately does NOT persist.
    static let savedRateKey = "player.rate"

    private func setRate(_ rate: Double, persist: Bool = true) {
        Haptics.selection()
        if persist { UserDefaults.standard.set(rate, forKey: Self.savedRateKey) }
        if isMPV { mpv.setSpeed(rate) } else { native.setRate(Float(rate)) }
    }

    /// Bottom-right capsule's rate slot: cycle the standard
    /// ladder, toast the landing rate.
    private func cycleRate() {
        let order = [1.0, 1.25, 1.5, 2.0, 0.5]
        let idx = order.firstIndex { abs($0 - currentRate) < 0.01 } ?? 0
        let next = order[(idx + 1) % order.count]
        setRate(next)
        // NOTE: `\(x, specifier:)` only compiles inside a
        // Text/LocalizedStringKey literal — in a plain String it
        // fails with "incorrect argument label (have '_:specifier:',
        // expected '_:default:')" (broke CI #113/#114). Use
        // String(format:) here.
        showToast("倍速 \(String(format: "%.2g", next))x")
    }

    /// Top-right capsule's first slot: 画面适配 ↔ 画面填充，
    /// applied live on both engines (mpv panscan property,
    /// AVPlayerLayer videoGravity via updateUIView).
    private func toggleGravity() {
        let fill = videoGravity != "fill"
        videoGravity = fill ? "fill" : "aspect"
        if isMPV { mpv.setFill(fill) }
        showToast(fill ? "画面填充" : "画面适应")
    }

    /// Engine switch that keeps the playhead: the fresh engine
    /// layer lands on pendingStart (mpv via its start option, the
    /// native engine via applyPendingStartIfNeeded).
    private func switchEngine(manual: Bool) {
        let targetMPV = !isMPV
        pendingStart = currentTime
        didSkipIntro = true
        engineOverride = targetMPV
        if manual {
            recoveryStep = 0
            showToast(targetMPV ? "已切换到 FFmpeg 引擎" : "已切换到原生引擎")
        }
        pokeChrome()
    }

    /// Single choke point for auto-advance: both engines' onEnded
    /// callbacks and the outro skip land here, so the 播放设置
    /// auto-next switch gates all of them. Off = stay at the end.
    private func advanceToNext() {
        if sleepAtEpisodeEnd {
            sleepAtEpisodeEnd = false
            if isPlaying { togglePlay() }
            releaseAudioSessionForSleepTimer()
            showToast("睡眠定时：本集播完，已暂停")
            return
        }
        guard autoNextOverride ?? autoNextEnabled, index < episodes.count - 1 else { return }
        goToEpisode(index + 1)
    }

    /// Manual episode stepping — deliberately NOT gated by the
    /// autoNext setting (that one only governs hands-free advance
    /// when an episode ends).
    private func prevEpisode() {
        if index > 0 { goToEpisode(index - 1) } else { showToast("已经是第一集") }
    }

    /// v2.43 直播时移：按「现在 − 30 分钟 → 现在」展开回看
    /// 模板拼出回看地址，切过去播。模板拼不出来（无占位符）
    /// 时给中文原因、不切台。重复点按按新的「现在」重算。
    private func enterTimeshift() {
        guard let template = catchupTemplate, !template.isEmpty else {
            showToast("该频道不支持回看")
            return
        }
        let end = Date()
        let start = end.addingTimeInterval(-30 * 60)
        // v2.56: 时移路径也验回看范围（节目单路径 v2.43 已验，
        // 时移此前无此校验）：30 分钟前已出 catchup-days 起点
        // 时不切台，给中文原因。
        if let days = catchupDays,
           let earliest = TVBoxConfig.CatchupTemplate.earliestDate(days: days, now: end),
           start < earliest {
            showToast("30 分钟前已超出该频道回看范围（仅保留 \(days) 天）")
            return
        }
        guard let url = TVBoxConfig.CatchupTemplate.buildURL(
            template: template, channelURL: catchupBaseURL ?? current.url,
            start: start, end: end) else {
            showToast("回看地址拼不出来：该频道回看模板缺少起止时间占位符")
            return
        }
        Haptics.selection()
        timeshiftURL = url
        timeshiftStart = start
        pendingStart = nil
        recoveryStep = 0
        showToast("正在回看 30 分钟前（\(Self.clockFormatter.string(from: start))）")
    }

    /// v2.43 回到实时直播流。
    private func exitTimeshift() {
        Haptics.selection()
        timeshiftURL = nil
        timeshiftStart = nil
        pendingStart = nil
        showToast("已回到直播")
    }

    private func nextEpisode() {
        if index < episodes.count - 1 { goToEpisode(index + 1) } else { showToast("已经是最后一集") }
    }

    /// Jump to an episode of the current line, resolving its play
    /// URL first when this line's episodes are raw spider ids.
    /// Without a resolver the raw URL plays as-is (CMS behaviour,
    /// unchanged). A failed resolve keeps the current episode.
    private func goToEpisode(_ target: Int) {
        Haptics.selection()
        // v2.43: 切集回到实时流（时移只属于当前这一集）。
        timeshiftURL = nil
        timeshiftStart = nil
        guard episodes.indices.contains(target), target != index else { return }
        guard episodeResolver != nil, resolved[target] == nil else {
            // v2.73: 快捷路径分两种——无解析器（原生 URL 直播，
            // 不是预解析）与已解析；只有后者且该集在
            // prefetchedEpisodes 里时才算一次预解析命中。
            if episodeResolver != nil, prefetchedEpisodes.contains(target) {
                prefetchedEpisodes.remove(target)
                Diagnostics.recordPrefetchHit()
            }
            index = target
            notifyEpisodeChange()
            return
        }
        resolvingEpisode = true
        pokeChrome()
        let resolveStarted = Date()
        Task {
            let result = await episodeResolver?(activeLine, target) ?? .failed("没有可用的解析通道")
            Diagnostics.recordResolve(started: resolveStarted, ok: result.isOK)
            resolvingEpisode = false
            switch result {
            case .ok(let url, let header):
                resolved[target] = (url, header)
                index = target
                notifyEpisodeChange()
            case .failed(let reason):
                showToast(reason)
                Diagnostics.log("播放", "集解析失败 · \(title) 第\(target + 1)集：\(reason)")
            }
        }
    }

    /// Switch play line mid-playback (播放设置 → 播放线路）: the
    /// same episode index is resolved on the new line first, then
    /// playback continues at the current position.
    private func switchLine(_ target: Int) {
        Haptics.selection()
        // v2.43: 换线回到实时流（时移只属于当前这条线）。
        timeshiftURL = nil
        timeshiftStart = nil
        guard lineEpisodes.indices.contains(target), target != activeLine else { return }
        let targetEpisodes = lineEpisodes[target]
        guard !targetEpisodes.isEmpty else { showToast("这条线路没有集数"); return }
        let targetIndex = min(index, targetEpisodes.count - 1)
        let keepPosition = currentTime
        resolvingEpisode = true
        let resolveStarted = Date()
        Task {
            var hit: (url: String, header: [String: String])?
            if let episodeResolver {
                switch await episodeResolver(target, targetIndex) {
                case .ok(let url, let header):
                    Diagnostics.recordResolve(started: resolveStarted, ok: true)
                    hit = (url, header)
                case .failed(let reason):
                    Diagnostics.recordResolve(started: resolveStarted, ok: false)
                    if failoverInFlight {
                        Diagnostics.recordFailover(reason: classifyFailure(lastFailureMessage ?? reason), success: false)
                        failoverInFlight = false
                        // v2.53: the new line failed to resolve
                        // (Jar cold-start timeouts land here most)
                        // — keep walking the remaining lines
                        // instead of dying on the toast;
                        // failoverToNextLine returns false once
                        // every line has been tried.
                        resolvingEpisode = false
                        if failoverToNextLine() { return }
                    }
                    resolvingEpisode = false
                    showToast(reason)
                    return
                }
            }
            resolvingEpisode = false
            activeLine = target
            episodes = targetEpisodes
            resolved = hit.map { [targetIndex: $0] } ?? [:]
            // v2.73: 换线后旧线路的预解析结果全部作废，命中
            // 集合同步清空，否则切回旧集号会把旧线结果误算
            // 成新线的预解析命中。
            prefetchedEpisodes.removeAll()
            pendingStart = keepPosition > 5 ? keepPosition : nil
            index = targetIndex
            notifyEpisodeChange()
            if failoverInFlight {
                // No resolver = raw-URL lines, the switch itself
                // is the success; with a resolver, success means
                // the new line resolved to a play URL.
                Diagnostics.recordFailover(reason: classifyFailure(lastFailureMessage ?? ""), success: episodeResolver == nil || hit != nil)
                failoverInFlight = false
            }
            showToast("已切换到 \(lineNames.indices.contains(target) ? lineNames[target] : "线路 \(target + 1)")")
        }
    }

    private func notifyEpisodeChange() {
        // P5: new episode → allow its own 70% prefetch to fire once.
        prefetchTriggeredForEpisode = nil
        // v2.17: a stale failure/retry flag must not leak into the
        // new episode (same index number, different episode).
        prefetchFailedForEpisode = nil
        prefetchRetryUsedForEpisode = nil
        externalCues = []
        externalSubName = ""
        externalCues2 = []
        externalSubName2 = ""
        loadDanmakuForCurrentEpisode()
        refreshModuleSubtitles()
        guard let hit = resolved[index] else { return }
        onEpisodeChange?(activeLine, index, hit.url, hit.header)
    }

    /// Module subtitles for the current episode (v2.28, guide
    /// 资源与字幕章): the opening episode reuses the tracks the
    /// detail page already resolved (no second loadSubtitle
    /// call); later episodes ask the loader. The list feeds the
    /// subtitle menu, and the isDefault track (else the first)
    /// auto-loads when nothing else is showing — a module track
    /// outranks an online search, never a file the user picked
    /// (notifyEpisodeChange clears cues on episode switches, so
    /// a fresh episode re-arms the default).
    private func refreshModuleSubtitles() {
        let idx = index
        Task {
            let tracks: [FWDSubtitle]
            if idx == initialIndex, moduleSubtitleLoadedFor == nil {
                tracks = initialSubtitles
            } else if let loader = subtitleLoader {
                tracks = await loader(idx)
            } else {
                tracks = []
            }
            await MainActor.run {
                availableModuleSubtitles = tracks
                moduleSubtitleLoadedFor = idx
                if externalCues.isEmpty,
                   let def = tracks.first(where: \.isDefault) ?? tracks.first {
                    Task { await loadModuleSubtitle(def) }
                }
            }
        }
    }

    /// Download one module subtitle track (its customHeaders
    /// ride along, like playback headers) and show it as the
    /// main external subtitle.
    private func loadModuleSubtitle(_ track: FWDSubtitle) async {
        guard let url = URL(string: track.url) else {
            await MainActor.run { showToast("模块字幕地址无效") }
            return
        }
        var request = URLRequest(url: url)
        for (k, v) in track.customHeaders { request.setValue(v, forHTTPHeaderField: k) }
        guard let (data, _) = try? await URLSession.shared.data(for: request) else {
            await MainActor.run { showToast("模块字幕下载失败：\(track.displayName)") }
            return
        }
        let fileName = url.lastPathComponent.isEmpty ? track.displayName : url.lastPathComponent
        let cues = SubtitleParser.parse(data: data, fileName: fileName)
        await MainActor.run {
            if cues.isEmpty {
                showToast("模块字幕没解析出内容：\(track.displayName)")
            } else {
                externalCues = cues
                externalSubName = "模块字幕 · \(track.displayName)"
                showToast("字幕已加载：\(track.displayName)")
            }
        }
    }

    /// Pre-resolve the NEXT episode in the background once the
    /// current one is playing, so stepping/auto-advance lands
    /// instantly instead of spinning through a spider round trip.
    private func prefetchNext() {
        let target = index + 1
        guard let episodeResolver, episodes.indices.contains(target),
              resolved[target] == nil, !prefetching.contains(target) else { return }
        prefetching.insert(target)
        let line = activeLine
        let resolveStarted = Date()
        Task {
            let result = await episodeResolver(line, target)
            // v2.73: 预解析走自己的台账，不再调 recordResolve——
            // 后台蜘蛛往返不属于起播解析，混进去会拉高「解析
            // 平均」；命中/失败由台账在诊断卡里单独可见。
            Diagnostics.recordPrefetchAttempt(
                ms: Int(Date().timeIntervalSince(resolveStarted) * 1000), ok: result.isOK)
            if case .ok(let url, let header) = result {
                if activeLine == line {
                    resolved[target] = (url, header)
                    prefetchedEpisodes.insert(target)
                }
            } else if activeLine == line, index + 1 == target {
                // v2.17: remember the miss (with a diagnostic line
                // so the hit rate is observable) — the progress
                // handler re-arms one retry later in the episode.
                prefetchFailedForEpisode = index
                Diagnostics.log("播放", "下集预解析失败 · \(title) 第\(target + 1)集，进度到阈值+15% 时重试一次")
            }
            prefetching.remove(target)
        }
    }

    /// Auto-fetch danmaku for the current episode. A module
    /// danmaku loader (v1.61, Forward danmu modules) wins when it
    /// returns data; otherwise fall back to the user's API
    /// template ({title} / {ep} placeholders, bilibili-style XML
    /// or JSON array responses both parse).
    private func loadDanmakuForCurrentEpisode() {
        guard danmakuEnabled || danmakuForced else {
            danmakuStore.clear()
            return
        }
        if let loader = danmakuLoader {
            let idx = index
            let store = danmakuStore
            Task {
                if let data = await loader(idx), !data.isEmpty {
                    await MainActor.run { store.load(data: data) }
                } else {
                    loadDanmakuFromTemplate()
                }
            }
            return
        }
        loadDanmakuFromTemplate()
    }

    private func loadDanmakuFromTemplate() {
        guard !danmakuAPITemplate.isEmpty else {
            danmakuStore.clear()
            return
        }
        let urlText = danmakuAPITemplate
            .replacingOccurrences(of: "{title}", with: title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? title)
            .replacingOccurrences(of: "{ep}", with: String(index + 1))
        guard let url = URL(string: urlText) else { return }
        let store = danmakuStore
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            store.load(data: data)
        }
    }

    /// Failure ladder, driven by both engines' failure callbacks:
    /// rebuild the same engine once, then switch engines (keeping
    /// the playhead), then give up and surface the error. Progress
    /// past a few seconds resets the ladder (see the currentTime
    /// change handler), so a stream that dies an hour in gets the
    /// full treatment again.
    private func handlePlaybackFailure(_ message: String) {
        if let last = lastFailureAt, Date.now.timeIntervalSince(last) < 3 { return }
        lastFailureAt = .now
        lastFailureMessage = message
        Diagnostics.log("播放", "\(isMPV ? "mpv" : "原生") · \(title) \(current.name)：\(message)")
        switch recoveryStep {
        case 0:
            recoveryStep = 1
            showToast("播放出错，正在自动重试…")
            reloadCurrentEngine()
        case 1:
            recoveryStep = 2
            showToast("正在切换引擎重试…")
            switchEngine(manual: false)
        default:
            // One more rung (v1.40): if this line is hopeless, hop
            // to another play line of the same title automatically
            // instead of dying on the error toast.
            if failoverToNextLine() {
                recoveryStep = 1
            } else {
                // v2.21: the ladder is exhausted — this is a real
                // failure, not a retry, so it gets the error buzz.
                // v2.66: the raw engine message is English for mpv
                // (file-error) — show the classified Chinese cause
                // and how many lines were tried instead.
                Haptics.error()
                showToast("播放失败：\(classifyFailure(message))（已试 \(triedLines.count) 条线路）")
            }
        }
    }

    /// Try the title's other play lines in order, skipping ones
    /// already tried during this failure streak.
    private func failoverToNextLine() -> Bool {
        triedLines.insert(activeLine)
        guard let next = lineEpisodes.indices.first(where: {
            $0 != activeLine && !triedLines.contains($0) && !lineEpisodes[$0].isEmpty
        }) else { return false }
        triedLines.insert(next)
        Diagnostics.log("播放", "自动换线 · \(title)：线路 \(activeLine + 1) → \(next + 1)")
        showToast("这条线路播不了，自动切换线路…")
        failoverInFlight = true
        switchLine(next)
        return true
    }

    /// v2.31: bucket a failure message for the failover ledger —
    /// the watchdog's "加载超时" stays its own bucket so a
    /// stall-driven failover is never misread as a decode error.
    /// v2.53: mpv file-error and AVPlayer localizedDescription
    /// arrive in English, so match English keywords too — before
    /// this every engine-side failure landed in "引擎报错" no
    /// matter the cause.
    private func classifyFailure(_ message: String) -> String {
        let lower = message.lowercased()
        if message.contains("超时") || lower.contains("timed out") || lower.contains("timeout") { return "加载超时" }
        if message.contains("网络") || message.contains("连接") || message.contains("断开")
            || lower.contains("connection") || lower.contains("network") || lower.contains("refused")
            || lower.contains("unreachable") || lower.contains("reset by peer") { return "网络" }
        if message.contains("解码") || message.contains("格式") || message.contains("不支持")
            || lower.contains("decode") || lower.contains("unsupported") || lower.contains("invalid data") { return "解码" }
        return "引擎报错"
    }

    private func reloadCurrentEngine() {
        guard let url = URL(string: current.url) else { return }
        if isMPV {
            mpv.reload(url: url, header: header, startAt: currentTime)
        } else {
            // The native engine has no start option; pendingStart
            // lands it back at the playhead once duration reports.
            pendingStart = currentTime
            native.reload(url: url, header: header)
        }
    }

    private func rotate(toLandscape: Bool) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let prefs = UIWindowScene.GeometryPreferences.iOS(
            interfaceOrientations: toLandscape ? .landscapeRight : .portrait)
        scene.requestGeometryUpdate(prefs)
        UIViewController.attemptRotationToDeviceOrientation()
        pokeChrome()
    }

    /// R11 (v1.98): the mpv Metal screenshot polls for the file
    /// mpv writes; awaiting it (instead of blocking the main
    /// thread in the old sync snapshot) keeps the player chrome
    /// responsive while the file lands.
    private func saveSnapshot() {
        if isMPV {
            Task { @MainActor in
                finishSnapshot(await mpv.snapshot().map { UIImage(cgImage: $0) })
            }
        } else {
            // v2.46: 原生截图已改异步（见 NativeController.snapshot），
            // 不再在主线程同步解码。
            Task { @MainActor in
                finishSnapshot(await native.snapshot())
            }
        }
    }

    private func finishSnapshot(_ image: UIImage?) {
        if let image {
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            showToast("截图已存相册")
        } else {
            showToast("截图失败")
        }
        pokeChrome()
    }

    /// v2.42: how far one full-width horizontal swipe travels.
    /// Short videos (≤ 4 min) always keep the full mapping; the
    /// 整片档 also restores it. Otherwise the fraction of the
    /// runtime applies, capped at the user's cap seconds.
    private func scrubSpan(for duration: Double) -> Double {
        guard duration > 240 else { return duration }
        if scrubFraction >= 1 { return duration }
        return min(duration * scrubFraction, scrubCapSeconds)
    }

    /// v2.38: a light selection tick every time the scrub target
    /// crosses a step boundary — the user asked for feedback
    /// "every little bit" while fast-forwarding. The step scales
    /// with runtime (2–10s) so a long film doesn't buzz non-stop.
    private func scrubTickIfNeeded() {
        // v2.42: off means no drag ticks at all; the release
        // confirmation tick in endDrag still fires.
        guard scrubHapticsEnabled else { return }
        let step = min(max(duration / 150, 2), 10) * scrubGridScale
        let bucket = Int(scrubTarget / step)
        if bucket != lastScrubTickBucket {
            lastScrubTickBucket = bucket
            Haptics.selection()
        }
    }

    /// One scrub move, two preview strategies (v2.38): the native
    /// engine renders the target frame into the scrub card; mpv
    /// can't cheaply render arbitrary frames, so it follows the
    /// finger with throttled keyframe seeks and the picture itself
    /// is the preview. The release seek stays frame-exact.
    private func scrubMoved(to seconds: Double) {
        if isMPV {
            // v2.42: weak devices can switch the live follow off;
            // the scrub card then only shows time, no picture.
            guard scrubPreviewMPVEnabled else { return }
            let now = Date()
            guard now.timeIntervalSince(lastFollowAt) > 0.2 else { return }
            lastFollowAt = now
            mpv.seekKeyframe(to: seconds)
        } else {
            // v2.42: native preview card off → no frame fetch.
            guard scrubPreviewNativeEnabled else { return }
            requestPreview(at: seconds)
        }
    }

    /// Seek-preview frames come from the native engine's generator
    /// (m3u8/mp4 — the bulk of playback).
    private func requestPreview(at seconds: Double) {
        guard !isMPV else { return }
        guard abs(seconds - lastPreviewTarget) > 0.8 else { return }
        lastPreviewTarget = seconds
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            let image = await native.previewImage(at: seconds)
            if !Task.isCancelled, let image { previewImage = image }
        }
    }

    private func clearPreview() {
        previewTask?.cancel()
        previewImage = nil
        lastPreviewTarget = -10
    }

    private func showSeekToast(delta: Double) {
        let target = min(max(currentTime + delta, 0),
                         duration > 0 ? duration : .greatestFiniteMagnitude)
        showToast((delta >= 0 ? "快进至 " : "快退至 ") + timeLabel(target))
    }

    // MARK: history / resume

    /// Engine switches and same-engine rebuilds land here: once
    /// the fresh item reports a duration, jump back to where the
    /// previous engine left off.
    private func applyPendingStartIfNeeded() {
        guard let target = pendingStart, duration > 0 else { return }
        pendingStart = nil
        if target > 5 {
            seek(to: target, tolerant: true)
            showToast("已从 " + timeLabel(target) + " 继续播放")
        }
    }

    private func applyResumeIfNeeded() {
        guard !didResume, resumeAt > 5, duration > 0 else { return }
        didResume = true
        seek(to: resumeAt, tolerant: true)
        showToast("已续播至 " + timeLabel(resumeAt))
    }

    /// 跳片头：每集一次，时长已知后执行；有续播位置时以续播为准。
    private func applyIntroSkipIfNeeded() {
        let intro = Double(skipIntroSeconds)
        guard intro > 0, !didSkipIntro, duration > intro + 30 else { return }
        didSkipIntro = true
        if resumeAt > 5 { return }
        seek(to: intro)
        showToast("已跳过片头 " + timeLabel(intro))
    }

    /// 跳片尾：剩余时长进入片尾窗口且有下一集时自动切集。
    private func checkOutroSkip() {
        let outro = Double(skipOutroSeconds)
        guard outro > 0, duration > 0, index < episodes.count - 1 else { return }
        let remaining = duration - currentTime
        if remaining > 0, remaining <= outro { advanceToNext() }
    }

    private func saveProgress(accumulate: Bool = true) {
        guard let historyID else { return }
        HistoryStore.shared.updatePosition(
            id: historyID, position: currentTime, duration: duration,
            playing: isPlaying, accumulate: accumulate)
    }

    private func saveProgressLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { break }
            saveProgress()
            watchdogTick()
            batteryLevel = UIDevice.current.batteryLevel
            if let sleepDeadline, Date() >= sleepDeadline {
                self.sleepDeadline = nil
                if isPlaying { togglePlay() }
                releaseAudioSessionForSleepTimer()
                showToast("睡眠定时到，已暂停")
            }
        }
    }

    /// Stall watchdog: some failures never raise an error — the
    /// engine just sits in "buffering" forever (AVPlayer does this
    /// with proxied range fetchers and encodes it cannot decode:
    /// no failure event, an eternal spinner). Buffering with zero
    /// playhead progress is treated as a failure and enters the
    /// same recovery ladder (rebuild, then switch engine), which
    /// is what gets those titles playing. v2.05: the threshold is
    /// tiered — the first stall of a streak trips after 15 s
    /// (3 ticks) instead of 25 s, so a dead link stops wasting
    /// the user's time sooner; once the ladder is already
    /// mid-recovery the bar goes back to 25 s (5 ticks) so a
    /// slow-but-alive stream isn't killed twice.
    private func watchdogTick() {
        let nearEnd = duration > 0 && currentTime >= duration - 1
        if isBuffering, !nearEnd {
            if currentTime == lastWatchTime {
                stallTicks += 1
            } else {
                stallTicks = 0
            }
            let stallThreshold = recoveryStep == 0 ? 3 : 5
            if stallTicks >= stallThreshold {
                stallTicks = 0
                handlePlaybackFailure("加载超时")
            }
        } else {
            stallTicks = 0
        }
        lastWatchTime = currentTime
    }

    private func showToast(_ text: String) {
        toastGeneration += 1
        let gen = toastGeneration
        withAnimation(Theme.animChrome) { toast = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if gen == toastGeneration { withAnimation(Theme.animChrome) { toast = nil } }
        }
    }

    private func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let s = Int(seconds)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func scheduleChromeHide() {
        chromeGeneration += 1
        let gen = chromeGeneration
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if gen == chromeGeneration { withAnimation(Theme.animChrome) { showChrome = false } }
        }
    }

    private func pokeChrome() {
        showChrome = true
        scheduleChromeHide()
    }
}

// MARK: - Glass chrome styling

/// One glass language for every player control: thin material, a
/// hairline white stroke and a soft shadow. Buttons keep 44pt tap
/// targets; the modifier only dresses the container.
private struct GlassCapsuleStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.glassStroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }
}

private struct GlassCircleStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Theme.glassStroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }
}

private extension View {
    func playerGlassCapsule() -> some View { modifier(GlassCapsuleStyle()) }
    func playerGlassCircle() -> some View { modifier(GlassCircleStyle()) }
}

// MARK: - Native engine controller

final class NativeController: NSObject, ObservableObject {
    let player = AVPlayer()
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1.0
    @Published var isBuffering = false
    /// Download rate from the item's access log, bytes/sec.
    @Published var netSpeedBytes: Double = 0
    /// "1920×1080 · H.265" once the current item reports its video
    /// size; empty until then (spec pill hides itself).
    @Published var specText: String = ""
    @Published var isPiPActive = false
    private var pipController: AVPictureInPictureController?
    /// Observed bitrate for the stats overlay (v1.40).
    @Published var bitrateText = ""
    /// F3 (v1.53): stats/speed sampling follows the overlay and
    /// speed-pill toggles — PlayerView sets these from
    /// player.showStats / player.showSpeed. When both are off,
    /// sampleSpeed() skips the access-log enumeration entirely.
    var statsSamplingEnabled = false
    var speedSamplingEnabled = true

    /// Cap HLS variant selection (player.hlsQuality): maximum
    /// resolution + peak bitrate on the current item.
    func applyQualityCap(_ mode: String) {
        guard let item = player.currentItem else { return }
        switch mode {
        case "1080":
            item.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
            item.preferredPeakBitRate = 8_000_000
        case "720":
            item.preferredMaximumResolution = CGSize(width: 1280, height: 720)
            item.preferredPeakBitRate = 4_500_000
        case "480":
            item.preferredMaximumResolution = CGSize(width: 854, height: 480)
            item.preferredPeakBitRate = 1_800_000
        default:
            item.preferredMaximumResolution = .zero
            item.preferredPeakBitRate = 0
        }
    }

    /// Refresh the observed-bitrate stat from the access log.
    func refreshBitrateStat() {
        guard let event = player.currentItem?.accessLog()?.events.last,
              event.observedBitrate > 0 else { return }
        let mbps = event.observedBitrate / 1_000_000
        let text = mbps >= 1
            ? String(format: "%.1f Mbps", mbps)
            : String(format: "%.0f Kbps", event.observedBitrate / 1_000)
        if text != bitrateText { bitrateText = text }
    }

    // MARK: tracks （音轨 / 字幕，via media selection groups)

    @Published var audioTracks: [PlayerTrack] = []
    @Published var subTracks: [PlayerTrack] = []
    @Published var currentAudioID = -1
    @Published var currentSubID = -1
    private var audibleGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?

    /// Called when an item is ready and again after selection:
    /// the groups only exist once the asset has loaded its
    /// characteristics, so this runs from the item observers.
    func refreshTracks() {
        guard let item = player.currentItem else { return }
        let asset = item.asset
        var audios: [PlayerTrack] = []
        var subs: [PlayerTrack] = []
        var curA = -1
        var curS = -1
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            audibleGroup = group
            let selected = item.selectedMediaOption(in: group)
            for (i, option) in group.options.enumerated() {
                let isSel = option == selected
                audios.append(PlayerTrack(id: i, label: option.displayName, selected: isSel))
                if isSel { curA = i }
            }
        }
        if let group = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            legibleGroup = group
            let selected = item.selectedMediaOption(in: group)
            for (i, option) in group.options.enumerated() {
                let isSel = option == selected
                subs.append(PlayerTrack(id: i, label: option.displayName, selected: isSel))
                if isSel { curS = i }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if audios != self.audioTracks { self.audioTracks = audios }
            if subs != self.subTracks { self.subTracks = subs }
            self.currentAudioID = curA
            self.currentSubID = curS
        }
    }

    func selectAudio(_ id: Int) {
        guard let item = player.currentItem, let group = audibleGroup,
              group.options.indices.contains(id) else { return }
        item.select(group.options[id], in: group)
        currentAudioID = id
        refreshTracks()
    }

    func selectSub(_ id: Int) {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if id < 0 {
            item.select(nil, in: group)
            currentSubID = -1
        } else if group.options.indices.contains(id) {
            item.select(group.options[id], in: group)
            currentSubID = id
        }
        refreshTracks()
    }

    /// Playback failure / natural end, wired by PlayerView (which
    /// owns recovery: retry, then engine switch, then surface).
    var onFailure: ((String) -> Void)?
    var onEnded: (() -> Void)?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservers: [NSObjectProtocol] = []

    private func detachItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        for token in itemObservers { NotificationCenter.default.removeObserver(token) }
        itemObservers = []
    }

    private func attachItemObservers(_ item: AVPlayerItem) {
        detachItemObservers()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .readyToPlay {
                self?.refreshTracks()
                self?.applyQualityCap(
                    UserDefaults.standard.string(forKey: "player.hlsQuality") ?? "auto")
                return
            }
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "原生引擎播放失败"
            DispatchQueue.main.async { self?.onFailure?(message) }
        }
        let center = NotificationCenter.default
        itemObservers.append(center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self?.onFailure?(error?.localizedDescription ?? "原生引擎播放失败")
        })
        itemObservers.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            self?.onEnded?()
        })
    }

    /// Wire PiP to the rendering layer. Called again with a fresh
    /// layer when the episode (and thus the view) changes.
    func setupPiP(layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        if pipController?.playerLayer === layer { return }
        guard let controller = AVPictureInPictureController(playerLayer: layer) else { return }
        controller.delegate = self
        pipController = controller
    }

    func togglePiP() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
        else { pip.startPictureInPicture() }
    }
    private var timeObserver: Any?
    private var loadedURL: URL?
    private var lastIsLive = false
    private var lastBytes: Int64 = 0
    private var lastBytesAt: Date?

    /// Force a fresh item for the same URL (failure recovery) —
    /// load() alone would short-circuit and just replay the corpse.
    func reload(url: URL, header: [String: String]) {
        loadedURL = nil
        load(url: url, header: header, isLive: lastIsLive)
    }

    /// P1 (v1.62): re-apply the user's saved playback rate on
    /// every (re)load — a fresh AVPlayerItem resets the effective
    /// rate to 1x (play() uses defaultRate), so without this the
    /// speed chosen last episode is silently lost on every episode
    /// change, engine switch and recovery reload. defaultRate is
    /// set too so pause → play resumes at the saved rate.
    private func applySavedRate() {
        let saved = UserDefaults.standard.object(forKey: PlayerView.savedRateKey) as? Double ?? 1.0
        guard saved > 0.25, saved <= 4.0 else { return }
        rate = Float(saved)
        player.defaultRate = Float(saved)
        // Unconditional: load() always calls play() first, and
        // AVPlayer holds the rate until the fresh item is ready.
        // (Gating on .playing here would miss — the status flips
        // to .playing asynchronously after play().)
        player.rate = Float(saved)
    }

    func load(url: URL, header: [String: String], isLive: Bool = false) {
        specText = ""
        lastIsLive = isLive
        // F3: re-attach the progress observer after a teardown —
        // load() runs on every re-appear, so a dismissed player
        // that comes back resumes ticking.
        ensureTimeObserver()
        if loadedURL == url, player.currentItem != nil {
            player.play()
            applySavedRate()
            return
        }
        loadedURL = url
        currentTime = 0
        duration = 0
        // Literal key: the AVURLAssetHTTPHeaderFieldsKey constant is not
        // exposed in the iOS 26 SDK's Swift interface.
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": header,
            // Skip the precise-duration/timing scan (same literal-
            // key style as above): streams start as soon as they
            // can and the exact duration firms up while playing.
            "AVURLAssetPreferPreciseDurationAndTimingKey": false,
        ])
        let item = AVPlayerItem(asset: asset)
        // P3 buffer audit (v1.72), native side — checked line by
        // line, kept as-is unless noted:
        //  • preferredForwardBufferDuration: VOD 60s (above the
        //    30s target), live 0 so the stream stays at the live
        //    edge — both correct, unchanged.
        //  • startsOnFirstEligibleVariant = true (fast first
        //    frame) + precise-duration scan off — correct.
        //  • automaticallyWaitsToMinimizeStalling: default true,
        //    correct as-is, not set explicitly.
        //  • quality cap via preferredMaximumResolution /
        //    preferredPeakBitRate (applyQualityCap) — correct.
        //  • FIXED here: live items did not fetch while paused
        //    (canUseNetworkResourcesForLiveStreamingWhilePaused
        //    defaults false), so a resume re-buffered from cold.
        //  • v2.05 fast start: VOD opens with a 10s forward
        //    buffer so the first frame lands sooner (less to fill
        //    before play starts); once playback is running past
        //    1s the observer below grows it back to 60s for the
        //    same stall resistance as before.
        item.preferredForwardBufferDuration = isLive ? 0 : 10
        if isLive { item.canUseNetworkResourcesForLiveStreamingWhilePaused = true }
        // Adaptive HLS opens on the lowest eligible variant and
        // ramps up, instead of probing bandwidth at full rate
        // before the first frame.
        item.startsOnFirstEligibleVariant = true
        attachItemObservers(item)
        player.replaceCurrentItem(with: item)
        player.play()
        applySavedRate()
    }

    /// (Re)attach the 0.25s progress observer; no-op when one is
    /// already registered.
    private func ensureTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.currentTime = time.seconds.isFinite ? time.seconds : 0
            if let d = self.player.currentItem?.duration.seconds, d.isFinite {
                self.duration = d
                if self.specText.isEmpty, let item = self.player.currentItem {
                    let size = item.presentationSize
                    if size.width > 0 {
                        var text = "\(Int(size.width))×\(Int(size.height))"
                        Task { @MainActor in
                            if let track = try? await item.asset.loadTracks(withMediaType: .video).first,
                               let descs = try? await track.load(.formatDescriptions),
                               let desc = descs.first {
                                let codec = PlayerView.codecName(CMFormatDescriptionGetMediaSubType(desc))
                                if !codec.isEmpty { self.specText = text + " · " + codec }
                            }
                        }
                        self.specText = text
                    }
                }
            }
            self.isPlaying = self.player.timeControlStatus == .playing
            self.isBuffering = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            // v2.05 fast start, second half: once the playhead is
            // moving, grow the forward buffer back to the full 60s
            // (live stays 0). Checked here, not in load(), because
            // the item only honours the change once it is playing.
            if !self.lastIsLive, self.currentTime > 1,
               let item = self.player.currentItem,
               item.preferredForwardBufferDuration < 60 {
                item.preferredForwardBufferDuration = 60
            }
            self.sampleSpeed()
        }
    }

    /// Download rate from cumulative access-log bytes, sampled on a
    /// ~1 s cadence and lightly smoothed so the readout doesn't jitter.
    private func sampleSpeed() {
        // F3: the access log only feeds the speed pill
        // (netSpeedBytes) and the stats overlay (bitrateText) —
        // skip the enumeration entirely when neither is on screen.
        guard statsSamplingEnabled || speedSamplingEnabled else { return }
        guard let events = player.currentItem?.accessLog()?.events, !events.isEmpty else { return }
        let total = events.reduce(Int64(0)) { $0 + max($1.numberOfBytesTransferred, 0) }
        let now = Date()
        if let lastAt = lastBytesAt {
            let dt = now.timeIntervalSince(lastAt)
            if dt >= 1.0 {
                if speedSamplingEnabled {
                    let rate = Double(max(total - lastBytes, 0)) / dt
                    netSpeedBytes = netSpeedBytes == 0 ? rate : netSpeedBytes * 0.5 + rate * 0.5
                }
                if statsSamplingEnabled { refreshBitrateStat() }
                lastBytes = total
                lastBytesAt = now
            }
        } else {
            lastBytes = total
            lastBytesAt = now
        }
    }

    func pause() { player.pause() }

    /// F3: invalidate the polling timer when the player goes away.
    /// The periodic time observer only feeds on-screen state, so
    /// it is always removed; with PiP active the player itself
    /// keeps running, so playback is left alone.
    func teardown() {
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        if !isPiPActive { player.pause() }
    }

    func toggle() {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            player.rate = rate
        }
        isPlaying = player.timeControlStatus == .playing
    }

    func seek(to seconds: Double, tolerant: Bool = false) {
        // Frame-exact seeks make HLS wait for keyframe alignment;
        // resume / engine-switch landings use a tolerance window
        // and arrive noticeably faster.
        let tolerance = tolerant
            ? CMTime(seconds: 5, preferredTimescale: 600) : .zero
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    func seekRelative(_ delta: Double) {
        seek(to: max(0, currentTime + delta), tolerant: true)
    }

    func setRate(_ value: Float) {
        rate = value
        // P1 (v1.62): keep defaultRate in step so pause → play
        // (toggle() → play()) resumes at the chosen speed instead
        // of dropping back to 1x.
        player.defaultRate = value
        if player.timeControlStatus == .playing { player.rate = value }
    }

    /// Frame at an arbitrary position, for the seek-preview bubble.
    /// Async generator API with a tolerant window so HLS doesn't have
    /// to land the exact frame.
    func previewImage(at seconds: Double) async -> UIImage? {
        guard let item = player.currentItem else { return nil }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        let time = CMTime(seconds: max(seconds, 0), preferredTimescale: 600)
        guard let result = try? await generator.image(at: time) else { return nil }
        return UIImage(cgImage: result.image)
    }

    /// v2.46: async — the old sync copyCGImage decoded the
    /// frame on the calling thread, and saveSnapshot calls this
    /// from the main thread (screenshot button), so a 720p
    /// decode stalled the player chrome. The async generator
    /// API does the decode off the main thread, like
    /// previewImage above.
    func snapshot() async -> UIImage? {
        guard let item = player.currentItem else { return nil }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 720)
        guard let result = try? await generator.image(at: player.currentTime()) else { return nil }
        return UIImage(cgImage: result.image)
    }
}

// MARK: - AVPlayerLayer host

private final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    /// R8 (v1.85): optional cast — same reasoning as
    /// MPVMetalUIView.metalLayer; a missing layer just means the
    /// player never attaches instead of a crash.
    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
}

private struct AVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var onLayer: ((AVPlayerLayer) -> Void)?

    /// 画面适配 from the shared setting: fill crops to the
    /// screen, aspect letterboxes. Read at make AND update time
    /// so the player's top-bar toggle lands live.
    private static var gravity: AVLayerVideoGravity {
        UserDefaults.standard.string(forKey: "videoGravity") == "fill"
            ? .resizeAspectFill : .resizeAspect
    }

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.backgroundColor = .black
        if let layer = view.playerLayer {
            layer.player = player
            layer.videoGravity = Self.gravity
            onLayer?(layer)
        }
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if let layer = uiView.playerLayer {
            layer.player = player
            layer.videoGravity = Self.gravity
        }
    }
}

private struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.backgroundColor = .clear
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Seek bar (thin track, big knob — reference layout)

private struct SeekBar: View {
    let value: Double
    let duration: Double
    var preview: UIImage?
    var onDrag: ((Double) -> Void)?
    var onCommit: (Double) -> Void
    @State private var dragFraction: Double?
    @State private var lastTickBucket: Int?

    private var fraction: Double {
        if let dragFraction { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(max(value / duration, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25)).frame(height: 3)
                Capsule().fill(Color.white).frame(width: geo.size.width * fraction, height: 3)
                Circle().fill(Color.white)
                    .frame(width: 14, height: 14)
                    .offset(x: geo.size.width * fraction - 7)
                if dragFraction != nil {
                    bubble(width: geo.size.width)
                }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let f = min(max(drag.location.x / geo.size.width, 0), 1)
                        dragFraction = f
                        if duration > 0 {
                            let seconds = f * duration
                            onDrag?(seconds)
                            // v2.38: same step ticks as the
                            // full-screen scrub. v2.42: honours the
                            // same 横滑快进 switches (off = silent,
                            // grid scale 细/标准/粗).
                            let defaults = UserDefaults.standard
                            let ticksOn = defaults.object(forKey: "player.scrubHaptics") as? Bool ?? true
                            guard ticksOn else { return }
                            let gridScale = defaults.object(forKey: "player.scrubGridScale") as? Double ?? 1.0
                            let step = min(max(duration / 150, 2), 10) * gridScale
                            let bucket = Int(seconds / step)
                            if bucket != lastTickBucket {
                                lastTickBucket = bucket
                                Haptics.selection()
                            }
                        }
                    }
                    .onEnded { drag in
                        let f = min(max(drag.location.x / geo.size.width, 0), 1)
                        dragFraction = nil
                        lastTickBucket = nil
                        if duration > 0 { onCommit(f * duration) }
                    }
            )
        }
        .frame(height: 20)
    }

    /// Floating preview while scrubbing the bar: target frame (native
    /// engine) + the exact landing time, clamped inside the bar.
    private func bubble(width: CGFloat) -> some View {
        let bubbleWidth: CGFloat = 128
        let x = min(max(width * fraction - bubbleWidth / 2, 0), max(width - bubbleWidth, 0))
        return VStack(spacing: 5) {
            if let preview {
                Image(uiImage: preview)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(width: bubbleWidth, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.smallRadius))
            }
            Text(timeText(fraction * duration))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.text)
        }
        .padding(6)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: Theme.smallRadius))
        .offset(x: x, y: -96)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let s = Int(seconds)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - System volume bridge

/// iOS has no public volume setter; the supported route is driving the
/// slider inside an MPVolumeView kept in the view hierarchy.
private enum VolumeControl {
    static var view: MPVolumeView?

    static func current() -> Double {
        Double(AVAudioSession.sharedInstance().outputVolume)
    }

    static func set(_ value: Double) {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first
        else { return }
        slider.value = Float(value)
        slider.sendActions(for: .valueChanged)
    }
}

private struct VolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.clipsToBounds = true
        VolumeControl.view = view
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

extension NativeController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        isPiPActive = true
    }
    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        isPiPActive = false
    }
}

/// In-player skip settings: same AppStorage keys as 设置 → 播放，
/// so values stay in sync. 片尾 reads the value on every tick
/// (applies immediately); 片头 applies from the next episode (or
/// when the playhead is dragged back before the intro end).
private struct SkipSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("skipIntroSeconds") private var skipIntroSeconds = 0
    @AppStorage("skipOutroSeconds") private var skipOutroSeconds = 0

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                SkipSecondsEditor(title: "片头跳过", seconds: $skipIntroSeconds)
                SkipSecondsEditor(title: "片尾跳过", seconds: $skipOutroSeconds)
                Text("滑杆精确到 1 秒。片尾设置即时生效；片头设置从下一集起生效。")
                    .font(.footnote).foregroundStyle(Theme.textDim)
                Spacer()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AmbientBackground(imageURL: nil))
            .navigationTitle("跳过片头片尾")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.foregroundStyle(Theme.text)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
