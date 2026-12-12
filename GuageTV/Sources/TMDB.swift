import Foundation

/// Optional TMDB enrichment (设置 → TMDB 增强）: the user's own API
/// key and base address, results cached on device. It gives the
/// home hero what the feeds themselves lack — a real backdrop, a
/// synopsis, and a TMDB score next to the feed's own score.
enum TMDBClient {
    struct Info: Codable {
        var backdrop: String = ""
        var overview: String = ""
        var score: String = ""
        /// TMDB identity of the matched title (v1.41), powering
        /// the cast row and similar titles on the detail page.
        /// Old cached entries lack these keys, fail to decode,
        /// and simply refetch once — self-healing.
        var tmdbID: Int = 0
        var mediaType: String = ""
        /// v2.97: which source the score came from — "TMDB",
        /// or "豆瓣" when the keyless Douban fallback filled
        /// it (see doubanLookup). Old cached entries lack the
        /// key, fail to decode, and refetch once.
        var scoreSource: String = "TMDB"
    }

    struct CastMember: Identifiable {
        var id: Int
        var name: String
        var character: String
        var profile: String   // w185 URL, "" when none
    }

    static func credits(for info: Info) async -> [CastMember] {
        guard isOn, info.tmdbID > 0, !info.mediaType.isEmpty else { return [] }
        var comps = URLComponents(string: base + "/3/\(info.mediaType)/\(info.tmdbID)/credits")
        comps?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: "zh-CN"),
        ]
        guard let url = comps?.url,
              let root = await getJSON(url),
              let cast = root["cast"] as? [[String: Any]] else { return [] }
        return cast.prefix(15).compactMap { person in
            guard let pid = (person["id"] as? NSNumber)?.intValue,
                  let name = person["name"] as? String, !name.isEmpty else { return nil }
            let path = person["profile_path"] as? String ?? ""
            return CastMember(
                id: pid, name: name,
                character: (person["character"] as? String) ?? "",
                profile: imageURL(path, size: "w185"))
        }
    }

    static func similar(for info: Info) async -> [TMDBTitle] {
        guard info.tmdbID > 0, !info.mediaType.isEmpty else { return [] }
        return await fetchTitles("/3/\(info.mediaType)/\(info.tmdbID)/similar",
                                 forcedType: info.mediaType)
    }

    static var isOn: Bool {
        UserDefaults.standard.bool(forKey: "tmdb.enabled")
            && !(UserDefaults.standard.string(forKey: "tmdb.key") ?? "").isEmpty
    }

    private static var base: String {
        let raw = (UserDefaults.standard.string(forKey: "tmdb.base") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return raw.isEmpty ? "https://api.themoviedb.org" : raw
    }

    /// Image host matching the configured API base (v1.75):
    /// an official base keeps image.tmdb.org; a custom base
    /// ending in /tmdb (the user's JarProxy forward) maps to its
    /// sibling /tmdbimg forward, so posters work on the same
    /// no-ladder route as the data.
    static var imageBase: String {
        let b = base
        if b.hasSuffix("/tmdb") {
            return String(b.dropLast(5)) + "/tmdbimg/t/p"
        }
        return "https://image.tmdb.org/t/p"
    }

    static func imageURL(_ path: String, size: String) -> String {
        path.isEmpty ? "" : "\(imageBase)/\(size)" + path
    }

    /// The user's own JarProxy TMDB forward — the no-ladder
    /// route behind the settings preset, also used as an
    /// automatic fallback when the configured route does not
    /// answer (v1.76).
    static let forwardBase = "https://jarproxy.onrender.com/tmdb"

    /// GET a JSON object through the configured base; when that
    /// route does not answer and is not already the forward,
    /// retry once through the forward.
    /// v2.85: both legs now carry an explicit timeout instead of
    /// URLSession's 60 s default — a hanging configured base
    /// (themoviedb.org SYN-blackholed on some networks) used to
    /// hold every Discover list for a full minute before the
    /// forward was even tried. Primary 12 s matches the module
    /// side (tmdbResponse, same two-level chain); the forward
    /// leg gets 30 s because a cold Render instance needs ~15 s
    /// to wake. A non-JSON body (e.g. a challenge page) still
    /// falls through to the forward, as before.
    static func getJSON(_ url: URL) async -> [String: Any]? {
        if let data = await fetchData(url, timeout: 12),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return root
        }
        let text = url.absoluteString
        if !text.hasPrefix(forwardBase), text.hasPrefix(base),
           let altURL = URL(string: forwardBase + text.dropFirst(base.count)),
           let data = await fetchData(altURL, timeout: 30),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return root
        }
        return nil
    }

    /// One GET with an explicit request timeout (nil = no answer
    /// within budget, not a transport error worth surfacing).
    private static func fetchData(_ url: URL, timeout: TimeInterval) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return data
    }

    private static var apiKey: String {
        (UserDefaults.standard.string(forKey: "tmdb.key") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let cacheKey = "tmdb.cache.v1"
    /// v2.30: the lookup cache used to grow without bound — one
    /// more UserDefaults blob rewritten whole on every new
    /// title, and loaded at every app launch. Cap it at 200
    /// titles; on overflow drop the oldest 50 keys (dictionary
    /// order is only an approximation of age, but the bound —
    /// not the exact victim — is what matters here).
    private static let cacheMaxEntries = 200

    /// Discover-cache file size, for the cache-management page.
    static func discoverCacheFileSize() -> Int64 {
        (try? discoverCacheURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            .map(Int64.init) ?? 0
    }

    /// Drop the Discover cache file (cache-management page).
    static func clearDiscoverCache() {
        try? FileManager.default.removeItem(at: discoverCacheURL)
    }

    private static func cached(name: String, year: String) -> Info? {
        guard let map = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String],
              let raw = map[name + "|" + year],
              let data = raw.data(using: .utf8),
              let info = try? JSONDecoder().decode(Info.self, from: data) else { return nil }
        return info
    }

    static func lookup(name: String, year: String) async -> Info? {
        if let hit = cached(name: name, year: year) { return hit }
        var info = await tmdbLookup(name: name, year: year)
        // v2.97 Douban fallback (learned from CupO-X's keyless
        // Rexxar pipeline, rewritten): when TMDB is off, does
        // not answer, or leaves the backdrop/score/overview
        // empty, Douban's mobile API fills the gaps — no key
        // needed, domestic route, Chinese synopsis and the
        // Douban score users actually recognise.
        if info == nil || info!.backdrop.isEmpty
            || info!.score.isEmpty || info!.overview.isEmpty {
            if let douban = await doubanLookup(name: name, year: year) {
                if var merged = info {
                    if merged.backdrop.isEmpty { merged.backdrop = douban.backdrop }
                    if merged.overview.isEmpty { merged.overview = douban.overview }
                    if merged.score.isEmpty {
                        merged.score = douban.score
                        merged.scoreSource = douban.scoreSource
                    }
                    info = merged
                } else {
                    info = douban
                }
            }
        }
        guard let info else { return nil }
        // Cache even a partial hit so a title is only searched once.
        var map = (UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String]) ?? [:]
        if let encoded = try? JSONEncoder().encode(info),
           let raw = String(data: encoded, encoding: .utf8) {
            if map.count >= cacheMaxEntries {
                for key in map.keys.prefix(50) { map.removeValue(forKey: key) }
            }
            map[name + "|" + year] = raw
            UserDefaults.standard.set(map, forKey: cacheKey)
        }
        return info
    }

    private static func tmdbLookup(name: String, year: String) async -> Info? {
        guard isOn else { return nil }
        var comps = URLComponents(string: base + "/3/search/multi")
        comps?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: "zh-CN"),
            URLQueryItem(name: "query", value: name),
        ]
        guard let url = comps?.url,
              let root = await getJSON(url),
              let results = root["results"] as? [[String: Any]] else { return nil }
        let candidates = results.filter {
            ["movie", "tv"].contains($0["media_type"] as? String ?? "")
        }
        guard !candidates.isEmpty else { return nil }
        func dateOf(_ r: [String: Any]) -> String {
            (r["release_date"] as? String) ?? (r["first_air_date"] as? String) ?? ""
        }
        let picked = (!year.isEmpty ? candidates.first { dateOf($0).hasPrefix(year) } : nil)
            ?? candidates[0]
        let backdropPath = picked["backdrop_path"] as? String ?? ""
        let vote = picked["vote_average"] as? Double ?? 0
        return Info(
            backdrop: imageURL(backdropPath, size: "w780"),
            overview: picked["overview"] as? String ?? "",
            score: vote > 0 ? String(format: "%.1f", vote) : "",
            tmdbID: (picked["id"] as? NSNumber)?.intValue ?? 0,
            mediaType: (picked["media_type"] as? String) ?? "")
    }

    // MARK: Douban keyless fallback (v2.97)

    /// One GET against Douban's mobile Rexxar API. It answers
    /// without a key but wants a mobile identity and a Douban
    /// Referer (verified 2026-12-13: search/detail/photos all
    /// 200; the legacy subject_suggest endpoint 403s, unused).
    private static func doubanJSON(_ path: String) async -> [String: Any]? {
        guard let url = URL(string: "https://m.douban.com/rexxar/api/v2" + path)
        else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("https://m.douban.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 "
                + "Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Search Douban by title, then pull the detail (score,
    /// synopsis) and the best landscape still (backdrop).
    /// Books and doulists in the mixed search results are
    /// filtered out by target_type; an exact-title or
    /// same-year subject wins over mere relevance order.
    private static func doubanLookup(name: String, year: String) async -> Info? {
        let query = name.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? name
        guard let root = await doubanJSON(
                "/search/weixin?q=\(query)&start=0&count=5"),
              let items = root["items"] as? [[String: Any]]
        else { return nil }
        let subjects: [(kind: String, target: [String: Any])] = items.compactMap {
            guard let kind = $0["target_type"] as? String,
                  kind == "movie" || kind == "tv",
                  let target = $0["target"] as? [String: Any],
                  target["id"] != nil else { return nil }
            return (kind, target)
        }
        guard !subjects.isEmpty else { return nil }
        func titleOf(_ t: [String: Any]) -> String { t["title"] as? String ?? "" }
        func yearOf(_ t: [String: Any]) -> String {
            (t["year"] as? String) ?? (t["year"] as? NSNumber).map { "\($0.intValue)" } ?? ""
        }
        let picked = subjects.first { titleOf($0.target) == name }
            ?? (!year.isEmpty ? subjects.first { yearOf($0.target) == year } : nil)
            ?? subjects[0]
        let doubanID = (picked.target["id"] as? String)
            ?? (picked.target["id"] as? NSNumber).map { "\($0.intValue)" } ?? ""
        guard !doubanID.isEmpty else { return nil }

        var score = ""
        if let rating = picked.target["rating"] as? [String: Any],
           let value = (rating["value"] as? NSNumber)?.doubleValue, value > 0 {
            score = String(format: "%.1f", value)
        }
        var overview = ""
        if let detail = await doubanJSON("/\(picked.kind)/\(doubanID)") {
            if let intro = detail["intro"] as? String {
                overview = intro
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            if score.isEmpty,
               let rating = detail["rating"] as? [String: Any],
               let value = (rating["value"] as? NSNumber)?.doubleValue, value > 0 {
                score = String(format: "%.1f", value)
            }
        }
        var backdrop = ""
        if let photosRoot = await doubanJSON(
                "/\(picked.kind)/\(doubanID)/photos?type=S&start=0&count=6"),
           let photos = photosRoot["photos"] as? [[String: Any]] {
            backdrop = bestLandscapeStill(photos)
        }
        guard !backdrop.isEmpty || !score.isEmpty || !overview.isEmpty
        else { return nil }
        return Info(backdrop: backdrop, overview: overview, score: score,
                    scoreSource: "豆瓣")
    }

    /// Widest true-landscape still (ratio 1.3–2.6) from a
    /// Douban photos list; portrait posters never qualify —
    /// a stretched 2:3 cover as hero art looks broken.
    private static func bestLandscapeStill(_ photos: [[String: Any]]) -> String {
        var bestURL = ""
        var bestWidth = 0
        for photo in photos {
            guard let image = photo["image"] as? [String: Any],
                  let large = (image["large"] as? [String: Any])
                      ?? (image["normal"] as? [String: Any]),
                  let url = large["url"] as? String, !url.isEmpty,
                  let width = (large["width"] as? NSNumber)?.intValue,
                  let height = (large["height"] as? NSNumber)?.intValue,
                  height > 0, width > height else { continue }
            let ratio = Double(width) / Double(height)
            guard ratio >= 1.3, ratio <= 2.6, width > bestWidth else { continue }
            bestWidth = width
            bestURL = url
        }
        return bestURL
    }

    // MARK: Discover catalogue lists

    /// One TMDB catalogue title, for the Discover page's hero and
    /// poster rows. Tapping one never plays from TMDB (it has no
    /// streams) — it hands the title to the cross-line search.
    struct TMDBTitle: Identifiable, Codable {
        var id: Int
        var mediaType: String   // "movie" | "tv"
        var title: String
        var poster: String      // w500 URL, "" when TMDB has none
        var backdrop: String    // w780 URL, "" when TMDB has none
        var score: String
        var year: String
        var overview: String
        var genres: [String] = []
    }

    /// TMDB genre id → zh-CN name (the API's own wording), covering
    /// the movie and TV tables. Static because the ids are stable
    /// and a /genre/list round-trip per row would be pure latency.
    private static let genreNames: [Int: String] = [
        28: "动作", 12: "冒险", 16: "动画", 35: "喜剧", 80: "犯罪",
        99: "纪录片", 18: "剧情", 10751: "家庭", 14: "奇幻", 36: "历史",
        27: "恐怖", 10402: "音乐", 9648: "悬疑", 10749: "爱情",
        878: "科幻", 10770: "电视电影", 53: "惊悚", 10752: "战争",
        37: "西部", 10759: "动作冒险", 10762: "儿童", 10763: "新闻",
        10764: "真人秀", 10765: "科幻与奇幻", 10766: "肥皂剧",
        10767: "脱口秀", 10768: "战争与政治",
    ]

    private static func fetchTitles(_ path: String, forcedType: String?) async -> [TMDBTitle] {
        await fetchTitlesOptional(path, forcedType: forcedType) ?? []
    }

    /// v2.45: the nil-able twin of fetchTitles — nil means the
    /// fetch itself failed (no network / no JSON / no results
    /// key), [] means TMDB genuinely returned an empty list.
    /// Discover rows need the distinction: a failed row gets a
    /// retry button instead of silently vanishing.
    private static func fetchTitlesOptional(_ path: String, forcedType: String?) async -> [TMDBTitle]? {
        guard isOn else { return [] }
        var comps = URLComponents(string: base + path)
        comps?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: "zh-CN"),
        ]
        guard let url = comps?.url,
              let root = await getJSON(url),
              let results = root["results"] as? [[String: Any]] else { return nil }
        return results.compactMap { r in
            let type = forcedType ?? (r["media_type"] as? String ?? "")
            guard type == "movie" || type == "tv" else { return nil }
            let title = (r["title"] as? String) ?? (r["name"] as? String) ?? ""
            guard !title.isEmpty, let tmdbID = (r["id"] as? NSNumber)?.intValue else { return nil }
            let date = (r["release_date"] as? String) ?? (r["first_air_date"] as? String) ?? ""
            let posterPath = r["poster_path"] as? String ?? ""
            let backdropPath = r["backdrop_path"] as? String ?? ""
            let vote = (r["vote_average"] as? NSNumber)?.doubleValue ?? 0
            let genreIDs = (r["genre_ids"] as? [Any] ?? [])
                .compactMap { ($0 as? NSNumber)?.intValue }
            return TMDBTitle(
                id: tmdbID, mediaType: type, title: title,
                poster: imageURL(posterPath, size: "w500"),
                backdrop: imageURL(backdropPath, size: "w780"),
                score: vote > 0 ? String(format: "%.1f", vote) : "",
                year: String(date.prefix(4)),
                overview: r["overview"] as? String ?? "",
                genres: genreIDs.prefix(3).compactMap { genreNames[$0] })
        }
    }

    static func trending() async -> [TMDBTitle] {
        await fetchTitles("/3/trending/all/day", forcedType: nil)
    }

    static func trendingWeek() async -> [TMDBTitle] {
        await fetchTitles("/3/trending/all/week", forcedType: nil)
    }

    static func nowPlaying() async -> [TMDBTitle] {
        await fetchTitles("/3/movie/now_playing", forcedType: "movie")
    }

    // MARK: Title artwork (hero logos)

    /// v2.76: hero-logo URL cache, 12 h TTL (matches the
    /// Discover feed's staleness policy — a logo file change
    /// on TMDB's side used to stick for the whole process
    /// lifetime, since the URL string was cached per title id
    /// with no expiry). The Discover page's own `logos` dict
    /// is pruned on every list landing; this static cache is
    /// the only copy that could outlive a refresh.
    private static var logoCache: [String: (url: String, savedAt: TimeInterval)] = [:]
    private static let logoCacheTTL: TimeInterval = 12 * 3600
    private static let logoLock = NSLock()

    /// The title's official logo artwork (transparent PNG) for the
    /// Discover hero — Rex shows artwork, not typeset text, when a
    /// title has one. Prefers a zh logo, then en, then any language.
    /// Returns "" when the title has no logo at all.
    static func logo(for item: TMDBTitle) async -> String {
        let cacheKey = "\(item.mediaType)/\(item.id)"
        logoLock.lock()
        let hit = logoCache[cacheKey]
        logoLock.unlock()
        if let hit, Date().timeIntervalSince1970 - hit.savedAt < logoCacheTTL { return hit.url }
        guard isOn else { return "" }
        var comps = URLComponents(string: base + "/3/\(item.mediaType)/\(item.id)/images")
        comps?.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "include_image_language", value: "zh,en,null"),
        ]
        var found = ""
        // v2.85: only cache when /images actually answered — a
        // transient failure used to cache "" for the full 12 h
        // TTL, so a title kept its typeset fallback until the
        // next process launch even though the next refresh could
        // have fetched its logo. A genuine no-logo answer still
        // caches "" (same 12 h), so logo-less titles are not
        // re-fetched on every refresh.
        var fetched = false
        if let url = comps?.url,
           let root = await getJSON(url) {
            fetched = true
            if let logos = root["logos"] as? [[String: Any]], !logos.isEmpty {
                let picked = logos.first { ($0["iso_639_1"] as? String) == "zh" }
                    ?? logos.first { ($0["iso_639_1"] as? String) == "en" }
                    ?? logos[0]
                if let path = picked["file_path"] as? String, !path.isEmpty {
                    found = imageURL(path, size: "w500")
                }
            }
        }
        if fetched {
            logoLock.lock()
            logoCache[cacheKey] = (found, Date().timeIntervalSince1970)
            logoLock.unlock()
        }
        return found
    }

    static func popularMovies() async -> [TMDBTitle] {
        await fetchTitles("/3/movie/popular", forcedType: "movie")
    }

    static func popularTV() async -> [TMDBTitle] {
        await fetchTitles("/3/tv/popular", forcedType: "tv")
    }

    static func topRated() async -> [TMDBTitle] {
        await discoverList(5) ?? []
    }

    /// v2.45: one Discover list by the same key DiscoverView
    /// uses (0 trending / 1 week / 2 now playing / 3 movies /
    /// 4 shows / 5 top rated). Nil = that list's fetch failed,
    /// so the row can offer a retry; [] = genuinely empty.
    /// topRated fails only when BOTH its movie and TV calls fail
    /// — a partial list still paints.
    static func discoverList(_ key: Int) async -> [TMDBTitle]? {
        switch key {
        case 0: return await fetchTitlesOptional("/3/trending/all/day", forcedType: nil)
        case 1: return await fetchTitlesOptional("/3/trending/all/week", forcedType: nil)
        case 2: return await fetchTitlesOptional("/3/movie/now_playing", forcedType: "movie")
        case 3: return await fetchTitlesOptional("/3/movie/popular", forcedType: "movie")
        case 4: return await fetchTitlesOptional("/3/tv/popular", forcedType: "tv")
        case 5:
            let movies = await fetchTitlesOptional("/3/movie/top_rated", forcedType: "movie")
            let shows = await fetchTitlesOptional("/3/tv/top_rated", forcedType: "tv")
            guard movies != nil || shows != nil else { return nil }
            let m = movies ?? [], s = shows ?? []
            var merged: [TMDBTitle] = []
            for i in 0..<max(m.count, s.count) {
                if i < m.count { merged.append(m[i]) }
                if i < s.count { merged.append(s[i]) }
            }
            return merged
        default: return nil
        }
    }

    // MARK: Discover feed cache (v2.03)

    /// The six Discover lists, cached on disk so a cold start paints
    /// last session's rows instantly and the network refresh swaps in
    /// behind them — the page no longer waits on six TMDB round-trips
    /// before showing anything. v2.15: a stale cache still paints
    /// (a 13-hour-old feed beats a skeleton); load() always
    /// refreshes right after painting, so the age gate that used
    /// to blank the screen is gone — freshness is the refresh's
    /// job, not the cache's.
    struct DiscoverCache: Codable {
        var savedAt: TimeInterval
        var trending: [TMDBTitle]
        var week: [TMDBTitle]
        var movies: [TMDBTitle]
        var shows: [TMDBTitle]
        var top: [TMDBTitle]
        var nowPlaying: [TMDBTitle]
    }

    private static var discoverCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tmdb-discover.json")
    }

    static func loadDiscoverCache() -> DiscoverCache? {
        guard let data = try? Data(contentsOf: discoverCacheURL),
              let cache = try? JSONDecoder().decode(DiscoverCache.self, from: data),
              !cache.trending.isEmpty else { return nil }
        return cache
    }

    static func saveDiscoverCache(_ cache: DiscoverCache) {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: discoverCacheURL, options: .atomic)
    }

    /// Settings-page probe: the configuration endpoint answers 200
    /// only with a valid key.
    /// v2.85: the probe used to test only the configured base
    /// (v2.76 noted the gap and left it) — with a dead base but
    /// a live forward it reported failure while Discover itself
    /// worked through the fallback. It now follows the same
    /// two-level chain as getJSON (12 s on the configured base,
    /// 30 s on the forward) and says which leg answered, so the
    /// verdict can no longer contradict the page. The "连接成功"
    /// prefix is kept: the settings page keys its success haptic
    /// off it. A 401 (bad key) is not retried through the
    /// forward — both legs would answer 401.
    static func testConnection() async -> String {
        guard !apiKey.isEmpty else { return "先填 API 密钥" }
        var comps = URLComponents(string: base + "/3/configuration")
        comps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = comps?.url else { return "API 地址不对" }
        if let code = await statusCode(of: url, timeout: 12) {
            return code == 200 ? "连接成功，密钥可用" : "连接失败（HTTP \(code)）"
        }
        guard base != forwardBase else { return "连不上：配置地址无响应" }
        var altComps = URLComponents(string: forwardBase + "/3/configuration")
        altComps?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let altURL = altComps?.url else { return "API 地址不对" }
        if let code = await statusCode(of: altURL, timeout: 30) {
            return code == 200
                ? "连接成功（经 JarProxy 转发），密钥可用"
                : "配置地址不通，转发也失败（HTTP \(code)）"
        }
        return "配置地址与 JarProxy 转发均连不上"
    }

    /// HTTP status of one GET, nil when it does not answer in budget.
    private static func statusCode(of url: URL, timeout: TimeInterval) async -> Int? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }
}
