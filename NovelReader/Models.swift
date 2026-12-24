import Foundation

struct Novel: Identifiable, Hashable, Codable {
    var source: String      // source id
    var url: String         // absolute book page URL
    var title: String
    var author: String
    var blurb: String
    var latest: String
    var id: String { source + "|" + url }
}

struct ChapterInfo: Identifiable, Hashable, Codable {
    var idx: Int
    var title: String
    var url: String
    var id: String { url }
}

struct NovelDetail {
    var novel: Novel
    var blurb: String
    var chapters: [ChapterInfo]
}

struct ChapterText {
    var title: String
    var paragraphs: [String]
}

struct LibraryEntry: Codable, Identifiable {
    var novel: Novel
    var lastChapterIdx: Int
    var lastChapterTitle: String
    var addedAt: Date
    var id: String { novel.id }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var entries: [LibraryEntry] = []

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("library.json")
    }

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let list = try? JSONDecoder().decode([LibraryEntry].self, from: data) else { return }
        entries = list
    }

    func save() {
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: Self.fileURL) }
    }

    func isBookmarked(_ novel: Novel) -> Bool { entries.contains { $0.novel.id == novel.id } }

    func toggle(_ novel: Novel) {
        if let i = entries.firstIndex(where: { $0.novel.id == novel.id }) {
            entries.remove(at: i)
        } else {
            entries.insert(LibraryEntry(novel: novel, lastChapterIdx: 0, lastChapterTitle: "", addedAt: Date()), at: 0)
        }
        save()
    }

    func entry(for novel: Novel) -> LibraryEntry? { entries.first { $0.novel.id == novel.id } }

    func recordProgress(novel: Novel, idx: Int, title: String) {
        if let i = entries.firstIndex(where: { $0.novel.id == novel.id }) {
            entries[i].lastChapterIdx = idx
            entries[i].lastChapterTitle = title
            save()
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var enginePrefersGemini: Bool = true
    @Published var geminiKey: String = ""
    @Published var fontSize: Double = 19
    @Published var showOriginal: Bool = false
    @Published var deviceModelPath: String = ""
    @Published var deviceModelName: String = ""

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("settings.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let d = try? JSONDecoder().decode([String: String].self, from: data) {
            enginePrefersGemini = d["engine"] == "gemini"
            geminiKey = d["geminiKey"] ?? ""
            fontSize = Double(d["fontSize"] ?? "19") ?? 19
            showOriginal = d["showOriginal"] == "1"
            deviceModelPath = d["modelPath"] ?? ""
            deviceModelName = d["modelName"] ?? ""
        }
    }

    func save() {
        let d: [String: String] = ["engine": enginePrefersGemini ? "gemini" : "device",
                                   "geminiKey": geminiKey,
                                   "fontSize": String(fontSize),
                                   "showOriginal": showOriginal ? "1" : "0",
                                   "modelPath": deviceModelPath,
                                   "modelName": deviceModelName]
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: Self.fileURL) }
    }

    var usesGemini: Bool { enginePrefersGemini && !geminiKey.isEmpty }
}

enum TranslationCache {
    static func key(novel: Novel, chapter: ChapterInfo, engine: String) -> String {
        let raw = novel.source + "|" + chapter.url + "|" + engine
        var h = UInt64(5381)
        for b in raw.utf8 { h = (h &* 33) ^ UInt64(b) }
        return String(format: "%016llx", h)
    }

    static func load(_ key: String) -> [String]? {
        let url = cacheDir().appendingPathComponent("\(key).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode([String].self, from: data))
    }

    static func save(_ key: String, _ paragraphs: [String]) {
        guard let data = try? JSONEncoder().encode(paragraphs) else { return }
        try? data.write(to: cacheDir().appendingPathComponent("\(key).json"))
    }

    static func cacheDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Translations", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func clearAll() {
        try? FileManager.default.removeItem(at: cacheDir())
    }
}
