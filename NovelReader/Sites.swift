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
    var language: String { get }   // "CN", "JP", "KR", "WEB"
    var supportsSearch: Bool { get }
    var categories: [SiteCategory] { get }
    func browse(category: SiteCategory?, page: Int) async throws -> [Novel]
    func search(_ query: String) async throws -> [Novel]
    func detail(of novel: Novel) async throws -> NovelDetail
    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText
}

// MARK: - CN: 八八书吧 (88shuba.com — fixed mirror + flexible parsing)

final class Source88Shuba: NovelSource {
    let id = "shuba88"
    let name = "八八书吧"
    let note = "Chinese · Simplified aggregator"
    let language = "CN"
    let supportsSearch = false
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
        let urls = [
            "\(base)/sort-\(cat)-\(page).html",
            "\(base)/sort/\(cat)/\(page)/",
            "\(base)/"
        ]
        var lastError: Error = SourceError.badResponse("No novels found on 88shuba")
        for url in urls {
            do {
                let html = try await Fetcher.getString(url, referer: base + "/")
                let parsed = parseList(html)
                if !parsed.isEmpty { return parsed }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func parseList(_ html: String) -> [Novel] {
        var out: [Novel] = []
        let patterns = [
            "<a[^>]+href=[\"'](?:https?://[^\"']+)?/([a-z0-9]{5,12})/?[\"'][^>]*>(.*?)</a>",
            "<a[^>]+href=[\"'](?:https?://[^\"']+)?/book/(\\d+)/?[\"'][^>]*>(.*?)</a>"
        ]
        for pattern in patterns {
            for (href, inner) in Fetcher.matches(html, pattern) {
                let lines = Fetcher.stripTags(inner)
                let parts = lines.split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
                guard let title = parts.first, title.count >= 2, !title.contains("首页"), !title.contains("排行") else { continue }
                let blurb = parts.dropFirst().joined(separator: " ")
                let fullURL = pattern.contains("/book/") ? "\(base)/book/\(href)/" : "\(base)/\(href)/"
                if out.contains(where: { $0.url == fullURL }) { continue }
                out.append(Novel(source: id, url: fullURL, title: title, author: "", blurb: String(blurb.prefix(160)), latest: ""))
            }
            if !out.isEmpty { break }
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        n.title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? novel.title)
        if let a = Fetcher.firstGroup(html, "href=[\"']/author/[^\"']*[\"'][^>]*>([^<]{1,40})</a>") { n.author = Fetcher.clean(a) }
        var blurb = novel.blurb
        if let b = Fetcher.firstGroup(html, "(?:简介|簡介|内容简介)[：:]?</[^>]+>\\s*(?:<[^>]+>\\s*)*([^<]{20,400})") { blurb = Fetcher.clean(b) }
        if blurb.isEmpty, let b = Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*intro[^\"']*[\"'][^>]*>(.*?)</div>") { blurb = Fetcher.clean(Fetcher.stripTags(b)) }

        let slug = slugOf(novel.url)
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](?:https?://[^\"']+)?/\(slug)/([a-z0-9]+\\.html)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            let full = "\(base)/\(slug)/\(href)"
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            chapters.append(ChapterInfo(idx: 0, title: cleanTitle, url: full))
        }
        if chapters.isEmpty {
            let page = (try? await Fetcher.getString("\(base)/index/\(slug)/1/", referer: novel.url)) ?? ""
            for (href, title) in Fetcher.matches(page, "<a[^>]+href=[\"'](?:https?://[^\"']+)?/\(slug)/([a-z0-9]+\\.html)[\"'][^>]*>(.*?)</a>") {
                let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
                guard !cleanTitle.isEmpty else { continue }
                let full = "\(base)/\(slug)/\(href)"
                guard !seen.contains(full) else { continue }
                seen.insert(full)
                chapters.append(ChapterInfo(idx: 0, title: cleanTitle, url: full))
            }
        }
        chapters = Sites.sortChapters(chapters)
        if SmartParse.needsAIOrder(chapters) {
            chapters = await SmartParse.aiOrder(chapters)
        }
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
            for p in Fetcher.stripTags(piece).split(separator: "\n") {
                let t = Fetcher.clean(String(p))
                if t.isEmpty || t.contains("请退出浏览器阅读模式") { continue }
                paras.append(t)
            }
        }
        if paras.isEmpty, let body = Fetcher.firstGroup(html, "<div[^>]*id=[\"']content[\"'][^>]*>(.*?)</div>") {
            paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
        }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found") }
        return ChapterText(title: title, paragraphs: paras)
    }

