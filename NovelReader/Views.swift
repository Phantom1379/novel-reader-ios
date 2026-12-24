import SwiftUI

@MainActor
final class ReaderSession: ObservableObject {
    @Published var detail: NovelDetail?
    @Published var original: ChapterText?
    @Published var translated: [String] = []
    @Published var state: String = ""       // status line under the chapter title
    @Published var busy = false
    @Published var transBusy = false
    @Published var done = 0
    @Published var total = 0
    @Published var error: String?
    var chapterIdx = 0
    var novel = Novel(source: "", url: "", title: "", author: "", blurb: "", latest: "")
    private var task: Task<Void, Never>?

    func cancel() { task?.cancel() }

    func open(novel: Novel, idx: Int, settings: AppSettings, library: LibraryStore, llama: LlamaService) {
        self.novel = novel
        self.chapterIdx = idx
        task?.cancel()
        task = Task { await load(settings: settings, library: library, llama: llama) }
    }

    func load(settings: AppSettings, library: LibraryStore, llama: LlamaService) async {
        busy = true; error = nil; original = nil; translated = []; done = 0; total = 0
        do {
            if detail == nil || detail?.novel.id != novel.id {
                state = "Loading chapter list\u{2026}"
                let src = Sites.byID(novel.source)
                detail = try await src?.detail(of: novel)
            }
            guard let detail, chapterIdx < detail.chapters.count else { throw SourceError.badResponse("No chapter") }
            let chapter = detail.chapters[chapterIdx]
            library.recordProgress(novel: novel, idx: chapterIdx, title: chapter.title)
            state = "Fetching chapter\u{2026}"
            let text = try await Sites.byID(novel.source)?.chapterText(chapter, bookURL: novel.url)
            original = text
            // cached translation?
            let engine = Translator.engine(settings: settings)
            let key = TranslationCache.key(novel: novel, chapter: chapter, engine: engine)
            if let cached = TranslationCache.load(key) {
                translated = cached; total = cached.count; done = cached.count; state = ""
            } else {
                total = text?.paragraphs.count ?? 0
                translated = Array(repeating: "", count: total)
                state = "Translating 0/\(total)"
                transBusy = true
                let novelID = novel
                let res = try await Translator.translate(paragraphs: text?.paragraphs ?? [], novel: novelID,
                                                         settings: settings, llama: llama) { [weak self] n, partial in
                    Task { @MainActor in
                        self?.done = n
                        self?.translated = partial
                        self?.state = "Translating \(n)/\(self?.total ?? 0)"
                        if n == self?.total { self?.transBusy = false; self?.state = "" }
                    }
                }
                translated = res
                TranslationCache.save(key, res)
                transBusy = false; state = ""
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            state = ""
        }
        busy = false; transBusy = false
    }

    func go(_ delta: Int, settings: AppSettings, library: LibraryStore, llama: LlamaService) {
        guard let d = detail else { return }
        let next = chapterIdx + delta
        guard next >= 0, next < d.chapters.count else { return }
        open(novel: novel, idx: next, settings: settings, library: library, llama: llama)
    }
}

struct RootView: View {
    @Environment(\.horizontalSizeClass) var hSize
    @StateObject private var library = LibraryStore()
    @StateObject private var settings = AppSettings()
    @StateObject private var llama = LlamaService()
    @StateObject private var models = DeviceModelStore()
    @State private var section: Section = .browse
    @State private var reading: (Novel, Int)?

    enum Section: Hashable { case library, browse, search, settings }

