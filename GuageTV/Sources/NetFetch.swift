import Foundation
import UIKit
import WebKit

/// Hardened fetcher for config files and CMS endpoints.
///
/// Real-world config hosts fail in distinct ways, so fetching is tiered —
/// each tier counters a different failure class:
///  1. Plain URLSession with full browser headers + retry + http/https
///     scheme fallback (flaky hosts, header gating, first-hit drops).
///  2. URLSession that follows redirects EXCEPT http→https upgrades —
///     some CDNs 301 plain-http API clients into an HTTPS endpoint that
///     is broken, which surfaces as "network connection was lost".
///  3. A hidden WKWebView (the exact network stack Safari uses, incl. its
///     connection reuse and fallback behaviour) reading the page text.
/// CMS fetches use tiers 1–2 via `data(from:)`; config import uses
/// `dataForConfig(from:)` which runs every tier.
enum NetFetch {
    static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// The identity Android TVBox apps present (OkHttp). Many config
    /// servers sniff for exactly this: an okhttp UA receives the JSON
    /// config at the domain root, while any browser UA receives a pretty
    /// HTML portal page instead (verified live against a UA-sniffing
    /// config host, 2026-11-11: okhttp → 36 KB application/json,
    /// browser → 105 KB text/html).
    static let okhttpUA = "okhttp/4.9.3"

    static func request(for url: URL, ua: String = okhttpUA, extraHeader: [String: String] = [:]) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/json,application/xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.6", forHTTPHeaderField: "Accept-Language")
        for (k, v) in extraHeader { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    // MARK: Tier 1 — URLSession, retries + scheme fallback

    static func data(from url: URL, ua: String = okhttpUA, extraHeader: [String: String] = [:]) async throws -> Data {
        var attempts: [URL] = [url]
        if let swapped = schemeSwapped(url) { attempts.append(swapped) }
        attempts.append(url)
        // 幂等 GET 最多 2 次重试，指数退避 0.6s、1.5s；仅网络类错误重试，
        // HTTP 状态错误（badServerResponse）立即抛出，不重试、不换候选 URL。
        let backoff: [UInt64] = [600_000_000, 1_500_000_000]
        var lastError: Error = URLError(.unknown)
        for (i, candidate) in attempts.enumerated() {
            if i > 0 { try? await Task.sleep(nanoseconds: backoff[min(i - 1, backoff.count - 1)]) }
            do {
                let (data, response) = try await URLSession.shared.data(for: request(for: candidate, ua: ua, extraHeader: extraHeader))
                if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
                    throw URLError(.badServerResponse)
                }
                return data
            } catch {
                guard isRetryableNetworkError(error) else { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    /// 仅瞬时网络类错误可重试：超时、断连、无网、DNS/建连失败等。
    /// HTTP 状态错误（.badServerResponse）与解析/证书类错误不在此列。
    private static func isRetryableNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .resourceUnavailable, .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    /// Single-attempt image fetch (poster grids load dozens of these;
    /// the full retry chain would multiply failures). Many image CDNs
    /// require a Referer — the image's own origin is the usual key.
    static func imageData(from url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("image/avif,image/webp,image/png,image/jpeg,*/*", forHTTPHeaderField: "Accept")
        if let host = url.host, host.hasSuffix("doubanio.com") {
            // v2.97: Douban's image CDN 418/403s the okhttp
            // identity and its own-origin Referer; a mobile
            // Safari identity with an m.douban.com Referer is
            // what it serves (verified 2026-12-13). Needed
            // for the Douban backdrop fallback in TMDB.swift.
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 "
                + "Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            req.setValue("https://m.douban.com/", forHTTPHeaderField: "Referer")
        } else {
            req.setValue(okhttpUA, forHTTPHeaderField: "User-Agent")
            if let scheme = url.scheme, let host = url.host {
                req.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
            }
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: Full tier chain for config import

    static func dataForConfig(from url: URL) async throws -> Data {
        if let data = try? await data(from: url), !data.isEmpty { return data }
        if let data = try? await data(from: url, ua: userAgent), !data.isEmpty { return data }
        if let data = try? await dataBlockingSchemeUpgrade(from: url), !data.isEmpty { return data }
        if let data = try? await dataBlockingSchemeUpgrade(from: url, ua: userAgent), !data.isEmpty { return data }
        if let data = try? await WebFetcher.fetch(url: url), !data.isEmpty { return data }
        if let swapped = schemeSwapped(url),
           let data = try? await WebFetcher.fetch(url: swapped), !data.isEmpty { return data }
        throw URLError(.networkConnectionLost)
    }

    // MARK: Tier 2 — redirects allowed, http→https upgrades refused

    private static func dataBlockingSchemeUpgrade(from url: URL, ua: String = okhttpUA) async throws -> Data {
        let delegate = NoUpgradeRedirectDelegate()
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request(for: url, ua: ua))
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func schemeSwapped(_ url: URL) -> URL? {
        guard var comp = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if comp.scheme == "http" { comp.scheme = "https" }
        else if comp.scheme == "https" { comp.scheme = "http" }
        else { return nil }
        return comp.url
    }
}

private final class NoUpgradeRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let fromScheme = task.originalRequest?.url?.scheme
        if fromScheme == "http" && request.url?.scheme == "https" {
            completionHandler(nil)   // keep the http response instead of dying on broken https
        } else {
            completionHandler(request)
        }
    }
}

/// Tier 3 — fetch through a hidden WKWebView and read the rendered text.
/// JSON/plain-text responses appear as the document body, exactly like
/// opening the address in Safari.
@MainActor
private final class WebFetcher: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Data, Error>?
    private var timeoutTask: Task<Void, Never>?

    static func fetch(url: URL) async throws -> Data {
        let fetcher = WebFetcher()
        return try await fetcher.run(url: url)
    }

    private func run(url: URL) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            wv.customUserAgent = NetFetch.okhttpUA
            wv.navigationDelegate = self
            wv.alpha = 0.01
            self.webView = wv
            Self.keyWindow?.addSubview(wv)
            var req = URLRequest(url: url, timeoutInterval: 25)
            req.setValue(NetFetch.userAgent, forHTTPHeaderField: "User-Agent")
            wv.load(req)
            self.timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                self.finish(.failure(URLError(.timedOut)))
            }
        }
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    private func finish(_ result: Result<Data, Error>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.removeFromSuperview()
        webView = nil
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(with: result)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] value, _ in
            guard let self else { return }
            if let text = value as? String, !text.isEmpty {
                self.finish(.success(Data(text.utf8)))
            } else {
                self.finish(.failure(URLError(.cannotParseResponse)))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }
}
