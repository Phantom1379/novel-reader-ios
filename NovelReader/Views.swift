import SwiftUI

@MainActor
final class ReaderSession: ObservableObject {
    @Published var detail: NovelDetail?
    @Published var original: ChapterText?
    @Published var translated: [String] = []
    @Published var state: String = ""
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
                state = "Loading chapter index…"
                let src = Sites.byID(novel.source)
                detail = try await src?.detail(of: novel)
            }
            guard let detail, detail.chapters.indices.contains(chapterIdx) else {
                throw SourceError.badResponse("No chapter")
            }
            let chapter = detail.chapters[chapterIdx]
            library.recordProgress(novel: novel, idx: chapterIdx, title: chapter.title)

            state = "Fetching chapter…"
            let text = try await Sites.byID(novel.source)?.chapterText(chapter, bookURL: novel.url)
            original = text

            let key = TranslationCache.key(novel: novel, chapter: chapter, engine: Translator.engine)
            if let cached = TranslationCache.load(key) {
                translated = cached; total = cached.count; done = cached.count; state = ""
            } else if !settings.geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                total = text?.paragraphs.count ?? 0
                translated = Array(repeating: "", count: total)
                state = "Translating 0/\(total)"
                transBusy = true
                let novelID = novel
                let res = try await Translator.translate(
                    paragraphs: text?.paragraphs ?? [],
                    novel: novelID,
                    key: settings.geminiKey
                ) { [weak self] n, partial in
                    Task { @MainActor in
                        guard let self else { return }
                        self.done = n
                        self.translated = partial
                        self.state = "Translating \(n)/\(self.total)"
                        if n == self.total {
                            self.transBusy = false
                            self.state = ""
                        }
                    }
                }
                translated = res
                TranslationCache.save(key, res)
                transBusy = false; state = ""
            } else {
                state = "Add your Gemini API key in Config for auto-translation."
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
    @StateObject private var uiTranslator = UITranslator()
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
                                    .foregroundStyle(section == s ? AnimeTheme.sakura : .primary)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .animeBackground()
                    .navigationTitle("Novel Reader")
                } detail: {
                    detailView
                }
            } else {
                TabView(selection: $section) {
                    LibraryView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Shelf", systemImage: "books.vertical.fill") }.tag(Section.library)
                    BrowseView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Discover", systemImage: "sparkles") }.tag(Section.browse)
                    SearchView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Section.search)
                    SettingsView(settings: settings, uiTranslator: uiTranslator)
                        .tabItem { Label("Config", systemImage: "slider.horizontal.3") }.tag(Section.settings)
                }
                .tint(AnimeTheme.sakura)
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $reading) { target in
            ReaderView(
                novel: target.novel,
                startIdx: target.idx,
                library: library,
                settings: settings,
                uiTranslator: uiTranslator,
                onClose: { reading = nil }
            )
        }
    }

    @ViewBuilder private var detailView: some View {
        switch section {
        case .library: LibraryView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
        case .browse: BrowseView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
        case .search: SearchView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
        case .settings: SettingsView(settings: settings, uiTranslator: uiTranslator)
        }
    }
}

extension RootView.Section {
    var title: String {
        switch self {
        case .library: return "Shelf"
        case .browse: return "Discover"
        case .search: return "Search"
        case .settings: return "Config"
        }
    }