    private func slugOf(_ url: String) -> String {
        let p = url.replacingOccurrences(of: base, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.split(separator: "/").first.map(String.init) ?? p
    }
}

// MARK: - CN: UU看书 (uukanshu.cc)

final class SourceUukan: NovelSource {
    let id = "uukan"
    let name = "UU看书"
    let note = "Chinese · Traditional, full search"
    let language = "CN"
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
            guard let rawLink = Fetcher.firstGroup(block, "href=[\"']([^\"']*/book/\\d+/?)[\"']") else { continue }
            let link = rawLink.hasPrefix("http") ? rawLink : base + (rawLink.hasPrefix("/") ? rawLink : "/" + rawLink)
            var title = ""
            if let nm = Fetcher.firstGroup(block, "class=[\"']bookname[\"'][^>]*>\\s*<a[^>]*>(.*?)</a>") { title = Fetcher.clean(Fetcher.stripTags(nm)) }
            else if let t = Fetcher.firstGroup(block, "<a[^>]*href=[\"'][^\"']*/book/\\d+/?[\"'][^>]*>(.*?)</a>") { title = Fetcher.clean(Fetcher.stripTags(t)) }
            guard !title.isEmpty else { continue }
            let author = Fetcher.firstGroup(block, "作者[:：]\\s*</span>\\s*([^<\\s]{1,30})").map(Fetcher.clean) ?? ""
            let latest = Fetcher.firstGroup(block, "更新到：</span>\\s*<a[^>]*>(.*?)</a>").map { Fetcher.clean(Fetcher.stripTags($0)) } ?? ""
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
        let bID = bookID(novel.url)
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        let pattern = bID.isEmpty
            ? "<a[^>]+href=[\"']((?:https?://[^\"']+)?/book/\\d+/\\d+\\.html)[\"'][^>]*>(.*?)</a>"
            : "<a[^>]+href=[\"']((?:https?://[^\"']+)?/book/\(bID)/\\d+\\.html)[\"'][^>]*>(.*?)</a>"
        for (href, title) in Fetcher.matches(html, pattern) {
            let full = href.hasPrefix("http") ? href : base + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: 0, title: cleanTitle, url: full))
        }
        for (i, _) in chapters.enumerated() { chapters[i].idx = i }
        return NovelDetail(novel: n, blurb: blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title)
        guard let body = Fetcher.firstGroup(html, "class=[\"']readcotent[^\"']*[\"'][^>]*>(.*?)</div>") else {
            throw SourceError.badResponse("No chapter text found")
        }
        let paras = Fetcher.stripTags(body)
            .split(separator: "\n")
            .map { Fetcher.clean(String($0)) }
            .filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found") }
        return ChapterText(title: title, paragraphs: paras)
    }

    private func bookID(_ url: String) -> String {
        let m = url.range(of: "/book/(\\d+)", options: .regularExpression)
        return m.map { String(url[$0].dropFirst("/book/".count)) } ?? ""
    }
}

// MARK: - CN: 努努书坊 (kanunu8.com)