    var body: some View {
        Group {
            if hSize == .regular {
                NavigationSplitView {
                    List(selection: $section) {
                        Label("Library", systemImage: "books.vertical").tag(Section.library)
                        Label("Browse", systemImage: "globe.asia.australia").tag(Section.browse)
                        Label("Search", systemImage: "magnifyingglass").tag(Section.search)
                        Label("Settings", systemImage: "gearshape").tag(Section.settings)
                    }
                    .navigationTitle("Novel Reader")
                } detail: {
                    detailView
                }
            } else {
                TabView(selection: $section) {
                    LibraryView(library: library, onOpen: open)
                        .tabItem { Label("Library", systemImage: "books.vertical") }.tag(Section.library)
                    BrowseView(library: library, onOpen: open)
                        .tabItem { Label("Browse", systemImage: "globe.asia.australia") }.tag(Section.browse)
                    SearchView(library: library, onOpen: open)
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Section.search)
                    SettingsView(settings: settings, models: models, llama: llama)
                        .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Section.settings)
                }
            }
        }
        .sheet(item: sheetBinding) { pair in
            ReaderView(novel: pair.0, startIdx: pair.1, library: library, settings: settings,
                       llama: llama, onClose: { reading = nil })
        }
    }

    private var sheetBinding: Binding<(Novel, Int)?> {
        Binding(get: { reading }, set: { reading = $0 })
    }

    private func open(_ n: Novel, _ i: Int) { reading = (n, i) }

    @ViewBuilder private var detailView: some View {
        switch section {
        case .library: LibraryView(library: library, onOpen: open)
        case .browse: BrowseView(library: library, onOpen: open)
        case .search: SearchView(library: library, onOpen: open)
        case .settings: SettingsView(settings: settings, models: models, llama: llama)
        }
    }
}

extension (Novel, Int): Identifiable { public var id: String { self.0.id + "#\(self.1)" } }

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var library: LibraryStore
    var onOpen: (Novel, Int) -> Void

    var body: some View {
        NavigationStack {
            List {
                if library.entries.isEmpty {
                    Text("Nothing saved yet. Browse or search and tap the star to add a novel.")
                        .foregroundStyle(.secondary)
                }
                ForEach(library.entries) { e in
                    Button {
                        onOpen(e.novel, e.lastChapterIdx)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.novel.title).font(.headline).foregroundStyle(.primary)
                            if !e.lastChapterTitle.isEmpty {
                                Text("Reading: \(e.lastChapterTitle)").font(.footnote).foregroundStyle(.secondary)
                            }
                            Text(e.novel.source).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                .onDelete { idx in
                    library.entries.remove(atOffsets: idx)
                    library.save()
                }
            }
            .navigationTitle("Library")
        }
    }
}

// MARK: - Browse

struct BrowseView: View {
    @ObservedObject var library: LibraryStore
    var onOpen: (Novel, Int) -> Void
    @State private var sourceID = "shuba88"
    @State private var catIdx = 0
    @State private var page = 1
    @State private var novels: [Novel] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Sites.all, id: \.id) { s in
                            Button {
                                sourceID = s.id; catIdx = 0; page = 1; novels = []; load()
                            } label: {
                                Text(s.name)
                                    .font(.subheadline.weight(sourceID == s.id ? .semibold : .regular))
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(sourceID == s.id ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill))
                                    .clipShape(Capsule())
                            }
                        }
                    }.padding(.horizontal)
                }
                .padding(.vertical, 8)

                let src = Sites.byID(sourceID)
                if let src, !src.categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(src.categories.enumerated()), id: \.offset) { i, c in
                                Button {
                                    catIdx = i; page = 1; novels = []; load()
                                } label: {
                                    Text(c.name).font(.footnote)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(catIdx == i ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill))
                                        .clipShape(Capsule())
                                }
                            }
                        }.padding(.horizontal)
                    }
                }

                if let src, !src.supportsSearch {
                    Text("\(src.name) has no open search. Use the Search tab for UU\u{770B}书, or browse here.")
                        .font(.caption2).foregroundStyle(.secondary).padding(.horizontal)
                }

                List {
                    ForEach(novels) { n in
                        NovelRow(novel: n, library: library, onOpen: onOpen)
                    }
                    if !novels.isEmpty {
                        Button {
                            page += 1; load()
                        } label: {
                            HStack { Spacer(); Text(loading ? "Loading\u{2026}" : "Load more"); Spacer() }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { page = 1; novels = []; await load() }
            }
            .navigationTitle("Browse")
            .task(id: sourceID + "#" + String(catIdx)) { if novels.isEmpty { await load() } }
            .overlay {
                if novels.isEmpty && loading { ProgressView("Loading\u{2026}") }
                else if let error, novels.isEmpty { Text(error).foregroundStyle(.secondary).padding() }
            }
        }
    }

    private func load() async {
        loading = true; error = nil
        do {
            let src = Sites.byID(sourceID)
            let cat = src?.categories.indices.contains(catIdx) == true ? src!.categories[catIdx] : nil
            let batch = try await src?.browse(category: cat, page: page) ?? []
            if page == 1 { novels = batch } else {
                let have = Set(novels.map(\.url))
                novels += batch.filter { !have.contains($0.url) }
            }
            loading = false
        } catch {
            self.error = error.localizedDescription; loading = false
        }
    }
}

