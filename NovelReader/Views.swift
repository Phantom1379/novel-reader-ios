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

    func open(novel: Novel, idx: Int, settings: AppSettings, library: LibraryStore) {
        self.novel = novel
        self.chapterIdx = idx
        task?.cancel()
        task = Task { await load(settings: settings, library: library) }
    }

    func load(settings: AppSettings, library: LibraryStore) async {
        busy = true; error = nil; original = nil; translated = []; done = 0; total = 0
        do {
            if detail == nil || detail?.novel.id != novel.id {
                state = "Loading chapter list…"
                let src = Sites.byID(novel.source)
                detail = try await src?.detail(of: novel)
            }
            guard let detail, detail.chapters.indices.contains(chapterIdx) else { throw SourceError.badResponse("No chapter") }
            let chapter = detail.chapters[chapterIdx]
            library.recordProgress(novel: novel, idx: chapterIdx, title: chapter.title)
            state = "Fetching chapter…"
            let text = try await Sites.byID(novel.source)?.chapterText(chapter, bookURL: novel.url)
            original = text
            // cached translation?
            let engine = Translator.engine
            let key = TranslationCache.key(novel: novel, chapter: chapter, engine: engine)
            if let cached = TranslationCache.load(key) {
                translated = cached; total = cached.count; done = cached.count; state = ""
            } else {
                total = text?.paragraphs.count ?? 0
                translated = Array(repeating: "", count: total)
                state = "Translating 0/\(total)"
                transBusy = true
                let chapters = detail.chapters
                let novelID = novel
                let res = try await Translator.translate(paragraphs: text?.paragraphs ?? [], novel: novelID,
                                                         key: settings.geminiKey) { [weak self] n, partial in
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

    func go(_ delta: Int, settings: AppSettings, library: LibraryStore) {
        guard let d = detail else { return }
        let next = chapterIdx + delta
        guard next >= 0, next < d.chapters.count else { return }
        open(novel: novel, idx: next, settings: settings, library: library)
    }
}

struct ReadingTarget: Identifiable {
    let novel: Novel
    let idx: Int
    var id: String { novel.id + "#\(idx)" }
}

struct RootView: View {
    @Environment(\.horizontalSizeClass) var hSize
    @StateObject private var library = LibraryStore()
    @StateObject private var settings = AppSettings()
    @State private var section: Section = .browse
    @State private var reading: ReadingTarget?

    enum Section: Hashable, CaseIterable { case library, browse, search, settings }

    var body: some View {
        Group {
            if hSize == .regular {
                NavigationSplitView {
                    List {
                        ForEach(Section.allCases, id: \.self) { s in
                            Button {
                                section = s
                            } label: {
                                Label(s.title, systemImage: s.icon)
                                    .foregroundStyle(section == s ? Color.accentColor : Color.primary)
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .navigationTitle("Novel Reader")
                } detail: {
                    detailView
                }
            } else {
                TabView(selection: $section) {
                    LibraryView(library: library) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Library", systemImage: "books.vertical") }.tag(Section.library)
                    BrowseView(library: library) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Browse", systemImage: "globe.asia.australia") }.tag(Section.browse)
                    SearchView(library: library) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Section.search)
                    SettingsView(settings: settings)
                        .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Section.settings)
                }
            }
        }
        .fullScreenCover(item: $reading) { target in
            ReaderView(novel: target.novel, startIdx: target.idx, library: library, settings: settings,
                       onClose: { reading = nil })
        }
    }

    @ViewBuilder private var detailView: some View {
        switch section {
        case .library: LibraryView(library: library) { n, i in reading = ReadingTarget(novel: n, idx: i) }
        case .browse: BrowseView(library: library) { n, i in reading = ReadingTarget(novel: n, idx: i) }
        case .search: SearchView(library: library) { n, i in reading = ReadingTarget(novel: n, idx: i) }
        case .settings: SettingsView(settings: settings)
        }
    }
}

extension RootView.Section {
    var title: String {
        switch self {
        case .library: return "Library"
        case .browse: return "Browse"
        case .search: return "Search"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .library: return "books.vertical"
        case .browse: return "globe.asia.australia"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var library: LibraryStore
    var onOpen: (Novel, Int) -> Void

    var body: some View {
        NavigationStack {
            List {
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
                    library.entries.remove(atOffsets: idx); library.save()
                }
            }
            .navigationTitle("Library")
            .overlay {
                if library.entries.isEmpty {
                    ContentUnavailableView("Nothing saved yet", systemImage: "star", description: Text("Browse or search and tap ★ to add a novel."))
                }
            }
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
                    Text("\(src.name) has no open search. Use the Search tab for UU看书, or browse here.")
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
                            HStack { Spacer(); Text(loading ? "Loading…" : "Load more"); Spacer() }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { page = 1; novels = []; load() }
            }
            .navigationTitle("Browse")
            .task(id: sourceID + "#" + String(catIdx)) { if novels.isEmpty { load() } }
            .overlay {
                if novels.isEmpty && loading { ProgressView("Loading…") }
                else if let error, novels.isEmpty { Text(error).foregroundStyle(.secondary).padding() }
            }
        }
    }

    private func load() {
        loading = true; error = nil
        Task {
            do {
                let src = Sites.byID(sourceID)
                let cat = src?.categories.indices.contains(catIdx) == true ? src!.categories[catIdx] : nil
                let batch = try await src?.browse(category: cat, page: page) ?? []
                await MainActor.run {
                    if page == 1 { novels = batch } else {
                        let have = Set(novels.map(\.url))
                        novels += batch.filter { !have.contains($0.url) }
                    }
                    loading = false
                }
            } catch {
                await MainActor.run { self.error = error.localizedDescription; loading = false }
            }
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
            Task {
                // open at saved position when bookmarked, else chapter 0
                let idx = library.entry(for: novel)?.lastChapterIdx ?? 0
                onOpen(novel, idx)
            }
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
                    TextField("Search novels (UU看书)", text: $query)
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
                .overlay {
                    if results.isEmpty && !loading {
                        if query.isEmpty {
                            ContentUnavailableView("Search Novels", systemImage: "magnifyingglass", description: Text("Search by title or author on UU看书."))
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                }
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

// MARK: - Detail

struct NovelDetailView: View {
    let novel: Novel
    @ObservedObject var library: LibraryStore
    var onOpen: (Novel, Int) -> Void
    @State private var detail: NovelDetail?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let detail {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(detail.novel.title).font(.title3.bold())
                        if !detail.novel.author.isEmpty { Text(detail.novel.author).foregroundStyle(.secondary) }
                        if !detail.blurb.isEmpty { Text(detail.blurb).font(.footnote).foregroundStyle(.secondary) }
                    }
                    HStack {
                        Button {
                            let idx = library.entry(for: novel)?.lastChapterIdx ?? 0
                            onOpen(novel, idx)
                        } label: {
                            Label(library.entry(for: novel)?.lastChapterTitle.isEmpty == false ? "Continue" : "Start reading",
                                  systemImage: "book")
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            library.toggle(novel)
                        } label: {
                            Label(library.isBookmarked(novel) ? "Saved" : "Save",
                                  systemImage: library.isBookmarked(novel) ? "star.fill" : "star")
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("\(detail.chapters.count) chapters").font(.caption).foregroundStyle(.secondary)
                }
                Section("Chapters") {
                    ForEach(detail.chapters) { ch in
                        Button {
                            onOpen(novel, ch.idx)
                        } label: {
                            Text(ch.title).foregroundStyle(.primary).font(.subheadline)
                        }
                    }
                }
            } else if loading {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(novel.title)
        .task {
            guard detail == nil, !loading else { return }
            loading = true; error = nil
            do {
                detail = try await Sites.byID(novel.source)?.detail(of: novel)
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

// MARK: - Reader

struct ReaderView: View {
    let novel: Novel
    let startIdx: Int
    @ObservedObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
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
                    session.open(novel: novel, idx: startIdx, settings: settings, library: library)
                }
            }
        }
    }

    private var chapterPane: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(session.detail?.chapters ?? []) { ch in
                    Button {
                        session.open(novel: novel, idx: ch.idx, settings: settings, library: library)
                    } label: {
                        Text(ch.idx == session.chapterIdx ? "▶ " + ch.title : ch.title)
                            .font(.subheadline)
                            .fontWeight(ch.idx == session.chapterIdx ? .semibold : .regular)
                            .foregroundStyle(ch.idx == session.chapterIdx ? Color.accentColor : Color.primary)
                    }
                    .id(ch.idx)
                }
            }
            .listStyle(.plain)
            .onChange(of: session.chapterIdx) { _, newIdx in
                withAnimation { proxy.scrollTo(newIdx, anchor: .center) }
            }
            .onAppear {
                proxy.scrollTo(session.chapterIdx, anchor: .center)
            }
        }
    }

    private var textPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let err = session.error {
                        Text(err).foregroundStyle(.red).font(.footnote)
                        Button("Retry") {
                            session.open(novel: novel, idx: session.chapterIdx, settings: settings, library: library)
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
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .id(i)
                    }
                    if session.original != nil && !session.transBusy {
                        HStack {
                            Button("⟵ Prev") { session.go(-1, settings: settings, library: library) }
                                .buttonStyle(.bordered)
                                .disabled(session.chapterIdx <= 0)
                            Spacer()
                            Button("Next ⟶") { session.go(1, settings: settings, library: library) }
                                .buttonStyle(.borderedProminent)
                                .disabled(session.detail.map { session.chapterIdx >= $0.chapters.count - 1 } ?? false)
                        }
                        .padding(.top, 24)
                    }
                }
                .padding()
            }
            .onChange(of: session.chapterIdx) { _, _ in
                proxy.scrollTo(0, anchor: .top)
            }
            .onChange(of: session.done) { _, newDone in
                if newDone > 0 {
                    withAnimation { proxy.scrollTo(newDone - 1, anchor: .center) }
                }
            }
        }
    }

    private func display(i: Int, original: String) -> String {
        if !settings.showOriginal, session.translated.indices.contains(i), !session.translated[i].isEmpty {
            return session.translated[i]
        }
        if !settings.showOriginal, session.transBusy || session.busy {
            return session.translated.indices.contains(i) && !session.translated[i].isEmpty ? session.translated[i] : original
        }
        return original
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        NavigationStack {
            Form {
                Section("Translation") {
                    SecureField("Gemini API key (free from aistudio.google.com)", text: $settings.geminiKey)
                        .onChange(of: settings.geminiKey) { _ in settings.save() }
                    Text("Chapters are translated online with Google's Gemini (gemini-3.5-flash-lite). The free tier of the Gemini API is enough for whole novels. Get a key at aistudio.google.com/apikey.")
                        .font(.caption2).foregroundStyle(.secondary)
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
                    Text("Sources: 八八书吧 (88shuba.com), UU看书 (uukanshu.cc), 努努书坊 (kanunu8.com). Translations are machine-made and cached on this device only.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}
