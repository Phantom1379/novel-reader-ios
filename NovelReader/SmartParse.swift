import Foundation

// AI-assisted helpers (Gemini) for cases the regex heuristics cannot handle:
// ordering chapters with no recognizable numbering, and pulling an ordered
// chapter list out of a custom-link page.
enum SmartParse {
    static let model = "gemini-3.1-flash-lite"

    private static func storedKey() -> String? {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let key = obj["geminiKey"] as? String else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // True when no title carries a recognizable chapter number
    // (第N章, ch N, chuong N, 話, a leading bare number, etc.)
    static func needsAIOrder(_ list: [ChapterInfo]) -> Bool {
        guard list.count > 2 else { return false }
        let pattern = "(第\\s*[0-9０-９]+\\s*[章回节卷話])|((?:chapter|chap|ch|episode|ep)\\.?\\s*[0-9]+)|(chuong[-\\s]?[0-9]+)|([話卷][0-9０-９]+)|(^[0-9０-９]+[\\s.．:：-])"
        return !list.contains { $0.title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    // Returns the list re-ordered by Gemini, or the input list unchanged
    // when the model is unavailable or its answer does not check out.
    static func aiOrder(_ list: [ChapterInfo]) async -> [ChapterInfo] {
        guard list.count > 2, list.count <= 300, storedKey() != nil else { return list }
        let numbered = list.enumerated().map { "\($0.offset)|||\($0.element.title.prefix(120))" }.joined(separator: "\n")
        let prompt = "Below are novel chapter titles as \"index|||title\" lines. Return the correct READING order as a JSON array of the indexes (e.g. [0,2,1,3]). Prologues and forewords come first, epilogues, afterwords and extras last; a volume marker sorts before the chapters inside it. Reply ONLY with the JSON array.\n\(numbered)"
        guard let raw = try? await callGemini(prompt: prompt, system: "You output only JSON arrays of integers.") else { return list }
        guard let data = raw.data(using: .utf8) else { return list }
        let parsed = ((try? JSONSerialization.jsonObject(with: data)) as? [Int]) ?? extractIntArray(from: raw)
        guard parsed.count == list.count, Set(parsed) == Set(list.indices) else { return list }
        return parsed.map { list[$0] }
    }

    // Ask Gemini to pull the ordered chapter links out of a page reached
    // through a custom link. Returns [] when nothing trustworthy comes back.
    static func customChapters(fromHTML html: String, pageURL: String) async -> [ChapterInfo] {
        guard storedKey() != nil else { return [] }
        let anchors = html.components(separatedBy: .newlines)
            .filter { $0.lowercased().contains("<a") }
            .prefix(400)
            .joined(separator: "\n")
        guard anchors.count > 40 else { return [] }
        let prompt = "These are the anchor-tag lines of a novel page at \(pageURL). List the chapter or episode links of the novel in READING order; ignore navigation, genre, comment and site links. Reply ONLY with a JSON array of [absoluteURL, title] pairs, e.g. [[\"https://example.com/c/1\",\"Chapter 1\"]].\n\(anchors)"
        guard let raw = try? await callGemini(prompt: prompt, system: "You output only JSON arrays of [string, string] pairs.") else { return [] }
        guard let data = raw.data(using: .utf8) else { return [] }
        let pairs = ((try? JSONSerialization.jsonObject(with: data)) as? [[String]]) ?? extractPairs(from: raw)
        var out: [ChapterInfo] = []
        var seen = Set<String>()
        for pair in pairs where pair.count >= 2 {
            let u = pair[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let t = Fetcher.clean(Fetcher.stripTags(pair[1]))
            guard u.lowercased().hasPrefix("http"), !seen.contains(u), !t.isEmpty else { continue }
            seen.insert(u)
            out.append(ChapterInfo(idx: out.count, title: t, url: u))
        }
        return out.count >= 3 ? out : []
    }

    // Last-resort fetch: when a site blocks or errors on a direct request,
    // ask Gemini to open the page itself and return its readable content.
    static func fetchViaAI(_ url: String) async -> String? {
        guard let key = storedKey() else { return nil }
        let prompt = "Open this URL and return the page's full readable content exactly as it appears, preserving the original line breaks and paragraph order. Do not summarise, translate or add commentary. Reply ONLY with the content. URL: \(url)"
        guard let raw = try? await callGeminiWithPage(prompt: prompt, url: url, key: key), raw.count > 200 else { return nil }
        return raw
    }

    private static func callGeminiWithPage(prompt: String, url: String, key: String) async throws -> String {
        guard let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw SourceError.badResponse("Invalid Gemini endpoint")
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 90
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "systemInstruction": ["parts": [["text": "You return page content verbatim, no commentary."]]],
            "generationConfig": ["temperature": 0.1, "maxOutputTokens": 8192],
            "tools": [["url_context": [String: Any]()]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.badResponse("Gemini fetch failed")
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let candidates = obj?["candidates"] as? [[String: Any]] ?? []
        let content = candidates.first?["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        return parts.compactMap { $0["text"] as? String }.joined()
    }

    // Ask Gemini to pull the story text out of a page when the normal
    // extraction finds nothing readable.
    static func extractChapterText(fromHTML html: String) async -> String? {
        guard storedKey() != nil else { return nil }
        let trimmed = String(html.prefix(120000))
        let prompt = "This is the raw HTML of a web novel chapter page. Extract ONLY the chapter's story text (the prose a reader would read), in the original language, keeping paragraph breaks as blank lines. Ignore navigation, ads, comments and site chrome. If there is no story text, reply exactly NOVEL_TEXT_NOT_FOUND. HTML:\n\(trimmed)"
        guard let raw = try? await callGemini(prompt: prompt, system: "You extract story text from HTML. No commentary."), raw.count > 300 else { return nil }
        if raw.contains("NOVEL_TEXT_NOT_FOUND") { return nil }
        return raw
    }

    private static func extractIntArray(from raw: String) -> [Int] {
        guard let body = innerJSON(raw) else { return [] }
        return body.components(separatedBy: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static func extractPairs(from raw: String) -> [[String]] {
        guard let body = innerJSON(raw),
              let data = body.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String]] else { return [] }
        return arr
    }

    private static func innerJSON(_ raw: String) -> String? {
        guard let start = raw.firstIndex(of: "["), let end = raw.lastIndex(of: "]"), start < end else { return nil }
        return String(raw[raw.index(after: start)..<end])
    }

    private static func callGemini(prompt: String, system: String) async throws -> String {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw SourceError.badResponse("Invalid Gemini endpoint")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(storedKey() ?? "", forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 60
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "systemInstruction": ["parts": [["text": system]]],
            "generationConfig": ["temperature": 0.1, "maxOutputTokens": 8192]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceError.badResponse("Gemini call failed")
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let candidates = obj?["candidates"] as? [[String: Any]] ?? []
        let content = candidates.first?["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        return parts.compactMap { $0["text"] as? String }.joined()
    }
}
