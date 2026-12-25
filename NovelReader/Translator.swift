import Foundation

enum Translator {
    static let model = "gemini-3.1-flash-lite"
    static let engine = "gemini-3.1-flash-lite"

    static let chapterSystemPrompt = """
    You are a professional literary translator specializing in Chinese, Taiwanese, Japanese, Korean, and Vietnamese web novels (WTR-Lab style MTL).
    Translate the source text into natural, fluent English prose.
    Keep character and place names romanised consistently (pinyin is fine).
    Preserve the paragraph structure: one output paragraph per input paragraph, separated by a blank line.
    Output ONLY the translation, no notes, no preamble.
    """

    static let uiSystemPrompt = """
    Translate each numbered Chinese, Taiwanese, Japanese, Korean, or Vietnamese line (novel titles, authors, categories, short blurbs) into concise, natural English.
    Keep the exact same number of lines and keep the leading "N||| " prefix on each line.
    Output ONLY the translated lines, no commentary.
    """

    static func translate(
        paragraphs: [String],
        novel: Novel,
        key: String,
        glossary: [String: String] = [:],
        progress: @escaping (Int, [String]) -> Void
    ) async throws -> [String] {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw SourceError.badResponse("No Gemini API key. Add one in Config.")
        }
        let glossaryNote: String
        if glossary.isEmpty {
            glossaryNote = ""
        } else {
            let pairs = glossary.map { "\($0.key) => \($0.value)" }.joined(separator: "; ")
            glossaryNote = "\nUse these exact term mappings whenever they appear: \(pairs)\n"
        }

        var out = Array(repeating: "", count: paragraphs.count)
        var i = 0
        while i < paragraphs.count {
            try Task.checkCancellation()
            let end = min(i + 5, paragraphs.count)
            let chunk = Array(paragraphs[i..<end])
            let done = try await callGemini(
                prompt: "Translate this web novel excerpt to English.\(glossaryNote)\n" + chunk.joined(separator: "\n\n"),
                system: chapterSystemPrompt,
                key: trimmedKey,
                expectedCount: chunk.count
            )
            for (k, p) in done.enumerated() where i + k < paragraphs.count {
                out[i + k] = applyGlossary(p, glossary: glossary)
            }
            progress(min(end, paragraphs.count), out)
            i = end
        }
        for (j, p) in out.enumerated() where p.isEmpty { out[j] = "[untranslated]" }
        return out
    }

    static func translatePage(
        paragraphs: [String],
        key: String,
        progress: @escaping (Int, [String]) -> Void
    ) async -> [String] {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = Array(repeating: "", count: paragraphs.count)
        guard !trimmedKey.isEmpty else { return paragraphs }
        var i = 0
        while i < paragraphs.count {
            let end = min(i + 15, paragraphs.count)
            let chunk = Array(paragraphs[i..<end])
            do {
                let done = try await callGemini(
                    prompt: "Translate this web page text to English. Keep the paragraph structure: one output paragraph per input paragraph, separated by a blank line.\n" + chunk.joined(separator: "\n\n"),
                    system: chapterSystemPrompt,
                    key: trimmedKey,
                    expectedCount: chunk.count
                )
                for (k, p) in done.enumerated() where i + k < paragraphs.count { out[i + k] = p }
            } catch {
                for j in i..<end { out[j] = paragraphs[j] }
            }
            progress(min(end, paragraphs.count), out)
            i = end
        }
        for (j, p) in out.enumerated() where p.isEmpty { out[j] = paragraphs[j] }
        return out
    }

    static func applyGlossary(_ text: String, glossary: [String: String]) -> String {
        var result = text
        for (src, dst) in glossary where !src.isEmpty && !dst.isEmpty {
            result = result.replacingOccurrences(of: src, with: dst)
        }
        return result
    }

    static func translateBatch(strings: [String], key: String) async throws -> [String: String] {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, !strings.isEmpty else { return [:] }

        let numbered = strings.enumerated().map { "\($0.offset)|||\($0.element)" }.joined(separator: "\n")
        let raw = try await callGeminiRaw(
            prompt: numbered,
            system: uiSystemPrompt,
            key: trimmedKey
        )

        var map: [String: String] = [:]
        for line in raw.components(separatedBy: .newlines) {
            let parts = line.components(separatedBy: "|||")
            guard parts.count >= 2,
                  let idx = Int(parts[0].trimmingCharacters(in: .whitespaces)),
                  strings.indices.contains(idx) else { continue }
            let val = parts.dropFirst().joined(separator: "|||").trimmingCharacters(in: .whitespacesAndNewlines)
            if !val.isEmpty { map[strings[idx]] = val }
        }
        return map
    }

    private static func callGemini(
        prompt: String,
        system: String,
        key: String,
        expectedCount: Int
    ) async throws -> [String] {
        let joined = try await callGeminiRaw(prompt: prompt, system: system, key: key)
        var pieces = joined.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.count < expectedCount {
            pieces = joined.split(separator: "\n")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        while pieces.count < expectedCount { pieces.append("") }
        return Array(pieces.prefix(expectedCount))
    }

    private static func callGeminiRaw(prompt: String, system: String, key: String) async throws -> String {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw SourceError.badResponse("Invalid Gemini endpoint")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 60

        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "systemInstruction": ["parts": [["text": system]]],
            "generationConfig": ["temperature": 0.25, "maxOutputTokens": 8192]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        var lastError: Error = SourceError.badResponse("Gemini call failed")
        let waits: [UInt64] = [2_000_000_000, 5_000_000_000, 10_000_000_000, 15_000_000_000, 25_000_000_000]
        for attempt in 0..<6 {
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
                return parts.compactMap { $0["text"] as? String }.joined()
            } catch {
                lastError = error
                if attempt < 5 {
                    try await Task.sleep(nanoseconds: waits[attempt])
                }
            }
        }
        throw lastError
    }
}

