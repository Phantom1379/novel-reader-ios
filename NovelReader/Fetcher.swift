import Foundation
import WebKit

enum SourceError: LocalizedError {
    case searchUnavailable
    case badResponse(String)
    var errorDescription: String? {
        switch self {
        case .searchUnavailable: return "This site has no open search. Browse its categories instead."
        case .badResponse(let m): return m
        }
    }
}

enum Fetcher {
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    // Round 8: rescue-browser plumbing. A page the user loaded and verified in the
    // in-app browser is handed back to the fetch pipeline as a one-shot override,
    // and the browser's session cookies are copied over so later requests pass.
    private static let overrideLock = NSLock()
    private static var overrideStore: [String: String] = [:]

    static func setOverrideHTML(_ html: String, for urls: [String]) {
        overrideLock.lock(); defer { overrideLock.unlock() }
        for u in urls where !u.isEmpty { overrideStore[u] = html }
    }

    static func takeOverrideHTML(for url: String) -> String? {
        overrideLock.lock(); defer { overrideLock.unlock() }
        if let html = overrideStore.removeValue(forKey: url) { return html }
        let trimmed = url.split(separator: "#", maxSplits: 1).first.map(String.init) ?? url
        if trimmed != url, let html = overrideStore.removeValue(forKey: trimmed) { return html }
        return nil
    }

    @MainActor
    static func harvestCookies(from store: WKWebsiteDataStore) async {
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        for c in cookies { HTTPCookieStorage.shared.setCookie(c) }
    }