final class SourceKanunu: NovelSource {
    let id = "kanunu"
    let name = "努努书坊"
    let note = "Chinese · Classics & literary works"
    let language = "CN"
    let supportsSearch = false
    let base = "https://www.kanunu8.com"
    let categories = [
        SiteCategory(name: "玄幻奇幻", path: "/files/xunhuan/"),
        SiteCategory(name: "网络原创", path: "/files/yuanchuang/"),
        SiteCategory(name: "科幻", path: "/files/sf/"),
        SiteCategory(name: "穿越言情", path: "/files/yqxs/"),
        SiteCategory(name: "都市", path: "/files/dushi/"),
        SiteCategory(name: "武侠小说", path: "/wuxia/"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        guard let cat = category ?? categories.first else { return [] }
        let path = cat.path.hasSuffix(".html") && page > 1
            ? cat.path.replacingOccurrences(of: ".html", with: "_\(page).html")
            : cat.path
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/book\\d*/[^\"']+/?|/book/[^\"']+/?)[\"'][^>]*>([^<]{2,60})</a>") {
            let t = Fetcher.clean(title)
            guard t.count >= 2 else { continue }
            let full = base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: t, author: "", blurb: "", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        n.title = Fetcher.clean(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>")
            ?? Fetcher.firstGroup(html, "<title>(.*?)</title>")?.components(separatedBy: "_").first ?? novel.title)
        if let a = Fetcher.firstGroup(html, "href=[\"']/zj/\\d+\\.html[\"'][^>]*>([^<]+?)作品集</a>") { n.author = Fetcher.clean(a) }
        let bookBase = novel.url.hasSuffix("/") ? novel.url : novel.url + "/"
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:\\d+)[a-z]?\\.html)[\"'][^>]*>([^<]{1,60})</a>") {
            guard let baseURL = URL(string: bookBase) else { continue }
            let full = baseURL.appendingPathComponent(href).absoluteString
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
        let paras = Fetcher.stripTags(body)
            .split(separator: "\n")
            .map { Fetcher.clean(String($0)) }
            .filter { !$0.isEmpty && $0.count > 1 }
            .filter { !$0.contains("努努书坊") && !$0.contains("版权所有") }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - CN: SF轻小说 (book.sfacg.com — anime light novels)

final class SourceSFACG: NovelSource {
    let id = "sfacg"
    let name = "SF轻小说"
    let note = "Chinese · Anime & light novels"
    let language = "CN"
    let supportsSearch = false
    let base = "https://book.sfacg.com"
    let categories = [
        SiteCategory(name: "全部轻小说", path: "/List/default.aspx?tid=21&PageIndex={PAGE}"),
        SiteCategory(name: "玄幻", path: "/List/default.aspx?tid=22&PageIndex={PAGE}"),
        SiteCategory(name: "校园", path: "/List/default.aspx?tid=24&PageIndex={PAGE}"),
        SiteCategory(name: "科幻", path: "/List/default.aspx?tid=25&PageIndex={PAGE}"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = (category?.path ?? "/List/default.aspx?tid=21&PageIndex={PAGE}").replacingOccurrences(of: "{PAGE}", with: String(page))
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/Novel/\\d+/?)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "SFACG", blurb: "", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let h1 = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") { n.title = Fetcher.clean(Fetcher.stripTags(h1)) }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/Novel/\\d+/\\d+/\\d+/?)[\"'][^>]*>(.*?)</a>") {
            let full = base + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<div[^>]*id=[\"']ChapterBody[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>") ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw SourceError.badResponse("No free text found (may be VIP/image-only).") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - JP: 小説家になろう / Shōsetsuka ni Narō (syosetu.com)

final class SourceSyosetu: NovelSource {
    let id = "syosetu"
    let name = "小説家になろう"
    let note = "Japanese · Free web novels & isekai"
    let language = "JP"
    let supportsSearch = true
    let base = "https://yomou.syosetu.com"
    let categories = [
        SiteCategory(name: "総合ランキング", path: "/rank/list/type/daily_total/"),
        SiteCategory(name: "異世界〔恋愛〕", path: "/rank/genrelist/type/daily_101/"),
        SiteCategory(name: "ハイファンタジー", path: "/rank/genrelist/type/daily_201/"),
        SiteCategory(name: "ローファンタジー", path: "/rank/genrelist/type/daily_202/"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = category?.path ?? "/rank/list/type/daily_total/"
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        return parseList(html)
    }

    func search(_ query: String) async throws -> [Novel] {
        let encoded = Fetcher.urlEncode(query)
        let html = try await Fetcher.getString("\(base)/search.php?word=\(encoded)&order=hyoka", referer: base + "/")
        return parseList(html)
    }

    private func parseList(_ html: String) -> [Novel] {
        var out: [Novel] = []
        for (url, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](https://ncode\\.syosetu\\.com/n[a-z0-9]+/?)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let normalized = url.hasSuffix("/") ? url : url + "/"
            if out.contains(where: { $0.url == normalized }) { continue }
            out.append(Novel(source: id, url: normalized, title: cleanTitle, author: "Syosetu", blurb: "", latest: ""))
        }
        return out
    }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let t = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") { n.title = Fetcher.clean(Fetcher.stripTags(t)) }
        if let b = Fetcher.firstGroup(html, "<div[^>]*id=[\"']novel_ex[\"'][^>]*>(.*?)</div>") { n.blurb = Fetcher.clean(Fetcher.stripTags(b)) }
        let code = URL(string: novel.url)?.lastPathComponent ?? ""
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/\(code)/\\d+/?)[\"'][^>]*>(.*?)</a>") {
            let full = "https://ncode.syosetu.com" + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        if chapters.isEmpty {
            chapters.append(ChapterInfo(idx: 0, title: n.title, url: novel.url))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(
            Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>")
            ?? Fetcher.firstGroup(html, "class=[\"']novel_subtitle[\"'][^>]*>(.*?)</p>")
            ?? chapter.title
        ))
        let body = Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*js-novel-text[^\"']*[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<div[^>]*id=[\"']novel_honbun[\"'][^>]*>(.*?)</div>")
            ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found on Syosetu.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - JP: カクヨム / Kakuyomu (kakuyomu.jp)

final class SourceKakuyomu: NovelSource {
    let id = "kakuyomu"
    let name = "カクヨム"
    let note = "Japanese · Free web fiction & fantasy"
    let language = "JP"
    let supportsSearch = true
    let base = "https://kakuyomu.jp"
    let categories = [
        SiteCategory(name: "総合ランキング", path: "/rankings/all/daily"),
        SiteCategory(name: "異世界ファンタジー", path: "/rankings/fantasy/daily"),
        SiteCategory(name: "恋愛", path: "/rankings/romance/daily"),
        SiteCategory(name: "SF", path: "/rankings/sf/daily"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = category?.path ?? "/rankings/all/daily"
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        return parseList(html)
    }

    func search(_ query: String) async throws -> [Novel] {
        let encoded = Fetcher.urlEncode(query)
        let html = try await Fetcher.getString("\(base)/search?q=\(encoded)", referer: base + "/")
        return parseList(html)
    }

    private func parseList(_ html: String) -> [Novel] {
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/works/\\d+)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "Kakuyomu", blurb: "", latest: ""))
        }
        return out
    }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let t = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") { n.title = Fetcher.clean(Fetcher.stripTags(t)) }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/works/\\d+/episodes/\\d+)[\"'][^>]*>(.*?)</a>") {
            let full = base + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<p[^>]*class=[\"'][^\"']*widget-episodeTitle[^\"']*[\"'][^>]*>(.*?)</p>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*widget-episodeBody[^\"']*[\"'][^>]*>(.*?)</div>") ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found on Kakuyomu.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - KR: BookToki (Korean free web novel aggregator)

final class SourceBookToki: NovelSource {
    let id = "booktoki"
    let name = "북토끼 (BookToki)"
    let note = "Korean · Free web novels"
    let language = "KR"
    let supportsSearch = true
    let base = "https://booktoki468.com"
    let categories = [
        SiteCategory(name: "전체", path: "/novel"),
        SiteCategory(name: "판타지", path: "/novel?sst=as_update&sod=desc&sca=%ED%8C%90%ED%83%80%EC%A7%80"),
        SiteCategory(name: "현대판타지", path: "/novel?sst=as_update&sod=desc&sca=%ED%98%84%EB%8C%80%ED%8C%90%ED%83%80%EC%A7%80"),
        SiteCategory(name: "무협", path: "/novel?sst=as_update&sod=desc&sca=%EB%AC%B4%ED%98%91"),
        SiteCategory(name: "로맨스", path: "/novel?sst=as_update&sod=desc&sca=%EB%A1%9C%EB%A7%A8%EC%8A%A4"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = category?.path ?? "/novel"
        let sep = path.contains("?") ? "&" : "?"
        let html = try await Fetcher.getString("\(base)\(path)\(sep)p=\(page)", referer: base + "/")
        return parseList(html)
    }

    func search(_ query: String) async throws -> [Novel] {
        let encoded = Fetcher.urlEncode(query)
        let html = try await Fetcher.getString("\(base)/novel?stx=\(encoded)", referer: base + "/")
        return parseList(html)
    }

    private func parseList(_ html: String) -> [Novel] {
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?/novel/\\d+[^\"']*)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = href.hasPrefix("http") ? href : base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "BookToki", blurb: "", latest: ""))
        }
        return out
    }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let t = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") { n.title = Fetcher.clean(Fetcher.stripTags(t)) }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?/novel/\\d+[^\"']*)[\"'][^>]*>(.*?)</a>") {
            let full = href.hasPrefix("http") ? href : base + href
            guard full != novel.url, !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<div[^>]*id=[\"']novel_content[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<article[^>]*>(.*?)</article>")
            ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { !$0.isEmpty }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found on BookToki.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - KR: 카카오페이지 (page.kakao.com — free wait-for-free preview)

final class SourceKakaoPage: NovelSource {
    let id = "kakaopage"
    let name = "카카오페이지"
    let note = "Korean · Free & wait-for-free web novels"
    let language = "KR"
    let supportsSearch = false
    let base = "https://page.kakao.com"
    let categories = [
        SiteCategory(name: "웹소설 홈", path: "/menu/10011/screen/84"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = category?.path ?? "/menu/10011/screen/84"
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"'](/content/\\d+)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "KakaoPage", blurb: "", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let t = Fetcher.firstGroup(html, "<title[^>]*>(.*?)</title>") { n.title = Fetcher.clean(Fetcher.stripTags(t)) }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: [ChapterInfo(idx: 0, title: n.title, url: novel.url)])
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<title[^>]*>(.*?)</title>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>") ?? html
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { $0.count >= 2 }
        guard !paras.isEmpty else { throw SourceError.badResponse("No readable text found on KakaoPage.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - Custom URL Source

enum CustomNovelLink {
    static func makeNovel(from rawURL: String, title: String? = nil) -> Novel? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            ? trimmed
            : "https://" + trimmed
        guard let url = URL(string: normalized), let host = url.host?.lowercased() else { return nil }

        let sourceID: String
        if host.contains("88shuba") {
            sourceID = "shuba88"
        } else if host.contains("uukanshu") {
            sourceID = "uukan"
        } else if host.contains("kanunu") {
            sourceID = "kanunu"
        } else if host.contains("sfacg") {
            sourceID = "sfacg"
        } else if host.contains("syosetu") {
            sourceID = "syosetu"
        } else if host.contains("kakuyomu") {
            sourceID = "kakuyomu"
        } else if host.contains("booktoki") {
            sourceID = "booktoki"
        } else if host.contains("kakao") {
            sourceID = "kakaopage"
        } else if host.contains("twkan") {
            sourceID = "twkan"
        } else if host.contains("myrics") {
            sourceID = "myrics"
        } else if host.contains("novelhub") {
            sourceID = "novelhubvn"
        } else {
            sourceID = "custom"
        }

        let fallbackTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? host : url.lastPathComponent)

        return Novel(
            source: sourceID,
            url: normalized,
            title: fallbackTitle,
            author: host,
            blurb: "Added via direct novel link.",
            latest: ""
        )
    }
}

final class SourceCustomURL: NovelSource {
    let id = "custom"
    let name = "Web Link"
    let note = "Direct novel or chapter URL"
    let language = "WEB"
    let supportsSearch = false
    let categories: [SiteCategory] = []

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] { [] }
    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: novel.url)
        var n = novel
        if let h1 = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") {
            let cleaned = Fetcher.clean(Fetcher.stripTags(h1))
            if !cleaned.isEmpty { n.title = cleaned }
        } else if let t = Fetcher.firstGroup(html, "<title[^>]*>(.*?)</title>") {
            let cleaned = Fetcher.clean(Fetcher.stripTags(t))
            if !cleaned.isEmpty { n.title = cleaned }
        }
        let aiChapters = await SmartParse.customChapters(fromHTML: html, pageURL: novel.url)
        if aiChapters.count >= 3 {
            return NovelDetail(novel: n, blurb: n.blurb, chapters: aiChapters)
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: [ChapterInfo(idx: 0, title: n.title, url: novel.url)])
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(
            Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>")
            ?? Fetcher.firstGroup(html, "<title[^>]*>(.*?)</title>")
            ?? chapter.title
        ))

        let body = Fetcher.firstGroup(html, "<article[^>]*>(.*?)</article>")
            ?? Fetcher.firstGroup(html, "<div[^>]*id=[\"']content[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*(?:readcotent|chapter-content|content)[^\"']*[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>")
            ?? html

        let paras = Fetcher.stripTags(body)
            .split(separator: "\n")
            .map { Fetcher.clean(String($0)) }
            .filter { $0.count >= 2 }

        if paras.isEmpty, let aiText = await SmartParse.extractChapterText(fromHTML: html) {
            let aiLines = aiText.split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { $0.count >= 2 }
            if !aiLines.isEmpty {
                return ChapterText(title: title, paragraphs: aiLines)
            }
        }
        guard !paras.isEmpty else {
            throw SourceError.badResponse("No readable text found at this link.")
        }
        return ChapterText(title: title, paragraphs: paras)
    }
}


// MARK: - TW: TWKan (twkan.com — Traditional Chinese fiction)

final class SourceTWKan: NovelSource {
    let id = "twkan"
    let name = "台灣小說網"
    let note = "Taiwanese · Traditional Chinese web fiction"
    let language = "TW"
    let supportsSearch = false
    let base = "https://twkan.com"
    let categories = [
        SiteCategory(name: "全部小說", path: "/novels/class/0_1.html"),
        SiteCategory(name: "玄幻奇幻", path: "/novels/class/1_1.html"),
        SiteCategory(name: "武俠仙俠", path: "/novels/class/2_1.html"),
        SiteCategory(name: "都市言情", path: "/novels/class/3_1.html"),
        SiteCategory(name: "遊戲競技", path: "/novels/class/6_1.html"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let basePath = category?.path ?? "/novels/class/0_1.html"
        let path = basePath.replacingOccurrences(of: "_1.html", with: "_\(page).html")
        let html = try await Fetcher.getString(base + path, referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?/book/\\d+\\.html)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = href.hasPrefix("http") ? href : base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "TWKan", blurb: "", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let h1 = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") {
            n.title = Fetcher.clean(Fetcher.stripTags(h1))
        }
        if let b = Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*navtxt[^\"']*[\"'][^>]*>(.*?)</div>") {
            n.blurb = Fetcher.clean(Fetcher.stripTags(b))
        }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?/txt/\\d+/\\d+)[\"'][^>]*>(.*?)</a>") {
            let full = href.hasPrefix("http") ? href : base + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        if chapters.isEmpty {
            chapters.append(ChapterInfo(idx: 0, title: n.title, url: novel.url))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*txtnav[^\"']*[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<div[^>]*id=[\"']content[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>")
            ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { $0.count >= 2 }
        guard !paras.isEmpty else { throw SourceError.badResponse("No chapter text found on TWKan.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - TW (18+): Myrics (myrics.com — Traditional Chinese adult/mature fiction)

final class SourceMyrics: NovelSource {
    let id = "myrics"
    let name = "Myrics (18+)"
    let note = "Taiwanese · Adult & mature web fiction"
    let language = "TW"
    let supportsSearch = false
    let base = "https://www.myrics.com"
    let categories = [
        SiteCategory(name: "全部小說", path: "/novels"),
        SiteCategory(name: "最新更新", path: "/novels?sort=updated"),
        SiteCategory(name: "熱門排行", path: "/novels?sort=popular"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = category?.path ?? "/novels"
        let sep = path.contains("?") ? "&" : "?"
        let html = try await Fetcher.getString("\(base)\(path)\(sep)page=\(page)", referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?/novels/\\d+[^\"']*)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = href.hasPrefix("http") ? href : base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "Myrics", blurb: "18+ / Mature", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let h1 = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") {
            n.title = Fetcher.clean(Fetcher.stripTags(h1))
        }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?/chapters/\\d+[^\"']*)[\"'][^>]*>(.*?)</a>") {
            let full = href.hasPrefix("http") ? href : base + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        if chapters.isEmpty {
            chapters.append(ChapterInfo(idx: 0, title: n.title, url: novel.url))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<article[^>]*>(.*?)</article>")
            ?? Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*content[^\"']*[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>")
            ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { $0.count >= 2 }
        guard !paras.isEmpty else { throw SourceError.badResponse("No readable text found on Myrics.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

// MARK: - VN: NovelHub (novelhub.vn — Vietnamese web fiction)

final class SourceNovelHubVN: NovelSource {
    let id = "novelhubvn"
    let name = "NovelHub VN"
    let note = "Vietnamese · Tiên hiệp, huyền huyễn, light novel"
    let language = "VN"
    let supportsSearch = false
    let base = "https://novelhub.vn"
    let categories = [
        SiteCategory(name: "Trang chủ", path: "/"),
        SiteCategory(name: "Tiên hiệp", path: "/the-loai/tien-hiep"),
        SiteCategory(name: "Huyền huyễn", path: "/the-loai/huyen-huyen"),
        SiteCategory(name: "Ngôn tình", path: "/the-loai/ngon-tinh"),
        SiteCategory(name: "Light Novel", path: "/the-loai/light-novel"),
    ]

    func browse(category: SiteCategory?, page: Int) async throws -> [Novel] {
        let path = category?.path ?? "/"
        let url = page > 1 ? "\(base)\(path)?page=\(page)" : "\(base)\(path)"
        let html = try await Fetcher.getString(url, referer: base + "/")
        var out: [Novel] = []
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?(?:truyen|novel)/[a-z0-9-]+/?)[\"'][^>]*>(.*?)</a>") {
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard cleanTitle.count >= 2 else { continue }
            let full = href.hasPrefix("http") ? href : base + href
            if out.contains(where: { $0.url == full }) { continue }
            out.append(Novel(source: id, url: full, title: cleanTitle, author: "NovelHub VN", blurb: "", latest: ""))
        }
        return out
    }

    func search(_ query: String) async throws -> [Novel] { throw SourceError.searchUnavailable }

    func detail(of novel: Novel) async throws -> NovelDetail {
        let html = try await Fetcher.getString(novel.url, referer: base + "/")
        var n = novel
        if let h1 = Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") {
            n.title = Fetcher.clean(Fetcher.stripTags(h1))
        }
        var chapters: [ChapterInfo] = []
        var seen = Set<String>()
        for (href, title) in Fetcher.matches(html, "<a[^>]+href=[\"']((?:https?://[^\"']+)?(?:truyen|novel)/[a-z0-9-]+/chuong-[^\"']+)[\"'][^>]*>(.*?)</a>") {
            let full = href.hasPrefix("http") ? href : base + href
            guard !seen.contains(full) else { continue }
            seen.insert(full)
            let cleanTitle = Fetcher.clean(Fetcher.stripTags(title))
            guard !cleanTitle.isEmpty else { continue }
            chapters.append(ChapterInfo(idx: chapters.count, title: cleanTitle, url: full))
        }
        if chapters.isEmpty {
            chapters.append(ChapterInfo(idx: 0, title: n.title, url: novel.url))
        }
        return NovelDetail(novel: n, blurb: n.blurb, chapters: chapters)
    }

    func chapterText(_ chapter: ChapterInfo, bookURL: String) async throws -> ChapterText {
        let html = try await Fetcher.getString(chapter.url, referer: bookURL)
        let title = Fetcher.clean(Fetcher.stripTags(Fetcher.firstGroup(html, "<h1[^>]*>(.*?)</h1>") ?? chapter.title))
        let body = Fetcher.firstGroup(html, "<article[^>]*>(.*?)</article>")
            ?? Fetcher.firstGroup(html, "<div[^>]*class=[\"'][^\"']*(?:chapter-content|content)[^\"']*[\"'][^>]*>(.*?)</div>")
            ?? Fetcher.firstGroup(html, "<body[^>]*>(.*?)</body>")
            ?? ""
        let paras = Fetcher.stripTags(body).split(separator: "\n").map { Fetcher.clean(String($0)) }.filter { $0.count >= 2 }
        guard !paras.isEmpty else { throw SourceError.badResponse("No readable text found on NovelHub VN.") }
        return ChapterText(title: title, paragraphs: paras)
    }
}

enum Sites {
    static let all: [NovelSource] = [
        Source88Shuba(),
        SourceUukan(),
        SourceKanunu(),
        SourceSFACG(),
        SourceSyosetu(),
        SourceKakuyomu(),
        SourceBookToki(),
        SourceKakaoPage(),
        SourceTWKan(),
        SourceMyrics(),
        SourceNovelHubVN()
    ]
    static let custom = SourceCustomURL()

    static func byID(_ id: String) -> NovelSource? {
        id == "custom" ? custom : all.first { $0.id == id }
    }

    static func sortChapters(_ list: [ChapterInfo]) -> [ChapterInfo] {
        let fullWidth = Array("０１２３４５６７８９")
        let asciiDigits = Array("0123456789")
        var numbered: [(Int, ChapterInfo)] = []
        var unnumbered: [ChapterInfo] = []

        for c in list {
            if let m = c.title.range(of: "第\\s*([0-9０-９]+)\\s*[章回节卷話]", options: .regularExpression) {
                let converted = String(c.title[m]).compactMap { ch -> Character? in
                    if let idx = fullWidth.firstIndex(of: ch) { return asciiDigits[idx] }
                    if ch.isASCII && ch.isNumber { return ch }
                    return nil
                }
                if let v = Int(String(converted)) {
                    numbered.append((v, c))
                    continue
                }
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
// Round 9b: homepage URL for the open-site rescue browser (not all
// sources have a fixed base, so it is keyed off the source id here).
extension NovelSource {
    var siteBase: String? {
        switch id {
        case "shuba88": return "https://www.88shuba.com"
        case "uukan": return "https://uukanshu.cc"
        case "kanunu": return "https://www.kanunu8.com"
        case "sfacg": return "https://book.sfacg.com"
        case "syosetu": return "https://yomou.syosetu.com"
        case "kakuyomu": return "https://kakuyomu.jp"
        case "booktoki": return "https://booktoki468.com"
        case "kakaopage": return "https://page.kakao.com"
        case "twkan": return "https://twkan.com"
        case "myrics": return "https://www.myrics.com"
        case "novelhubvn": return "https://novelhub.vn"
        default: return nil
        }
    }
}