    var icon: String {
        switch self {
        case .library: return "books.vertical.fill"
        case .browse: return "sparkles"
        case .search: return "magnifyingglass"
        case .settings: return "slider.horizontal.3"
        }
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    var onOpen: (Novel, Int) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(library.entries) { e in
                        Button {
                            onOpen(e.novel, e.lastChapterIdx)
                        } label: {
                            HStack(spacing: 14) {
                                AnimeCoverBadge(title: uiTranslator.display(e.novel.title, showOriginal: settings.showOriginal), source: e.novel.source)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(uiTranslator.display(e.novel.title, showOriginal: settings.showOriginal))
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                    if !e.lastChapterTitle.isEmpty {
                                        Label(uiTranslator.display(e.lastChapterTitle, showOriginal: settings.showOriginal), systemImage: "bookmark.fill")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(AnimeTheme.sakura)
                                            .lineLimit(1)
                                    }
                                    Text("Ch. \(e.lastChapterIdx + 1) · \(e.novel.source)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(AnimeTheme.accentGradient)
                            }
                            .padding(12)
                            .animeCard()
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                library.entries.removeAll { $0.id == e.id }
                                library.save()
                            } label: {
                                Label("Remove from Shelf", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding()
            }
            .animeBackground()
            .navigationTitle("My Shelf")
            .onAppear {
                let strings = library.entries.flatMap { [$0.novel.title, $0.novel.author, $0.lastChapterTitle] }
                uiTranslator.enqueue(strings, apiKey: settings.geminiKey)
            }
            .overlay {
                if library.entries.isEmpty {
                    ContentUnavailableView(
                        "Your Shelf Is Empty",
                        systemImage: "sparkles.tv",
                        description: Text("Bookmark novels in Discover to build your anime reading queue.")
                    )
                }
            }
        }
    }
}

// MARK: - Browse

struct BrowseView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    var onOpen: (Novel, Int) -> Void

    @State private var sourceID = "shuba88"
    @State private var catIdx = 0
    @State private var page = 1
    @State private var novels: [Novel] = []
    @State private var loading = false
    @State private var error: String?
    @State private var draftKey = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                if settings.geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 8) {
                        SecureField("Paste Gemini API key to auto-translate", text: $draftKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                        Button("Save") {
                            settings.geminiKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            settings.save()
                            enqueueVisible()
                        }
                        .font(.caption.bold())
                        .buttonStyle(.borderedProminent)
                        .tint(AnimeTheme.sakura)
                        .disabled(draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(10)
                    .animeCard()
                    .padding(.horizontal)
                } else if uiTranslator.isTranslating {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.75).tint(AnimeTheme.sakura)
                        Text("Auto-translating page with Gemini…")
                            .font(.caption2.monospaced())
                            .foregroundStyle(AnimeTheme.cyanGlow)
                        Spacer()
                    }
                    .padding(.horizontal)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Sites.all, id: \.id) { s in
                            let active = sourceID == s.id
                            Button {
                                sourceID = s.id; catIdx = 0; page = 1; novels = []; load()
                            } label: {
                                Text(uiTranslator.display(s.name, showOriginal: settings.showOriginal))
                                    .font(.subheadline.weight(active ? .bold : .medium))
                                    .foregroundStyle(active ? .white : .secondary)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background {
                                        if active {
                                            Capsule().fill(AnimeTheme.accentGradient)
                                        } else {
                                            Capsule().fill(AnimeTheme.surface)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }

                let src = Sites.byID(sourceID)
                if let src, !src.categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(src.categories.enumerated()), id: \.offset) { i, c in
                                let selected = catIdx == i
                                Button {
                                    catIdx = i; page = 1; novels = []; load()
                                } label: {
                                    Text(uiTranslator.display(c.name, showOriginal: settings.showOriginal))
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? AnimeTheme.cyanGlow : .secondary)
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(
                                            Capsule()
                                                .fill(selected ? AnimeTheme.surfaceElevated : AnimeTheme.surface.opacity(0.6))
                                                .overlay(
                                                    Capsule().stroke(selected ? AnimeTheme.cyanGlow.opacity(0.5) : .clear, lineWidth: 1)
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }

                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(novels) { n in
                            NovelRow(novel: n, library: library, settings: settings, uiTranslator: uiTranslator, onOpen: onOpen)
                        }
                        if !novels.isEmpty {
                            Button {
                                page += 1; load()
                            } label: {
                                HStack {
                                    Spacer()
                                    if loading { ProgressView().tint(AnimeTheme.sakura) }
                                    Text(loading ? "Summoning more…" : "Load Next Page")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                }
                                .padding(.vertical, 14)
                                .animeCard()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
                .refreshable { page = 1; novels = []; load() }
            }
            .padding(.top, 6)
            .animeBackground()
            .navigationTitle("Discover")
            .task(id: sourceID + "#" + String(catIdx)) { if novels.isEmpty { load() } }
            .onChange(of: settings.geminiKey) { _, _ in enqueueVisible() }
            .overlay {
                if novels.isEmpty && loading {
                    ProgressView("Loading titles…").tint(AnimeTheme.sakura)
                } else if let error, novels.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(.secondary).padding()
                }
            }
        }
    }

    private func enqueueVisible() {
        var strings = Sites.all.map(\.name)
        if let src = Sites.byID(sourceID) {
            strings += src.categories.map(\.name)
        }
        strings += novels.flatMap { [$0.title, $0.author, $0.blurb, $0.latest] }
        uiTranslator.enqueue(strings, apiKey: settings.geminiKey)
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
                    enqueueVisible()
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
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    var onOpen: (Novel, Int) -> Void

    var body: some View {
        let saved = library.isBookmarked(novel)
        let title = uiTranslator.display(novel.title, showOriginal: settings.showOriginal)
        let author = uiTranslator.display(novel.author, showOriginal: settings.showOriginal)
        let blurb = uiTranslator.display(novel.blurb, showOriginal: settings.showOriginal)
        let latest = uiTranslator.display(novel.latest, showOriginal: settings.showOriginal)

        HStack(alignment: .top, spacing: 12) {
            AnimeCoverBadge(title: title, source: novel.source)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                if !author.isEmpty {
                    Text(author)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AnimeTheme.cyanGlow.opacity(0.9))
                }
                if !blurb.isEmpty {
                    Text(blurb)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !latest.isEmpty {
                    Text(latest)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.65)) {
                    library.toggle(novel)
                }
            } label: {
                Image(systemName: saved ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundStyle(saved ? AnimeTheme.sakura : .secondary)
                    .padding(6)
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .animeCard()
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
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    var onOpen: (Novel, Int) -> Void
    @State private var query = ""
    @State private var results: [Novel] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(AnimeTheme.sakura)
                    TextField("Search light novels & wuxia (UU看书)", text: $query)
                        .submitLabel(.search)
                        .onSubmit(run)
                    if !query.isEmpty {
                        Button {
                            query = ""; results = []
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
                .animeCard()
                .padding(.horizontal)

                if loading { ProgressView().tint(AnimeTheme.sakura).padding() }

                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(results) { n in
                            NovelRow(novel: n, library: library, settings: settings, uiTranslator: uiTranslator, onOpen: onOpen)
                        }
                    }
                    .padding(.horizontal)
                }
                .overlay {
                    if results.isEmpty && !loading {
                        if query.isEmpty {
                            ContentUnavailableView(
                                "Search Archives",
                                systemImage: "magnifyingglass.circle",
                                description: Text("Look up titles or authors on UU看书.")
                            )
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                }
            }
            .padding(.top, 8)
            .animeBackground()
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
                await MainActor.run {
                    results = r
                    loading = false
                    uiTranslator.enqueue(r.flatMap { [$0.title, $0.author, $0.blurb, $0.latest] }, apiKey: settings.geminiKey)
                }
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
    @ObservedObject var uiTranslator: UITranslator
    var onClose: () -> Void
    @StateObject private var session = ReaderSession()
    @Environment(\.horizontalSizeClass) var hSize
    @State private var showChaptersSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if hSize == .regular {
                    HStack(spacing: 0) {
                        chapterPane.frame(width: 310)
                        Divider().overlay(.white.opacity(0.1))
                        textPane
                    }
                } else {
                    textPane
                }
            }
            .animeBackground()
            .navigationTitle(uiTranslator.display(session.original?.title ?? novel.title, showOriginal: settings.showOriginal))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Close") { onClose() }
                        .foregroundStyle(AnimeTheme.sakura)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if hSize != .regular {
                        Button { showChaptersSheet = true } label: {
                            Image(systemName: "list.bullet.indent")
                        }
                    }
                    Button {
                        settings.fontSize = max(13, settings.fontSize - 1); settings.save()
                    } label: {
                        Image(systemName: "textformat.size.smaller")
                    }
                    Button {
                        settings.fontSize = min(30, settings.fontSize + 1); settings.save()
                    } label: {
                        Image(systemName: "textformat.size.larger")
                    }
                    Button {
                        settings.showOriginal.toggle(); settings.save()
                    } label: {
                        Text(settings.showOriginal ? "原文" : "EN")
                            .font(.caption.monospaced().bold())
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(AnimeTheme.accentGradient))
                            .foregroundStyle(.white)
                    }
                }
            }
            .sheet(isPresented: $showChaptersSheet) {
                NavigationStack {
                    chapterPane
                        .animeBackground()
                        .navigationTitle("Chapters")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showChaptersSheet = false }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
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
                    let active = ch.idx == session.chapterIdx
                    Button {
                        session.open(novel: novel, idx: ch.idx, settings: settings, library: library)
                        showChaptersSheet = false
                    } label: {
                        HStack(spacing: 8) {
                            if active {
                                Circle().fill(AnimeTheme.sakura).frame(width: 7, height: 7)
                            }
                            Text(ch.title)
                                .font(.subheadline.weight(active ? .bold : .regular))
                                .foregroundStyle(active ? AnimeTheme.sakura : .primary)
                        }
                    }
                    .listRowBackground(active ? AnimeTheme.surfaceElevated.opacity(0.6) : Color.clear)
                    .id(ch.idx)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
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
                VStack(alignment: .leading, spacing: 18) {
                    if let err = session.error {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(err).foregroundStyle(AnimeTheme.sakura).font(.footnote)
                            Button("Retry") {
                                session.open(novel: novel, idx: session.chapterIdx, settings: settings, library: library)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AnimeTheme.violet)
                        }
                        .padding()
                        .animeCard()
                    }

                    if !session.state.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().tint(AnimeTheme.sakura)
                            Text(session.state)
                                .font(.footnote.monospaced())
                                .foregroundStyle(AnimeTheme.cyanGlow)
                            if session.total > 0 {
                                Spacer()
                                Text("\(Int(Double(session.done) / Double(max(1, session.total)) * 100))%")
                                    .font(.caption.monospaced().bold())
                                    .foregroundStyle(AnimeTheme.sakura)
                            }
                        }
                        .padding(12)
                        .animeCard()
                    }

                    let paras = session.original?.paragraphs ?? []
                    ForEach(Array(paras.enumerated()), id: \.offset) { i, p in
                        Text(display(i: i, original: p))
                            .font(.system(size: settings.fontSize, design: .serif))
                            .lineSpacing(settings.fontSize * 0.45)
                            .foregroundStyle(.white.opacity(0.92))
                            .textSelection(.enabled)
                            .id(i)
                    }

                    if session.original != nil && !session.transBusy {
                        HStack(spacing: 14) {
                            Button {
                                session.go(-1, settings: settings, library: library)
                            } label: {
                                Label("Prev Ch.", systemImage: "chevron.left")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.bordered)
                            .tint(AnimeTheme.violet)
                            .disabled(session.chapterIdx <= 0)

                            Button {
                                session.go(1, settings: settings, library: library)
                            } label: {
                                Label("Next Ch.", systemImage: "chevron.right")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AnimeTheme.sakura)
                            .disabled(session.detail.map { session.chapterIdx >= $0.chapters.count - 1 } ?? false)
                        }
                        .padding(.top, 28)
                    }
                }
                .frame(maxWidth: 740, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
            }
            .onChange(of: session.chapterIdx) { _, _ in
                proxy.scrollTo(0, anchor: .top)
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
    @ObservedObject var uiTranslator: UITranslator
    @State private var cacheCleared = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Gemini Translation") {
                    SecureField("Gemini API key (aistudio.google.com)", text: $settings.geminiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: settings.geminiKey) { _, _ in settings.save() }
                    Text("Once saved, Discover, categories, Shelf, Search, and chapters auto-translate with Gemini (gemini-3.1-flash-lite) and cache locally.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("Reader Typography") {
                    HStack {
                        Text("Size")
                        Slider(value: $settings.fontSize, in: 13...30, step: 1)
                            .tint(AnimeTheme.sakura)
                        Text("\(Int(settings.fontSize))pt")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .onChange(of: settings.fontSize) { _, _ in settings.save() }

                    Toggle("Default to Original Chinese", isOn: $settings.showOriginal)
                        .tint(AnimeTheme.violet)
                        .onChange(of: settings.showOriginal) { _, _ in settings.save() }
                }
                Section("Storage") {
                    Button(cacheCleared ? "Cache Cleared ✓" : "Clear Translation Cache") {
                        TranslationCache.clearAll()
                        uiTranslator.clearCache()
                        cacheCleared = true
                    }
                    .foregroundStyle(AnimeTheme.sakura)
                }
                Section("Sources") {
                    Text("八八书吧 (88shuba.com), UU看书 (uukanshu.cc), 努努书坊 (kanunu8.com).")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .animeBackground()
            .navigationTitle("Config")
        }
    }
}