    static let gb18030: String.Encoding = {
        let enc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String.Encoding(rawValue: enc)
    }()

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        return URLSession(configuration: config)
    }()

    static func getString(_ url: String, method: String = "GET", body: [String: String]? = nil, referer: String? = nil) async throws -> String {
        if let html = takeOverrideHTML(for: url), !html.isEmpty {
            return html
        }
        guard let parsedURL = URL(string: url) else {
            throw SourceError.badResponse("Invalid URL: \(url)")
        }

        enum Attempt {
            case ok(String), blocked, server(Int), http(Int), blank, network(String), noResponse
        }

        func attempt(_ uaString: String) async -> Attempt {
            var req = URLRequest(url: parsedURL)
            req.httpMethod = method
            req.timeoutInterval = 25
            req.setValue(uaString, forHTTPHeaderField: "User-Agent")
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            req.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
            req.setValue(referer == nil ? "none" : "same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
            req.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
            req.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
            req.setValue("?1", forHTTPHeaderField: "Sec-Fetch-User")
            if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
            if let body {
                req.httpMethod = "POST"
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = formEncode(body).data(using: .utf8)
            }
            let data: Data
            let resp: URLResponse
            do {
                (data, resp) = try await session.data(for: req)
            } catch {
                return .network(error.localizedDescription)
            }
            guard let http = resp as? HTTPURLResponse else { return .noResponse }
            let decoded = decode(data)
            if http.statusCode == 403 || isChallengePage(decoded) { return .blocked }
            if (500..<600).contains(http.statusCode) { return .server(http.statusCode) }
            guard (200..<400).contains(http.statusCode) else { return .http(http.statusCode) }
            if clean(stripTags(decoded)).count < 60 && decoded.count < 1500 { return .blank }
            return .ok(decoded)
        }

        func describe(_ a: Attempt) -> String {
            switch a {
            case .ok: return "OK"
            case .blocked: return "Blocked by site (HTTP 403 / anti-bot challenge)."
            case .server(let c): return "Site returned \(c)"
            case .http(let c): return "Site returned \(c)"
            case .blank: return "Site returned a blank page."
            case .network(let m): return "Network error: \(m)"
            case .noResponse: return "No HTTP response"
            }
        }

        var last = Attempt.noResponse
        if method == "GET" {
            var r = await attempt(ua)
            if case .server = r {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                r = await attempt(ua)
            }
            last = r
            if case .ok(let html) = r { return html }
            let d = await attempt(desktopUA)
            last = d
            if case .ok(let html) = d { return html }
            if let webHTML = try? await fetchViaWebView(parsedURL, referer: referer),
               !webHTML.isEmpty, clean(stripTags(webHTML)).count >= 40 {
                return webHTML
            }
        } else {
            let r = await attempt(ua)
            last = r
            if case .ok(let html) = r { return html }
            if case .blocked = r {
                if let webHTML = try? await fetchViaWebView(parsedURL, referer: referer),
                   !webHTML.isEmpty, clean(stripTags(webHTML)).count >= 40 {
                    return webHTML
                }
            }
        }
        if let ai = await SmartParse.fetchViaAI(url) { return ai }
        throw SourceError.badResponse(describe(last))
    }

    private static func isChallengePage(_ html: String) -> Bool {
        let lower = html.lowercased()
        return lower.contains("cf-browser-verification")
            || lower.contains("just a moment...")
            || lower.contains("ddos-guard")
            || (lower.contains("window._cf_chl_opt") && html.count < 12000)
    }

    @MainActor
    private static func fetchViaWebView(_ url: URL, referer: String?) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let loader = WebFetcher(continuation: continuation)
            loader.load(url: url, referer: referer)
        }
    }

    @MainActor
    private final class WebFetcher: NSObject, WKNavigationDelegate {
        private var webView: WKWebView?
        private var continuation: CheckedContinuation<String, Error>?
        private var finished = false

        init(continuation: CheckedContinuation<String, Error>) {
            self.continuation = continuation
            super.init()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
            wv.customUserAgent = Fetcher.ua
            wv.navigationDelegate = self
            self.webView = wv
        }

        func load(url: URL, referer: String?) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
            webView?.load(req)
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self] in
                self?.finishWithCurrentHTML()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.finishWithCurrentHTML()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(result: .failure(error))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finish(result: .failure(error))
        }

        private func finishWithCurrentHTML() {
            guard !finished, let wv = webView else { return }
            wv.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] res, _ in
                let html = res as? String ?? ""
                if html.isEmpty {
                    self?.finish(result: .failure(SourceError.badResponse("Empty WebView response")))
                } else {
                    self?.finish(result: .success(html))
                }
            }
        }

        private func finish(result: Result<String, Error>) {
            guard !finished else { return }
            finished = true
            webView?.stopLoading()
            webView = nil
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    static func formEncode(_ params: [String: String]) -> String {
        params.map { "\($0.key)=\(urlEncode($0.value))" }.joined(separator: "&")
    }

    static func urlEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func decode(_ data: Data) -> String {
        if let s = String(data: data, encoding: .utf8), !s.contains("\u{FFFD}") { return s }
        if let s = String(data: data, encoding: gb18030) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    static func stripTags(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return unescape(t)
    }

    static func unescape(_ s: String) -> String {
        var t = s
        let map: [String: String] = [
            "&nbsp;": "\u{00A0}", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&emsp;": "\u{2003}", "&ensp;": "\u{2002}",
            "&mdash;": "\u{2014}", "&hellip;": "\u{2026}", "&middot;": "\u{00B7}",
            "&ldquo;": "\u{201C}", "&rdquo;": "\u{201D}", "&rsquo;": "\u{2019}", "&lsquo;": "\u{2018}"
        ]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        if let r = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in r.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let g = ns.substring(with: m.range(at: 1))
                var ch = ""
                let isHex = g.hasPrefix("x") || g.hasPrefix("X")
                if let v = UInt32(isHex ? String(g.dropFirst()) : g, radix: isHex ? 16 : 10),
                   let sc = UnicodeScalar(v) {
                    ch = String(sc)
                }
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + ch
                last = m.range.location + m.range.length
            }
            if last > 0 {
                out += ns.substring(from: last)
                t = out
            }
        }
        return t
    }

    static func firstGroup(_ html: String, _ pattern: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        guard let m = r.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              m.numberOfRanges > 1,
              let rng = Range(m.range(at: 1), in: html) else { return nil }
        return String(html[rng])
    }

    static func matches(_ html: String, _ pattern: String) -> [(String, String)] {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        var out: [(String, String)] = []
        for m in r.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard m.numberOfRanges >= 3 else { continue }
            func g(_ i: Int) -> String { Range(m.range(at: i), in: html).map { String(html[$0]) } ?? "" }
            out.append((g(1), g(2)))
        }
        return out
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "[\u{00A0}\u{2003}\u{2002}\\t ]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
