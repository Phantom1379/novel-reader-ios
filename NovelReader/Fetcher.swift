import Foundation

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
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static let gb18030: String.Encoding = {
        let enc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String.Encoding(rawValue: enc)
    }()

    static func getString(_ url: String, method: String = "GET", body: [String: String]? = nil, referer: String? = nil) async throws -> String {
        var req = URLRequest(url: URL(string: url)!)
        req.timeoutInterval = 25
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = formEncode(body).data(using: .utf8)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw SourceError.badResponse("Site returned \(code)")
        }
        return decode(data)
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
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: gb18030) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: HTML helpers

    static func stripTags(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return unescape(t)
    }

    static func unescape(_ s: String) -> String {
        var t = s
        let map: [String: String] = ["&nbsp;": "\u{00A0}", "&amp;": "&", "&lt;": "<", "&gt;": ">",
                                     "&quot;": "\"",
                                     "&emsp;": "\u{2003}", "&ensp;": "\u{2002}",
                                     "&mdash;": "\u{2014}", "&hellip;": "\u{2026}", "&middot;": "\u{00B7}",
                                     "&ldquo;": "\u{201C}", "&rdquo;": "\u{201D}", "&rsquo;": "\u{2019}", "&lsquo;": "\u{2018}"]
        for (k, v) in map { t = t.replacingOccurrences(of: k, with: v) }
        // Numeric entities (&#39; and &#x27;) walked manually: the regex-replacement
        // overload that takes a closure does not exist on String.
        if let r = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in r.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let g = ns.substring(with: m.range(at: 1))
                var ch = ""
                if let v = UInt32(g.hasPrefix("x") || g.hasPrefix("X") ? String(g.dropFirst()) : g, radix: g.hasPrefix("x") || g.hasPrefix("X") ? 16 : 10),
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
        guard let m = r.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)), m.numberOfRanges > 1,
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
