import Foundation

struct SiteCategory: Identifiable, Hashable {
    var name: String
    var path: String
    var id: String { path }
}

protocol NovelSource {
    var id: String { get }
    var name: String { get }
    var note: String { get }
    var supportsSearch: Bool { get }
    var categories: [SiteCategory] { get }
    func browse(category: SiteCategory?, page: Int) async throws -> [Novel]
    func search(_ query: String) async throws -> [Novel]
    func detail(of novel: Novel) async throws -> NovelDetail
    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText
}

// MARK: - 八八书吧 (88shuba.com)

final class Source88Shuba: NovelSource {
    let id = "shuba88"
    let name = "八八书吧"
    let note = "Big simplified-Chinese aggregator"
    let supportsSearch = false   // search sits behind a login wall
    let base = "https://www.88shuba.com"
    let categories = [
        SiteCategory(name: "推荐", path: "0"),
        SiteCategory(name: "玄幻魔法", path: "1"),
        SiteCategory(name: "武侠修真", path: "2"),
        SiteCategory(name: "都市言情", path: "3"),
        SiteCategory(name: "历史军事", path: "4"),
        SiteCategory(name: "侦探推理", path: "5"),
        SiteCategory(name: "网游动漫", path: "6"),
        SiteCategory(name: "女生耽美", path: "7"),
        SiteCategory(name: "其他小说", path: "8"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let cat = category?.path ?? "0"
        let html = try await Fetcher.getString("\(base)/sort-\(cat)-\(page).html", referer: base + "/")
        var out: [Novel] = []
        for (href, inner) in Fetcher.matches(html, "<a[^>]+href=\"/([a-z0-9]{6})/\"[^>]*>(.*?)</a>") {
            var lines = inner.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            lines = Fetcher.stripTags(lines)
            let parts = lines.split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
            guard let title = parts.first, title.count >= 2 else { continue }
            let blurb = parts.dropFirst().joined(separator: " ")
            if out.contains(where: { $0.url == "\(base)/\(href)/" }) { continue }
            out.append(Novel(source: id, url: "\(base)/\(href)/", title: title, author: "", blurb: String(blurb.prefix(160)), latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        n.title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? novel.title)
        if let a = Fetcher.firstGroup(html, "href=\"/author/[^\"]*\"[^>]*>([^<]{1,40})</a>") { n.author = Fetcher.clean(a) }
        var blurb = novel.blurb
        if let b = Fetcher.firstGroup(html, "(?:简介|簡介|内容简介)[：:]?</[^>]+>\\s*(?:<[^>]+>\\s*)*([^<]{20,400})") { blurb = Fetcher.clean(b) }
        if blurb.isEmpty, let b = Fetcher.firstGroup(html, "<div[^>]*class=\"[^\"]*intro[^\"]*\"[^>]*>(.*?)</div>") { blurb = Fetcher.clean(Fetcher.stripTags(b)) }

        // Chapter list: paginated at /index/<slug>/<page>/
        let slug = slugOf(novel.url)
        var chapters: [ChapterInfo] = []
        var pageIdx = 1
        var maxPage = 1
        var seen = Set<String>()
        while pageIdx <= maxPage && pageIdx <= 40 {
            let url = "\(base)/index/\(slug)/\(pageIdx)/"
            let page = (try? await Fetcher.getString(url, referer: novel.url)) ?? ""
            guard !page.isEmpty else { break }
            for (href, title) in Fetcher.matches(page, "<a[^>]+href=\"/\(slug)/([a-z0-9]+\\.html)\"[^>]*>([^<]+)</a>") {
                let full = "\(base)/\(slug)/\(href)"
                guard !seen.contains(full) else { continue }
                seen.insert(full)
                chapters.append(ChapterInfo(idx: 0, title: Fetcher.clean(title), url: full))
            }
            for p in Fetcher.matches(page, "href=\"/index/\(slug)/(\\d+)/\"").map({ $0.0 }) {
                if let v = Int(p), v > maxPage { maxPage = v }
            }
            if pageIdx == 1 && maxPage == 1 { break }
            pageIdx += 1
        }
        // Site lists newest first; sort by chapter number when titles carry one.
        chapters = Sites.sortChapters(chapters)
        for (i, _) in chapters.enumerated() { chapters[i].idx = i }
        return NovelDetail(novel: n, blurb: blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        var title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title)
        title = title.replacingOccurrences(of: "（第\\d+页）", with: "", options: .regularExpression)
        var paras: [String] = []
        for (_, b64) in Fetcher.matches(html, "qnfh\\('([A-Za-z0-9+/=]+)'\\)") {
            guard let data = Data(base64Encoded: b64),
                  let piece = String(data: data, encoding: .utf8) ?? String(data: data, encoding: Fetcher.gb18030) else { continue }
            for p in piece.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
                         .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                         .split(separator: "\n") {
                let t = Fetcher.clean(Fetcher.unescape(String(p)))
                if t.isEmpty || t.contains("请退出浏览器阅读模式") { continue }
                paras.append(t)
            }
        }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found") }
        return ChapterText(title: title, paragraphs: paras)
    }

    private func slugOf(_ url: String) -> String {
        let p = url.replacingOccurrences(of: base, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.split(separator: "/").first.map(String.init) ?? p
    }
}

// MARK: - UU看书 (uukanshu.cc)

final class SourceUukan: NovelSource {
    let id = "uukan"
    let name = "UU看书"
    let note = "Traditional Chinese, full search"
    let supportsSearch = true
    let base = "https://uukanshu.cc"
    let categories = [
        SiteCategory(name: "人气排行", path: "/top/allvisit_{PAGE}.html"),
        SiteCategory(name: "全本", path: "/quanben/{PAGE}.html"),
        SiteCategory(name: "书库", path: "/class_1_{PAGE}.html"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = (category?.path ?? "/top/allvisit_{PAGE}.html").replacingOccurrences(of: "{PAGE}", with: String(page))
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        return parseBoxes(html)
    }

    func search(_ query: String) async throws -> [Novel] {
        let html = try await Fetcher.getString(base + "/search",
                                              body: ["searchtype": "all", "searchkey": query, "action": "login"],
                                              referer: base + "/")
        return parseBoxes(html)
    }

    private func parseBoxes(_ html: String) -> [Novel] {
        var out: [Novel] = []
        for block in html.components(separatedBy: "bookbox").dropFirst() {
            guard let link = Fetcher.firstGroup(block, "href=\"([^\"]*/book/\\d+/)\"") else { continue }
            var title = ""
            if let nm = Fetcher.firstGroup(block, "class=\"bookname\"[^>]*>\\s*<a[^>]*>([^<]+)</a>") { title = Fetcher.clean(nm) }
            else if let t = Fetcher.firstGroup(block, "<a[^>]*href=\"[^\"]*/book/\\d+/\"[^>]*>([^<]{1,60})</a>") { title = Fetcher.clean(t) }
            guard !title.isEmpty else { continue }
            let author = Fetcher.firstGroup(block, "作者[:：]\\s*</span>\\s*([^<\\s]{1,30})").map(Fetcher.clean) ?? ""
            let latest = Fetcher.firstGroup(block, "更新到：</span>\\s*<a[^>]*>([^<]+)</a>").map(Fetcher.clean) ?? ""
            let blurb = Fetcher.firstGroup(block, "简介：</span>([^<]+)").map(Fetcher.clean) ?? ""
            if out.contains(where: { $0.url == link }) { continue }
            out.append(Novel(source: id, url: link, title: title, author: author, blurb: String(blurb.prefix(200)), latest: latest))
        }
        return out
    }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        n.title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? novel.title)
        if let a = Fetcher.firstGroup(html, "作者[:：]\\s*</[^>]+>\\s*(?:<[^>]+>)?([^<\\s]{1,30})") { n.author = Fetcher.clean(a) }
        var blurb = novel.blurb
        if let b = Fetcher.firstGroup(html, "(?:简介|簡介)[：:]?</[^>]+>\\s*(?:<[^>]+>\\s*)*([^<]{20,500})") { blurb = Fetcher.clean(b) }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=\"(/\(bookID(novel.url))/\\d+\\.html)\"[^>]*>([^<]+)</a>") {
            guard !seen.contains(href) else { continue }
            seen.insert(href)
            chapters.append(ChapterInfo(idx: 0, title: Fetcher.clean(title), url: base + href))
        }
        for (i, _) in chapters.enumerated() { chapters[i].idx = i }
        return NovelDetail(novel: n, blurb: blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title)
        guard let body = Fetcher.firstGroup(html, "class=\"readcotent[^\"]*\"[^>]*>(.*?)</div>") else {
            throw SourceError.badResponse("No chapter text found")
        }
        let paras = body
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<p[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .split(separator: "\n")
            .map { Fetcher.clean(Fetcher.unescape(String($0))) }
            .filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found") }
        return ChapterText(title: title, paragraphs: paras)
    }

    private func bookID(_ url: String) -> String {
        let m = url.range(of: "/book/(\\d+)", options: .regularExpression)
        return m.map { String(url[$0].dropFirst("/book/".count)) } ?? ""
    }
}

// MARK: - 努努书坊 (kanunu8.com) — classics and literary works

final class SourceKanunu: NovelSource {
    let id = "kanunu"
    let name = "努努书坊"
    let note = "Classics and literary works"
    let supportsSearch = false
    let base = "https://www.kanunu8.com"
    let categories = [
        SiteCategory(name: "玄幻奇幻", path: "/files/xunhuan/"),
        SiteCategory(name: "网络原创", path: "/files/yuanchuang/"),
        SiteCategory(name: "科幻", path: "/files/sf/"),
        SiteCategory(name: "穿越言情", path: "/files/yqxs/"),
        SiteCategory(name: "都市", path: "/files/dushi/"),
        SiteCategory(name: "武侠小说", path: "/wuxia/"),
        SiteCategory(name: "国内作家", path: "/files/chinese/"),
        SiteCategory(name: "外国文学", path: "/files/world/"),
        SiteCategory(name: "古代文学", path: "/files/old/"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        guard let cat = category ?? categories.first else { return [] }
        let path = cat.path.hasSuffix(".html") && page > 1
            ? cat.path.replacingOccurrences(of: ".html", with: "_\(page).html")
            : cat.path
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=\"(/book\\d*/[^\"]+/?|/book/[^\"]+/?)[\"'][^>]*>([^<]{2,60})</a>") {
            let t = Fetcher.clean(title)
            guard t.count >= 2 else { continue }
            if out.contains(where: { $0.url == base + href }) { continue }
            out.append(Novel(source: id, url: base + href, title: t, author: "", blurb: "", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        n.title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>")
            ?? Fetcher.firstGroup(html, "<title>(.*?)</title>")?.components(separatedBy: "_").first ?? novel.title)
        if let a = Fetcher.firstGroup(html, "href=\"/zj/\\d+\\.html\"[^>]*>([^<]+?)作品集</a>") { n.author = Fetcher.clean(a) }
        let bookBase = novel.url.hasSuffix("/") ? novel.url : novel.url + "/"
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=\"((?:\\d+)[a-z]?\\.html)\"[^>]*>([^<]{1,60})</a>") {
            let full = URL(string: bookBase)!.appendingPathComponent(href).absoluteString
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            chapters.append(ChapterInfo(idx: 0, title: Fetcher.clean(title), url: full))
        }
        for (i, _) in chapters.enumerated() { chapters[i].idx = i }
        return NovelDetail(novel: n, blurb: novel.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>")
            ?? Fetcher.firstGroup(html, "<title>(.*?)</title>")?.components(separatedBy: "_").first ?? chapter.title)
        var raw = Fetcher.firstGroup(html, "<p[^>]*>(.*?)</p>")
        if raw == nil || Fetcher.stripTags(raw!).count < 60 {
            raw = Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>")
        }
        guard let body = raw else { throw SourceError.badResponse("No chapter text found") }
        var cleaned = body
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        cleaned = Fetcher.stripTags(cleaned)
        let paras = cleaned.split(separator: "\n")
            .map { Fetcher.clean(Fetcher.unescape(String($0))) }
            .filter { !$0.isEmpty && $0.count > 1 }
            .filter { !$0.contains("努努书坊") && !$0.contains("版权所有") }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

enum Sites {
    static let all: [NovelSource] = [Source88Shuba(), SourceUukan(), SourceKanunu()]
    static func byID(_ id: String) -> NovelSource? { all.first { $0.id == id } }

    static func sortChapters(_ list: [ChapterInfo]) -> [ChapterInfo] {
        var numbered: [(Int, ChapterInfo)] = []
        var unnumbered: [ChapterInfo] = []
        for c in list {
            if let m = c.title.range(of: "第\\s*([0-9０-９]+)\\s*[章回节卷]", options: .regularExpression) {
                let digits = String(c.title[m]).filter { $0.isNumber || "０１２３４５６７８９".contains($0) }
                let ascii = digits.map { d -> Character in
                    let scalars = "０１２３４５６７８９"
                    if let i = scalars.firstIndex(of: d) { return Array(scalars)[scalars.distance(from: scalars.startIndex, to: i)] }
                    return d
                }
                if let v = Int(String(ascii)) { numbered.append((v, c)); continue }
            }
            unnumbered.append(c)
        }
        if numbered.count >= list.count / 2 {
            numbered.sort { $0.0 < $1.0 }
            return numbered.map { $0.1 } + unnumbered
        }
        return list.reversed()
    }
}