struct NovelRow: View {
    let novel: Novel
    @ObservedObject var library: LibraryStore
    var onOpen: (Novel, Int) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(novel.title).font(.headline).foregroundStyle(.primary)
                if !novel.author.isEmpty { Text(novel.author).font(.caption).foregroundStyle(.secondary) }
                if !novel.blurb.isEmpty {
                    Text(novel.blurb).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !novel.latest.isEmpty {
                    Text(novel.latest).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer()
            Button {
                library.toggle(novel)
            } label: {
                Image(systemName: library.isBookmarked(novel) ? "star.fill" : "star")
                    .foregroundStyle(library.isBookmarked(novel) ? .yellow : .secondary)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            let idx = library.entry(for: novel)?.lastChapterIdx ?? 0
            onOpen(novel, idx)
        }
    }
}

// MARK: - Search

struct SearchView: View {
    @ObservedObject var library: LibraryStore
    var onOpen: (Novel, Int) -> Void
    @State private var query = ""
    @State private var results: [Novel] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search novels (UU\u{770B}书)", text: $query)
                        .submitLabel(.search)
                        .onSubmit(run)
                    if !query.isEmpty { Button("Clear") { query = ""; results = [] } }
                }
                .padding(10).background(Color(.secondarySystemFill)).clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                if loading { ProgressView().padding() }
                List {
                    ForEach(results) { n in NovelRow(novel: n, library: library, onOpen: onOpen) }
                }
                .listStyle(.plain)
                if let error { Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal) }
            }
            .navigationTitle("Search")
        }
    }

    private func run() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true; error = nil; results = []
        Task {
            do {
                let r = try await SourceUukan().search(q)
                await MainActor.run { results = r; loading = false }
            } catch {
                await MainActor.run { self.error = error.localizedDescription; loading = false }
            }
        }
    }
}

// MARK: - Reader

struct ReaderView: View {
    let novel: Novel
    let startIdx: Int
    @ObservedObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
    var llama: LlamaService
    var onClose: () -> Void
    @StateObject private var session = ReaderSession()
    @Environment(\.horizontalSizeClass) var hSize

    var body: some View {
        NavigationStack {
            Group {
                if hSize == .regular {
                    HStack(spacing: 0) {
                        chapterPane.frame(width: 300)
                        Divider()
                        textPane
                    }
                } else {
                    textPane
                }
            }
            .navigationTitle(session.original?.title ?? novel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { onClose() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { settings.fontSize = max(13, settings.fontSize - 1); settings.save() } label: { Image(systemName: "textformat.size.smaller") }
                    Button { settings.fontSize = min(30, settings.fontSize + 1); settings.save() } label: { Image(systemName: "textformat.size.larger") }
                    Toggle("", isOn: $settings.showOriginal).labelsHidden()
                        .onChange(of: settings.showOriginal) { _ in settings.save() }
                }
            }
            .onAppear {
                if session.original == nil && session.detail == nil {
                    session.open(novel: novel, idx: startIdx, settings: settings, library: library, llama: llama)
                }
            }
        }
    }

