import SwiftUI
import WebKit
import UIKit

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

    var rescueURL: URL? {
        func full(_ raw: String) -> URL? {
            guard !raw.isEmpty else { return nil }
            if let u = URL(string: raw), u.scheme != nil, u.host != nil { return u }
            guard let base = URL(string: novel.url), base.scheme != nil else { return nil }
            return URL(string: raw, relativeTo: base)?.absoluteURL
        }
        if let d = detail, d.chapters.indices.contains(chapterIdx), !d.chapters[chapterIdx].url.isEmpty {
            return full(d.chapters[chapterIdx].url) ?? full(novel.url)
        }
        return full(novel.url)
    }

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
                let mapped = cached.map { Translator.applyGlossary($0, glossary: settings.glossary) }
                translated = mapped; total = mapped.count; done = mapped.count; state = ""
            } else if !settings.geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                total = text?.paragraphs.count ?? 0
                translated = Array(repeating: "", count: total)
                state = "Translating 0/\(total)"
                transBusy = true
                let novelID = novel
                let glossary = settings.glossary
                let res = try await Translator.translate(
                    paragraphs: text?.paragraphs ?? [],
                    novel: novelID,
                    key: settings.geminiKey,
                    glossary: glossary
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
    @State private var section: Section = .web
    @State private var reading: ReadingTarget?

    enum Section: Hashable, CaseIterable { case web, library, browse, search, settings }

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
                    .navigationTitle("WTR-Lab Reader")
                } detail: {
                    detailView
                }
            } else {
                TabView(selection: $section) {
                    WebBrowserView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Web", systemImage: "globe") }.tag(Section.web)
                    LibraryView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Shelf", systemImage: "books.vertical.fill") }.tag(Section.library)
                    BrowseView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Discover", systemImage: "sparkles") }.tag(Section.browse)
                    SearchView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Section.search)
                    SettingsView(settings: settings, uiTranslator: uiTranslator)
                        .tabItem { Label("Glossary & UI", systemImage: "slider.horizontal.3") }.tag(Section.settings)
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
        case .web: WebBrowserView(library: library, settings: settings, uiTranslator: uiTranslator) { n, i in reading = ReadingTarget(novel: n, idx: i) }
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
        case .web: return "Web"
        case .library: return "Shelf"
        case .browse: return "Discover"
        case .search: return "Search"
        case .settings: return "Glossary & UI"
        }
    }

    var icon: String {
        switch self {
        case .web: return "globe"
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
    @State private var showAddLink = false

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
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showAddLink = true
                    } label: {
                        Label("Add Link", systemImage: "link.badge.plus")
                            .foregroundStyle(AnimeTheme.sakura)
                    }
                }
            }
            .sheet(isPresented: $showAddLink) {
                AddNovelLinkSheet(
                    library: library,
                    settings: settings,
                    uiTranslator: uiTranslator,
                    onOpenAndTranslate: onOpen
                )
            }
            .onAppear {
                let strings = library.entries.flatMap { [$0.novel.title, $0.novel.author, $0.lastChapterTitle] }
                uiTranslator.enqueue(strings, apiKey: settings.geminiKey)
            }
            .overlay {
                if library.entries.isEmpty {
                    ContentUnavailableView(
                        "Your Shelf Is Empty",
                        systemImage: "sparkles.tv",
                        description: Text("Bookmark novels in Discover to build your MTL reading queue.")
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
    @State private var rescueTarget: RescueTarget?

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
                        Text("MTL Engine translating catalog…")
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
                                Text("[\(s.language)] " + uiTranslator.display(s.name, showOriginal: settings.showOriginal))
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
            .navigationTitle("Novel Finder")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let sURL = siteURL {
                        Button {
                            rescueTarget = RescueTarget(url: sURL)
                        } label: {
                            Image(systemName: "safari")
                        }
                        .accessibilityLabel("Open site in App Browser")
                    }
                }
            }
            .task(id: sourceID + "#" + String(catIdx)) { if novels.isEmpty { load() } }
            .onChange(of: settings.geminiKey) { _, _ in enqueueVisible() }
            .overlay {
                if novels.isEmpty && loading {
                    ProgressView("Loading titles…").tint(AnimeTheme.sakura)
                } else if let error, novels.isEmpty {
                    VStack(spacing: 12) {
                        Text(error).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if let sURL = siteURL {
                            Button {
                                rescueTarget = RescueTarget(url: sURL)
                            } label: {
                                Label("Open Site in App Browser", systemImage: "safari")
                            }
                            .buttonStyle(.bordered)
                            .tint(AnimeTheme.sakura)
                        }
                    }
                    .padding()
                }
            }
            .sheet(item: $rescueTarget) { rt in
                RescueBrowserSheet(url: rt.url) { _, _ in
                    page = 1; novels = []; load()
                }
            }
        }
    }

    private var siteURL: URL? {
        guard let src = Sites.byID(sourceID), let u = URL(string: src.siteBase ?? ""), u.scheme != nil, u.host != nil else { return nil }
        return u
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

// MARK: - Reader (WTR-Lab inspired)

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
    @State private var showReaderControls = false
    @State private var showGlossarySheet = false
    @State private var termSrc = ""
    @State private var termDst = ""
    @State private var rescueTarget: RescueTarget?

    private var progressFraction: Double {
        let totalCh = max(1, session.detail?.chapters.count ?? 1)
        return min(1.0, Double(session.chapterIdx + 1) / Double(totalCh))
    }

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
            .background(AnimeTheme.paperBackground(for: settings.readerTheme).ignoresSafeArea())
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
                        if let rURL = session.rescueURL {
                            rescueTarget = RescueTarget(url: rURL)
                        }
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("Rescue Browser")
                    Button { showGlossarySheet = true } label: {
                        Image(systemName: "character.book.closed")
                    }
                    Button { showReaderControls = true } label: {
                        Image(systemName: "textformat")
                    }
                    Button {
                        settings.showOriginal.toggle(); settings.save()
                    } label: {
                        Text(settings.showOriginal ? "RAW" : "MTL")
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
            .sheet(isPresented: $showReaderControls) {
                NavigationStack {
                    Form {
                        Section("Paper Theme") {
                            Picker("Theme", selection: $settings.readerTheme) {
                                ForEach(ReaderTheme.allCases) { t in
                                    Text(t.rawValue).tag(t)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        Section("Typography") {
                            HStack {
                                Text("Font Size")
                                Slider(value: $settings.fontSize, in: 14...30, step: 1)
                                Text("\(Int(settings.fontSize))pt").font(.caption.monospaced())
                            }
                            HStack {
                                Text("Line Spacing")
                                Slider(value: $settings.lineSpacingFactor, in: 0.25...0.95, step: 0.05)
                                Text(String(format: "%.2f", settings.lineSpacingFactor)).font(.caption.monospaced())
                            }
                            HStack {
                                Text("Column Width")
                                Slider(value: $settings.readerWidth, in: 460...960, step: 20)
                                Text("\(Int(settings.readerWidth))px").font(.caption.monospaced())
                            }
                        }
                        Section("MTL Mode") {
                            Toggle("Dual / Bilingual Paragraphs", isOn: $settings.bilingualMode)
                            Toggle("Show Original RAW", isOn: $settings.showOriginal)
                        }
                    }
                    .navigationTitle("Reader Controls")
                    .onChange(of: settings.fontSize) { _, _ in settings.save() }
                    .onChange(of: settings.lineSpacingFactor) { _, _ in settings.save() }
                    .onChange(of: settings.readerWidth) { _, _ in settings.save() }
                    .onChange(of: settings.bilingualMode) { _, _ in settings.save() }
                    .onChange(of: settings.showOriginal) { _, _ in settings.save() }
                    .onChange(of: settings.readerTheme) { _, _ in settings.save() }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showGlossarySheet) {
                NavigationStack {
                    List {
                        Section("Add Term Mapping") {
                            TextField("Source / MTL term (e.g. 宗门 or Sect)", text: $termSrc)
                            TextField("Preferred English term", text: $termDst)
                            Button("Save Term") {
                                let k = termSrc.trimmingCharacters(in: .whitespacesAndNewlines)
                                let v = termDst.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !k.isEmpty, !v.isEmpty else { return }
                                settings.glossary[k] = v
                                settings.save()
                                termSrc = ""; termDst = ""
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AnimeTheme.sakura)
                        }
                        Section("Saved Glossary (\(settings.glossary.count))") {
                            ForEach(settings.glossary.keys.sorted(), id: \.self) { key in
                                HStack {
                                    Text(key).font(.subheadline.bold())
                                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                                    Text(settings.glossary[key] ?? "").foregroundStyle(AnimeTheme.cyanGlow)
                                }
                            }
                            .onDelete { idx in
                                let keys = settings.glossary.keys.sorted()
                                for i in idx { settings.glossary.removeValue(forKey: keys[i]) }
                                settings.save()
                            }
                        }
                    }
                    .navigationTitle("Novel Glossary")
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $rescueTarget) { rt in
                RescueBrowserSheet(url: rt.url) { html, pageURL in
                    let keys = Array(Set([rt.url.absoluteString, pageURL.absoluteString])).filter { !$0.isEmpty }
                    if !html.isEmpty { Fetcher.setOverrideHTML(html, for: keys) }
                    session.open(novel: novel, idx: session.chapterIdx, settings: settings, library: library)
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
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.08))
                    Rectangle()
                        .fill(AnimeTheme.accentGradient)
                        .frame(width: geo.size.width * progressFraction)
                }
            }
            .frame(height: 3)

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
                                if let rURL = session.rescueURL {
                                    Button {
                                        rescueTarget = RescueTarget(url: rURL)
                                    } label: {
                                        Label("Open in App Browser", systemImage: "safari")
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(AnimeTheme.sakura)
                                }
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
                            VStack(alignment: .leading, spacing: 6) {
                                Text(display(i: i, original: p))
                                    .font(.system(size: settings.fontSize, design: .serif))
                                    .lineSpacing(settings.fontSize * settings.lineSpacingFactor)
                                    .foregroundStyle(AnimeTheme.paperText(for: settings.readerTheme))
                                    .textSelection(.enabled)

                                if settings.bilingualMode && !settings.showOriginal {
                                    Text(p)
                                        .font(.system(size: max(12, settings.fontSize - 3)))
                                        .foregroundStyle(AnimeTheme.paperText(for: settings.readerTheme).opacity(0.55))
                                }
                            }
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
                    .frame(maxWidth: settings.readerWidth, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                }
                .onChange(of: session.chapterIdx) { _, _ in
                    proxy.scrollTo(0, anchor: .top)
                }
            }
        }
    }

    private func display(i: Int, original: String) -> String {
        if !settings.showOriginal, session.translated.indices.contains(i), !session.translated[i].isEmpty {
            return Translator.applyGlossary(session.translated[i], glossary: settings.glossary)
        }
        if !settings.showOriginal, session.transBusy || session.busy {
            if session.translated.indices.contains(i), !session.translated[i].isEmpty {
                return Translator.applyGlossary(session.translated[i], glossary: settings.glossary)
            }
            return original
        }
        return original
    }
}

// MARK: - Settings / Glossary & UI

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    @State private var cacheCleared = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Gemini MTL Engine") {
                    SecureField("Gemini API key (aistudio.google.com)", text: $settings.geminiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: settings.geminiKey) { _, _ in settings.save() }
                    Text("Auto-translates Novel Finder, Shelf, Search, and chapters using Gemini (gemini-3.1-flash-lite) with your saved glossary.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("Reader & Paper") {
                    Picker("Paper Theme", selection: $settings.readerTheme) {
                        ForEach(ReaderTheme.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: settings.readerTheme) { _, _ in settings.save() }

                    Toggle("Dual / Bilingual Paragraphs", isOn: $settings.bilingualMode)
                        .tint(AnimeTheme.cyanGlow)
                        .onChange(of: settings.bilingualMode) { _, _ in settings.save() }

                    Toggle("Default to Original RAW", isOn: $settings.showOriginal)
                        .tint(AnimeTheme.violet)
                        .onChange(of: settings.showOriginal) { _, _ in settings.save() }
                }
                Section("Glossary Terms (\(settings.glossary.count))") {
                    if settings.glossary.isEmpty {
                        Text("Open any chapter and tap the book-term icon to pin character names, sects, or cultivation terms.")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else {
                        ForEach(settings.glossary.keys.sorted(), id: \.self) { key in
                            HStack {
                                Text(key)
                                Spacer()
                                Text(settings.glossary[key] ?? "").foregroundStyle(AnimeTheme.sakura)
                            }
                        }
                    }
                }
                Section("Storage") {
                    Button(cacheCleared ? "Cache Cleared ✓" : "Clear Translation Cache") {
                        TranslationCache.clearAll()
                        uiTranslator.clearCache()
                        cacheCleared = true
                    }
                    .foregroundStyle(AnimeTheme.sakura)
                }
            }
            .scrollContentBackground(.hidden)
            .animeBackground()
            .navigationTitle("Glossary & UI")
        }
    }
}


