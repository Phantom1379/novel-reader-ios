import Foundation

enum Translator {
    static let systemPrompt = """
    You are a professional literary translator specializing in Chinese web novels.
    Translate the Chinese text into natural, fluent English prose.
    Keep character and place names romanised consistently within the whole work (pinyin is fine).
    Keep the tone of the original (wuxia/xianxia flavour terms may stay short in pinyin when natural).
    Preserve the paragraph structure: one output paragraph per input paragraph, separated by a blank line.
    Output ONLY the translation, no notes, no preamble.
    """

    static let engine = "gemini"

    // Translate a batch of paragraphs via the Gemini API (online); returns same count (best effort).
    static func translate(paragraphs: [String], novel: Novel, settings: AppSettings,
                          progress: @escaping (Int, [String]) -> Void) async throws -> [String] {
        guard !settings.geminiKey.isEmpty else {
            throw SourceError.badResponse("No Gemini API key. Add one in Settings.")
        }
        var out = Array(repeating: "", count: paragraphs.count)
        // Batch ~5 paragraphs per request, sequential to be kind to the free tier.
        var i = 0
        while i < paragraphs.count {
            let end = min(i + 5, paragraphs.count)
            let chunk = Array(paragraphs[i..<end])
            let done = try await gemini(chunk, key: settings.geminiKey)
            for (k, p) in done.enumerated() where i + k < paragraphs.count { out[i + k] = p }
            progress(min(end, paragraphs.count), out)
            i = end
        }
        for (j, p) in out.enumerated() where p.isEmpty { out[j] = "[untranslated]" }
        return out
    }

    static func cleanOne(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Gemini REST
    private static func gemini(_ paras: [String], key: String) async throws -> [String] {
        let text = paras.joined(separator: "\n\n")
        let prompt = "Translate this Chinese novel excerpt to English.\n\n\(text)"
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=\(key)")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 60
        let body: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "systemInstruction": [["parts": [["text": systemPrompt]]]],
            "generationConfig": ["temperature": 0.3, "maxOutputTokens": 8192]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        var lastError: Error = SourceError.badResponse("Gemini call failed")
        for attempt in 0..<3 {
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw SourceError.badResponse("No response") }
                if http.statusCode == 429 || http.statusCode >= 500 {
                    throw SourceError.badResponse("Gemini busy (\(http.statusCode))")
                }
                guard (200..<300).contains(http.statusCode) else {
                    let msg = String(data: data.prefix(300), encoding: .utf8) ?? ""
                    throw SourceError.badResponse("Gemini \(http.statusCode): \(msg)")
                }
                let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let candidates = obj?["candidates"] as? [[String: Any]] ?? []
                let content = candidates.first?["content"] as? [String: Any]
                let parts = content?["parts"] as? [[String: Any]] ?? []
                let joined = parts.compactMap { $0["text"] as? String }.joined()
                var pieces = joined.components(separatedBy: "\n\n").map { cleanOne($0) }.filter { !$0.isEmpty }
                if pieces.count < paras.count {
                    // model merged paragraphs; fall back to one per line
                    pieces = joined.split(separator: "\n").map { cleanOne(String($0)) }.filter { !$0.isEmpty }
                }
                var out = pieces
                while out.count < paras.count { out.append("") }
                return Array(out.prefix(paras.count))
            } catch {
                lastError = error
                if attempt < 2 { try await Task.sleep(nanoseconds: UInt64(2_000_000_000 * (attempt + 1))) }
            }
        }
        throw lastError
    }
}