    private var chapterPane: some View {
        List {
            ForEach(session.detail?.chapters ?? []) { ch in
                Button {
                    session.open(novel: novel, idx: ch.idx, settings: settings, library: library, llama: llama)
                } label: {
                    Text(ch.idx == session.chapterIdx ? "\u{25B6} " + ch.title : ch.title)
                        .font(.caption)
                        .foregroundStyle(ch.idx == session.chapterIdx ? .primary : .secondary)
                }
            }
        }
        .listStyle(.plain)
    }

    private var textPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let err = session.error {
                        Text(err).foregroundStyle(.red).font(.footnote)
                        Button("Retry") {
                            session.open(novel: novel, idx: session.chapterIdx, settings: settings, library: library, llama: llama)
                        }
                    }
                    if !session.state.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(session.state).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    let paras = session.original?.paragraphs ?? []
                    ForEach(Array(paras.enumerated()), id: \.offset) { i, p in
                        Text(display(i: i, original: p))
                            .font(.system(size: settings.fontSize))
                            .id(i)
                    }
                    if session.original != nil && !session.transBusy {
                        HStack {
                            Button("\u{2190} Prev") { session.go(-1, settings: settings, library: library, llama: llama) }
                                .buttonStyle(.bordered)
                            Spacer()
                            Button("Next \u{2192}") { session.go(1, settings: settings, library: library, llama: llama) }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 24)
                    }
                }
                .padding()
            }
            .onChange(of: session.done) { _ in
                withAnimation { proxy.scrollTo(max(0, session.done - 1), anchor: .center) }
            }
        }
    }

    private func display(i: Int, original: String) -> String {
        if !settings.showOriginal,
           session.translated.indices.contains(i), !session.translated[i].isEmpty {
            return session.translated[i]
        }
        if settings.showOriginal {
            return original
        }
        // while translating, paragraphs ahead of the translator show the original
        return original
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var models: DeviceModelStore
    var llama: LlamaService

    var body: some View {
        NavigationStack {
            Form {
                Section("Translation engine") {
                    Picker("Engine", selection: $settings.enginePrefersGemini) {
                        Text("Gemini (needs API key)").tag(true)
                        Text("On-device model").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: settings.enginePrefersGemini) { _ in settings.save() }
                    if settings.enginePrefersGemini {
                        SecureField("Gemini API key (free from aistudio.google.com)", text: $settings.geminiKey)
                            .onChange(of: settings.geminiKey) { _ in settings.save() }
                        Text("The free tier of the Gemini API is enough for whole novels. Get a key at aistudio.google.com/apikey.")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text("Pick a model to download, then it translates offline. Qwen 2.5 3B reads Chinese best.")
                            .font(.caption2).foregroundStyle(.secondary)
                        ForEach(DeviceModelStore.models) { m in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.name).font(.subheadline)
                                    Text(m.note).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if models.isDownloaded(m) {
                                    Button("Use") {
                                        settings.deviceModelName = m.id
                                        settings.deviceModelPath = DeviceModelStore.modelsDir().appendingPathComponent(m.id + ".gguf").path
                                        settings.save()
                                        try? llama.load(path: settings.deviceModelPath)
                                    }
                                    .buttonStyle(.bordered)
                                } else if let p = models.progress[m.id] {
                                    ProgressView(value: p)
                                } else {
                                    Button("Download") { models.start(m) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                        if !settings.deviceModelName.isEmpty {
                            Text("Active model: \(settings.deviceModelName)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Reading") {
                    HStack { Text("Font size"); Slider(value: $settings.fontSize, in: 13...30, step: 1) }
                        .onChange(of: settings.fontSize) { _ in settings.save() }
                    Toggle("Show original Chinese", isOn: $settings.showOriginal)
                        .onChange(of: settings.showOriginal) { _ in settings.save() }
                }
                Section("Storage") {
                    Button("Clear translation cache") { TranslationCache.clearAll() }
                }
                Section("About") {
                    Text("Sources: \u{516B}\u{516B}书吧 (88shuba.com), UU\u{770B}书 (uukanshu.cc), 努努书坊 (kanunu8.com). Translations are machine-made and cached on this device only.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}