struct AddNovelLinkSheet: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    var onOpenAndTranslate: (Novel, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var customTitle = ""
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Novel or Chapter Link") {
                    TextField("https://www.88shuba.com/… or any web novel URL", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Optional title (auto-detected if blank)", text: $customTitle)
                }
                Section {
                    Text("Supported sources (88shuba, uukanshu, kanunu8) load full chapter lists automatically. Any other novel or chapter link opens directly in the reader and auto-translates with Gemini.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let errorMsg {
                    Section {
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundStyle(AnimeTheme.sakura)
                    }
                }
                Section {
                    Button {
                        guard let novel = CustomNovelLink.makeNovel(from: urlText, title: customTitle) else {
                            errorMsg = "Please enter a valid URL."
                            return
                        }
                        if !library.isBookmarked(novel) {
                            library.toggle(novel)
                        }
                        uiTranslator.enqueue([novel.title, novel.author], apiKey: settings.geminiKey)
                        dismiss()
                    } label: {
                        Label("Add to Shelf", systemImage: "bookmark.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(AnimeTheme.violet)

                    Button {
                        guard let novel = CustomNovelLink.makeNovel(from: urlText, title: customTitle) else {
                            errorMsg = "Please enter a valid URL."
                            return
                        }
                        if !library.isBookmarked(novel) {
                            library.toggle(novel)
                        }
                        uiTranslator.enqueue([novel.title, novel.author], apiKey: settings.geminiKey)
                        dismiss()
                        onOpenAndTranslate(novel, 0)
                    } label: {
                        Label("Add & Translate Now", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AnimeTheme.sakura)
                }
            }
            .scrollContentBackground(.hidden)
            .animeBackground()
            .navigationTitle("Add Novel Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Web Browser (homepage: search or open any page, translate it, save it as a novel)

@MainActor
final class WebSession: ObservableObject {
    weak var web: WKWebView?
    @Published var loading = false
    @Published var progress: Double = 0
    @Published var canBack = false
    @Published var canForward = false
    @Published var currentURL: URL?
    @Published var pageTitle = ""

    func go(to raw: String) {
        guard let web else { return }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var target: URL?
        if let u = URL(string: t), u.scheme != nil {
            target = u
        } else if !t.contains(" ") && t.contains(".") {
            target = URL(string: "https://" + t)
        } else if let q = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            target = URL(string: "https://duckduckgo.com/?q=" + q)
        }
        guard let target else { return }
        web.load(URLRequest(url: target))
    }

    func back() { web?.goBack() }
    func forward() { web?.goForward() }
    func reload() { web?.reload() }

    func extractParagraphs() async -> [String] {
        guard let web else { return [] }
        let raw: String = await withCheckedContinuation { cont in
            web.evaluateJavaScript("document.body ? document.body.innerText : ''") { obj, _ in
                cont.resume(returning: obj as? String ?? "")
            }
        }
        return Array(raw
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
            .prefix(100))
    }
}

final class WebChromeCoordinator: NSObject, WKNavigationDelegate {
    weak var session: WebSession?
    private var obs: [NSKeyValueObservation] = []

    func attach(_ webView: WKWebView, session: WebSession) {
        self.session = session
        obs = [
            webView.observe(\.isLoading, options: [.initial, .new]) { wv, _ in Task { @MainActor in session.loading = wv.isLoading } },
            webView.observe(\.estimatedProgress, options: [.new]) { wv, _ in Task { @MainActor in session.progress = wv.estimatedProgress } },
            webView.observe(\.canGoBack, options: [.initial, .new]) { wv, _ in Task { @MainActor in session.canBack = wv.canGoBack } },
            webView.observe(\.canGoForward, options: [.initial, .new]) { wv, _ in Task { @MainActor in session.canForward = wv.canGoForward } },
            webView.observe(\.url, options: [.new]) { wv, _ in Task { @MainActor in session.currentURL = wv.url } },
            webView.observe(\.title, options: [.new]) { wv, _ in Task { @MainActor in session.pageTitle = wv.title ?? "" } }
        ]
        webView.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        session?.loading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        session?.loading = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        session?.loading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        session?.loading = false
    }
}

struct WebChrome: UIViewRepresentable {
    @ObservedObject var session: WebSession
    let initialURL: URL?

    func makeCoordinator() -> WebChromeCoordinator { WebChromeCoordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = Fetcher.ua
        session.web = wv
        context.coordinator.attach(wv, session: session)
        if let initialURL { wv.load(URLRequest(url: initialURL)) }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PageTranslation: Identifiable {
    let id = UUID()
    let title: String
    let paragraphs: [String]
    let url: URL
}

struct PageTranslationSheet: View {
    let page: PageTranslation
    var onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page.title).font(.title3.bold()).foregroundStyle(AnimeTheme.sakura)
                    Text("First 100 paragraphs translated with Gemini. Save the page to read it chapter by chapter in the reader.")
                        .font(.caption2).foregroundStyle(.secondary)
                    ForEach(Array(page.paragraphs.enumerated()), id: \.offset) { _, p in
                        Text(p).font(.system(size: 18, design: .serif)).foregroundStyle(.primary)
                    }
                }
                .padding()
            }
            .background(AnimeTheme.paperBackground(for: .midnight).ignoresSafeArea())
            .navigationTitle("Translated page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { onSave(); dismiss() } label: {
                        Label("Save to Shelf", systemImage: "bookmark.fill")
                    }
                }
            }
        }
    }
}