@MainActor
final class UITranslator: ObservableObject {
    @Published private(set) var map: [String: String] = [:]
    @Published var isTranslating = false

    private var pending: Set<String> = []
    private var flushTask: Task<Void, Never>?

    private static var cacheURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ui_translations.json")
    }

    init() { load() }

    private func load() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let saved = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        map = saved
    }

    private func save() {
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: Self.cacheURL)
        }
    }

    func clearCache() {
        map = [:]
        pending = []
        try? FileManager.default.removeItem(at: Self.cacheURL)
    }

    func display(_ raw: String, showOriginal: Bool) -> String {
        if showOriginal { return raw }
        return map[raw] ?? raw
    }

    func enqueue(_ items: [String], apiKey: String) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        var added = false
        for s in items {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  containsCJK(trimmed),
                  map[trimmed] == nil,
                  !pending.contains(trimmed) else { continue }
            pending.insert(trimmed)
            added = true
        }
        guard added, flushTask == nil else { return }

        flushTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            await flush(apiKey: key)
        }
    }

    private func flush(apiKey: String) async {
        defer { flushTask = nil }
        guard !pending.isEmpty else { return }
        isTranslating = true

        while !pending.isEmpty {
            let batch = Array(pending.prefix(25))
            pending.subtract(batch)
            if let result = try? await Translator.translateBatch(strings: batch, key: apiKey),
               !result.isEmpty {
                for (k, v) in result { map[k] = v }
                save()
            }
        }
        isTranslating = false
    }

    private func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains {
            let v = $0.value
            return (0x4E00...0x9FFF).contains(v)   // CJK Hanzi/Kanji
                || (0x3400...0x4DBF).contains(v)   // CJK Ext A
                || (0x3040...0x30FF).contains(v)   // Japanese Hiragana & Katakana
                || (0xAC00...0xD7AF).contains(v)   // Korean Hangul Syllables
                || (0x0102...0x01B0).contains(v)   // Vietnamese Latin Extended
                || (0x1EA0...0x1EF9).contains(v)   // Vietnamese diacritics
        }
    }
}