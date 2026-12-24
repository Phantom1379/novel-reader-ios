import Foundation

struct Novel: Identifiable, Hashable, Codable {
    var source: String
    var url: String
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
    @Published var geminiKey: String = ""
    @Published var fontSize: Double = 19
    @Published var lineSpacingFactor: Double = 0.50
    @Published var readerWidth: Double = 740
    @Published var showOriginal: Bool = false
    @Published var bilingualMode: Bool = false
    @Published var readerTheme: ReaderTheme = .midnight
    @Published var glossary: [String: String] = [:]

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("settings.json")
    }

    private struct Persisted: Codable {
        var geminiKey: String = ""
        var fontSize: Double = 19
        var lineSpacingFactor: Double = 0.50
        var readerWidth: Double = 740
        var showOriginal: Bool = false
        var bilingualMode: Bool = false
        var readerTheme: ReaderTheme = .midnight
        var glossary: [String: String] = [:]
    }

    init() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let p = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        geminiKey = p.geminiKey
        fontSize = p.fontSize
        lineSpacingFactor = p.lineSpacingFactor
        readerWidth = p.readerWidth
        showOriginal = p.showOriginal
        bilingualMode = p.bilingualMode
        readerTheme = p.readerTheme
        glossary = p.glossary
    }

    func save() {
        let p = Persisted(
            geminiKey: geminiKey,
            fontSize: fontSize,
            lineSpacingFactor: lineSpacingFactor,
            readerWidth: readerWidth,
            showOriginal: showOriginal,
            bilingualMode: bilingualMode,
            readerTheme: readerTheme,
            glossary: glossary
        )
        if let data = try? JSONEncoder().encode(p) {
            try? data.write(to: Self.fileURL)
        }
    }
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