struct WebBrowserView: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var uiTranslator: UITranslator
    var onOpen: (Novel, Int) -> Void

    @StateObject private var web = WebSession()
    @State private var address = ""
    @FocusState private var addressFocused: Bool
    @State private var translating = false
    @State private var transProgress = ""
    @State private var transError: String?
    @State private var pageSheet: PageTranslation?
    @State private var savedNovel: Novel?
    @State private var showSavedAlert = false
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(.secondary)
                        TextField("Search or enter site address", text: $address)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .focused($addressFocused)
                            .onSubmit { web.go(to: address); addressFocused = false }
                        if !address.isEmpty {
                            Button { address = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))

                    Button {
                        web.go(to: address); addressFocused = false
                    } label: { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                        .tint(AnimeTheme.sakura)
                        .accessibilityLabel("Go")
                }
                .padding(.horizontal).padding(.vertical, 8)

                if web.loading {
                    ProgressView(value: max(0.05, web.progress)).tint(AnimeTheme.sakura).padding(.horizontal)
                }
                if translating {
                    Text(transProgress.isEmpty ? "Translating page\u{2026}" : "Translating page\u{2026} \(transProgress)")
                        .font(.caption2).foregroundStyle(AnimeTheme.sakura).padding(.bottom, 4)
                }

                WebChrome(session: web, initialURL: URL(string: "https://duckduckgo.com"))
                    .ignoresSafeArea(edges: .bottom)
            }
            .onChange(of: web.currentURL) { _, newURL in
                if !addressFocused, let u = newURL { address = u.absoluteString }
            }
            .navigationTitle("Web")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    Button { web.back() } label: { Image(systemName: "chevron.left") }.disabled(!web.canBack)
                    Button { web.forward() } label: { Image(systemName: "chevron.right") }.disabled(!web.canForward)
                    Button { web.reload() } label: { Image(systemName: "arrow.clockwise") }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { translatePage() } label: { Image(systemName: "character.bubble") }
                        .disabled(translating || web.currentURL == nil)
                        .accessibilityLabel("Translate page")
                    Button { saveToShelf() } label: { Image(systemName: "bookmark.fill") }
                        .disabled(web.currentURL == nil)
                        .accessibilityLabel("Save to Shelf")
                }
            }
            .sheet(item: $pageSheet) { page in
                PageTranslationSheet(page: page) {
                    saveToShelf(page.url, page.title)
                }
            }
            .alert("Saved to Shelf", isPresented: $showSavedAlert, presenting: savedNovel) { novel in
                Button("Read now") { onOpen(novel, 0) }
                Button("Later", role: .cancel) {}
            } message: { novel in
                Text("\(novel.title) is on your Shelf. Open it there to read with chapter-by-chapter translation.")
            }
            .alert("Can't do that", isPresented: Binding(
                get: { transError != nil || saveError != nil },
                set: { if !$0 { transError = nil; saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(transError ?? saveError ?? "")
            }
        }
    }

    private func translatePage() {
        guard let url = web.currentURL else { return }
        translating = true
        transProgress = ""
        transError = nil
        Task {
            let paras = await web.extractParagraphs()
            guard !paras.isEmpty else {
                translating = false
                transError = "No readable text found on this page."
                return
            }
            let novel = CustomNovelLink.makeNovel(from: url.absoluteString, title: web.pageTitle.isEmpty ? nil : web.pageTitle)
                ?? Novel(source: "custom", url: url.absoluteString, title: web.pageTitle.isEmpty ? (url.host ?? "Page") : web.pageTitle, author: url.host ?? "", blurb: "Translated from the Web tab.", latest: "")
            do {
                let out = try await Translator.translate(paragraphs: paras, novel: novel, key: settings.geminiKey) { done, _ in
                    transProgress = "\(done)/\(paras.count)"
                }
                translating = false
                pageSheet = PageTranslation(title: web.pageTitle.isEmpty ? (url.host ?? url.absoluteString) : web.pageTitle, paragraphs: out, url: url)
            } catch {
                translating = false
                transError = error.localizedDescription
            }
        }
    }

    private func saveToShelf() {
        guard let url = web.currentURL else { return }
        saveToShelf(url, web.pageTitle)
    }

    private func saveToShelf(_ url: URL, _ title: String) {
        guard let novel = CustomNovelLink.makeNovel(from: url.absoluteString, title: title.isEmpty ? nil : title) else {
            saveError = "This page doesn't look like a novel link."
            return
        }
        if !library.isBookmarked(novel) { library.toggle(novel) }
        uiTranslator.enqueue([novel.title, novel.author], apiKey: settings.geminiKey)
        savedNovel = novel
        showSavedAlert = true
    }
}

// MARK: - Rescue Browser (open a blocked page in-app, verify it, hand it to the fetcher)

struct RescueTarget: Identifiable {
    let id = UUID()
    let url: URL
}

final class RescueBox: NSObject, ObservableObject, WKNavigationDelegate {
    weak var web: WKWebView?
    @Published var loading = true
    @Published var failed: String?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false; failed = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false; failed = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false; failed = error.localizedDescription
    }

    @MainActor
    func grab(onUse: @escaping (String, URL) -> Void) {
        guard let web else { return }
        let current = web.url ?? URL(fileURLWithPath: "/")
        web.evaluateJavaScript("document.documentElement.outerHTML") { obj, _ in
            let html = obj as? String ?? ""
            Task { @MainActor in
                await Fetcher.harvestCookies(from: .default())
                onUse(html, current)
            }
        }
    }
}

struct RescueWebView: UIViewRepresentable {
    let url: URL
    @ObservedObject var box: RescueBox

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        box.web = wv
        wv.customUserAgent = Fetcher.ua
        wv.navigationDelegate = box
        wv.isOpaque = true
        wv.backgroundColor = UIColor.systemBackground
        wv.allowsBackForwardNavigationGestures = true
        wv.load(URLRequest(url: url))
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct RescueBrowserSheet: View {
    let url: URL
    var onUse: (String, URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var box = RescueBox()
    @State private var grabbing = false

    var body: some View {
        NavigationStack {
            RescueWebView(url: url, box: box)
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    if box.loading && box.failed == nil {
                        ProgressView("Loading page…").tint(AnimeTheme.sakura)
                    } else if let failed = box.failed {
                        VStack(spacing: 10) {
                            Text("Couldn't load the page in the app browser.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Text(failed).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .padding()
                    }
                }
                .navigationTitle("Rescue Browser")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .navigation) {
                        Button {
                            UIApplication.shared.open(url)
                        } label: {
                            Image(systemName: "arrow.up.forward.app")
                        }
                        .accessibilityLabel("Open in Safari")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            grabbing = true
                            box.grab { html, pageURL in
                                onUse(html, pageURL)
                                grabbing = false
                                dismiss()
                            }
                        } label: {
                            Text(grabbing ? "Saving..." : "Use This Page")
                        }
                        .disabled(grabbing)
                    }
                }
        }
    }
}
