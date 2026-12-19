import Foundation
import PDFKit
import ZIPFoundation

/// 统一解析入口：按扩展名分发（D-04 第一波 / D-13 第二波）。
/// 解不了的特性抛 unsupportedFeature 写明原因，绝不假装支持。
/// - Parameter workDir: 该书的沙盒目录（漫画图片页解到 workDir/pages/）
enum BookParser {
    static func parse(url: URL, workDir: URL) throws -> ParsedBook {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "txt": return try TXTParser.parse(url: url)
        case "epub": return try EPUBParser.parse(url: url)
        case "fb2": return try FB2Parser.parse(url: url)
        case "html", "htm": return try HTMLParser.parse(url: url)
        case "pdf": return try PDFParser.parse(url: url)
        case "cbz": return try CBZParser.parse(url: url, workDir: workDir)
        case "docx": return try DOCXParser.parse(url: url)
        case "rtf": return try RTFParser.parse(url: url)
        case "mobi", "azw", "azw3", "prc": return try MOBIParser.parse(url: url)
        case "cbt": return try CBTParser.parse(url: url, workDir: workDir)
        case "cbr", "rar": return try RARParser.parse(url: url, workDir: workDir)
        case "zip": return try ZIPContainerParser.parseComic(url: url, workDir: workDir)
        case "umd": return try UMDParser.parse(url: url)
        case "chm": return try CHMParser.parse(url: url)
        case "djvu": return try DJVUParser.parse(url: url, workDir: workDir)
        case "doc": return try DOCParser.parse(url: url)
        default: throw ParseError.unknownFormat(ext)
        }
    }

    static func fallbackTitle(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}

// MARK: - 文本工具

enum TextCleaner {
    static func decodeEntities(_ s: String) -> String {
        var r = s
        let map = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
                   "&apos;": "'", "&#39;": "'", "&nbsp;": " ", "&hellip;": "…",
                   "&mdash;": "—", "&ldquo;": "“", "&rdquo;": "”"]
        for (k, v) in map { r = r.replacingOccurrences(of: k, with: v) }
        // 数字实体 &#12345; / &#x4e2d;
        if let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|\\d+);") {
            let ns = r as NSString
            var out = ""
            var last = 0
            for m in regex.matches(in: r, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let code = ns.substring(with: m.range(at: 1))
                let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
                if let value, let scalar = UnicodeScalar(value) { out.append(Character(scalar)) }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            r = out
        }
        return r
    }

    static func stripTags(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?is)<head.*?</head>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<title.*?</title>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<script.*?</script>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<style.*?</style>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(s)
    }

    /// 从 XHTML/HTML 抽段落：p/h1-h6/div/li 块级切分
    static func paragraphs(fromHTML html: String) -> [String] {
        var s = html
        s = s.replacingOccurrences(of: "(?is)<script.*?</script>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<style.*?</style>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|h[1-6]|li|blockquote|section|article)>",
                                   with: "\n\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        let text = stripTags(s)
        return text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let range = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - TXT

enum TXTParser {
    static func parse(url: URL) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        guard let text = decode(data) else { throw ParseError.corrupt("TXT 编码无法识别") }
        let chapters = splitChapters(text)
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: BookParser.fallbackTitle(url), author: "", chapters: chapters)
    }

    /// 编码探测：UTF-8 → GB18030（覆盖 GBK）→ Big5
    static func decode(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: gb)) { return s }
        let big5 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: big5)) { return s }
        return nil
    }

    private static let chapterPattern =
        "^\\s*(第[0-9零一二三四五六七八九十百千两万]+[章回节卷篇][^\\n]{0,40}|Chapter\\s+\\d+[^\\n]{0,40}|序章|楔子|尾声|后记|番外[^\\n]{0,30})\\s*$"

    static func splitChapters(_ text: String) -> [Chapter] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let regex = try? NSRegularExpression(pattern: chapterPattern, options: [.anchorsMatchLines])
        var chapters: [Chapter] = []
        var title = "正文"
        var paragraphs: [String] = []
        var sawChapterTitle = false

        func flush() {
            let body = paragraphs.filter { !$0.isEmpty }
            guard !body.isEmpty || sawChapterTitle else { return }
            chapters.append(Chapter(index: chapters.count, title: title, paragraphs: body))
        }

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let isTitle = regex?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
                && line.count <= 50
            if isTitle {
                flush()
                title = line
                paragraphs = []
                sawChapterTitle = true
            } else {
                paragraphs.append(line)
            }
        }
        flush()
        // 全文无章节标题时切成单章，避免空书
        if chapters.isEmpty {
            let body = normalized.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !body.isEmpty { chapters = [Chapter(index: 0, title: "正文", paragraphs: body)] }
        }
        return chapters
    }
}

// MARK: - EPUB

enum EPUBParser {
    static func parse(url: URL) throws -> ParsedBook {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ParseError.corrupt("EPUB 不是有效的 ZIP") }

        func entryText(_ path: String) -> String? {
            guard let entry = archive[path] else { return nil }
            var data = Data()
            do { _ = try archive.extract(entry) { data.append($0) } } catch { return nil }
            return String(data: data, encoding: .utf8)
        }

        if archive["META-INF/encryption.xml"] != nil { throw ParseError.drmProtected }
        guard let container = entryText("META-INF/container.xml"),
              let opfPath = TextCleaner.firstMatch("full-path\\s*=\\s*\"([^\"]+)\"", in: container),
              let opf = entryText(opfPath) else {
            throw ParseError.corrupt("EPUB 缺少 container/OPF")
        }
        let opfDir = (opfPath as NSString).deletingLastPathComponent

        let title = TextCleaner.firstMatch("<dc:title[^>]*>(.*?)</dc:title>", in: opf)
            .map(TextCleaner.stripTags) ?? BookParser.fallbackTitle(url)
        let author = TextCleaner.firstMatch("<dc:creator[^>]*>(.*?)</dc:creator>", in: opf)
            .map(TextCleaner.stripTags) ?? ""

        // manifest: id -> href
        var manifest: [String: String] = [:]
        if let regex = try? NSRegularExpression(pattern: "<item\\b[^>]*>", options: .caseInsensitive) {
            for m in regex.matches(in: opf, range: NSRange(opf.startIndex..., in: opf)) {
                let tag = String(opf[Range(m.range, in: opf)!])
                if let id = TextCleaner.firstMatch("id\\s*=\\s*\"([^\"]+)\"", in: tag),
                   let href = TextCleaner.firstMatch("href\\s*=\\s*\"([^\"]+)\"", in: tag) {
                    manifest[id] = href
                }
            }
        }
        // spine 顺序
        var spineIDs: [String] = []
        if let regex = try? NSRegularExpression(pattern: "<itemref\\b[^>]*idref\\s*=\\s*\"([^\"]+)\"", options: .caseInsensitive) {
            for m in regex.matches(in: opf, range: NSRange(opf.startIndex..., in: opf)) {
                spineIDs.append(String(opf[Range(m.range(at: 1), in: opf)!]))
            }
        }
        guard !spineIDs.isEmpty else { throw ParseError.corrupt("EPUB spine 为空") }

        var chapters: [Chapter] = []
        for id in spineIDs {
            guard let href = manifest[id] else { continue }
            let decoded = href.removingPercentEncoding ?? href
            let path = opfDir.isEmpty ? decoded : "\(opfDir)/\(decoded)"
            guard let xhtml = entryText(path) else { continue }
            let paragraphs = TextCleaner.paragraphs(fromHTML: xhtml)
            guard !paragraphs.isEmpty else { continue }
            let heading = TextCleaner.firstMatch("<h[1-3][^>]*>(.*?)</h[1-3]>", in: xhtml)
                .map(TextCleaner.stripTags)
                ?? TextCleaner.firstMatch("<title[^>]*>(.*?)</title>", in: xhtml).map(TextCleaner.stripTags)
                ?? paragraphs.first.map { String($0.prefix(30)) }
                ?? "第\(chapters.count + 1)章"
            // 首段若与标题相同则去掉，避免重复
            var body = paragraphs
            if body.first == heading { body.removeFirst() }
            chapters.append(Chapter(index: chapters.count, title: heading, paragraphs: body))
        }
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: title, author: author, chapters: chapters)
    }
}

// MARK: - FB2

enum FB2Parser {
    static func parse(url: URL) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        let delegate = FB2Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ParseError.corrupt("FB2 XML 解析失败：\(parser.parserError?.localizedDescription ?? "未知")")
        }
        guard !delegate.chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: delegate.bookTitle ?? BookParser.fallbackTitle(url),
                          author: delegate.author, chapters: delegate.chapters)
    }
}

private final class FB2Delegate: NSObject, XMLParserDelegate {
    var bookTitle: String?
    var author = ""
    var chapters: [Chapter] = []

    private var elementStack: [String] = []
    private var buffer = ""
    private var inBody = false
    private var sectionDepth = 0
    private var currentTitle: String?
    private var currentParagraphs: [String] = []
    private var authorParts: [String] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        elementStack.append(elementName.lowercased())
        buffer = ""
        if elementName.lowercased() == "body" { inBody = true }
        if inBody && elementName.lowercased() == "section" {
            sectionDepth += 1
            if sectionDepth == 1 {
                flush()
                currentTitle = nil
                currentParagraphs = []
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = elementStack.dropLast().last ?? ""
        switch name {
        case "book-title": bookTitle = text
        case "first-name", "middle-name", "last-name":
            if elementStack.contains("author") && !text.isEmpty { authorParts.append(text) }
        case "title" where inBody:
            if currentTitle == nil && !text.isEmpty { currentTitle = text }
        case "p" where inBody && parent != "title":
            if !text.isEmpty { currentParagraphs.append(text) }
        case "section" where inBody:
            sectionDepth -= 1
            if sectionDepth == 0 { flush() }
        case "body":
            inBody = false
            flush()
        default: break
        }
        if !authorParts.isEmpty { author = authorParts.joined(separator: " ") }
        elementStack.removeLast()
        buffer = ""
    }

    private func flush() {
        guard !currentParagraphs.isEmpty else { return }
        chapters.append(Chapter(index: chapters.count,
                                title: currentTitle ?? "第\(chapters.count + 1)章",
                                paragraphs: currentParagraphs))
        currentParagraphs = []
        currentTitle = nil
    }
}

// MARK: - HTML

enum HTMLParser {
    static func parse(url: URL) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        guard let html = TXTParser.decode(data) else { throw ParseError.corrupt("HTML 编码无法识别") }
        let title = TextCleaner.firstMatch("<title[^>]*>(.*?)</title>", in: html)
            .map(TextCleaner.stripTags) ?? BookParser.fallbackTitle(url)
        // 按 h1/h2 切章；无标题则单章
        var parts: [String] = [html]
        if let regex = try? NSRegularExpression(pattern: "<h[12][\\s>]", options: .caseInsensitive) {
            let ns = html as NSString
            let starts = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
                .map { $0.range.location }
            if starts.count > 1 {
                parts = starts.enumerated().map { i, start in
                    let end = i + 1 < starts.count ? starts[i + 1] : ns.length
                    return ns.substring(with: NSRange(location: start, length: end - start))
                }
            }
        }
        var chapters: [Chapter] = []
        if parts.count > 1 {
            for part in parts {
                let paragraphs = TextCleaner.paragraphs(fromHTML: part)
                guard !paragraphs.isEmpty else { continue }
                let heading = TextCleaner.firstMatch("<h[12][^>]*>(.*?)</h[12]>", in: part)
                    .map(TextCleaner.stripTags) ?? "第\(chapters.count + 1)章"
                var body = paragraphs
                if body.first == heading { body.removeFirst() }
                chapters.append(Chapter(index: chapters.count, title: heading, paragraphs: body))
            }
        }
        if chapters.isEmpty {
            let paragraphs = TextCleaner.paragraphs(fromHTML: html)
            guard !paragraphs.isEmpty else { throw ParseError.emptyContent }
            chapters = [Chapter(index: 0, title: title, paragraphs: paragraphs)]
        }
        return ParsedBook(title: title, author: "", chapters: chapters)
    }
}

// MARK: - PDF（PDFKit）

enum PDFParser {
    static func parse(url: URL) throws -> ParsedBook {
        guard let doc = PDFDocument(url: url) else { throw ParseError.corrupt("PDF 无法打开") }
        if doc.isEncrypted && doc.isLocked { throw ParseError.drmProtected }
        let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
            ?? BookParser.fallbackTitle(url)
        let author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? ""

        func pageText(_ range: Range<Int>) -> [String] {
            var paragraphs: [String] = []
            for i in range where i < doc.pageCount {
                guard let text = doc.page(at: i)?.string else { continue }
                paragraphs += text.components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
            return paragraphs
        }

        var chapters: [Chapter] = []
        // 有书签（outline）按书签分章
        if let outline = doc.outlineRoot, outline.numberOfChildren > 0 {
            var marks: [(title: String, page: Int)] = []
            for i in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: i),
                      let page = child.destination?.page else { continue }
                marks.append((child.label ?? "第\(i + 1)章", doc.index(for: page)))
            }
            marks.sort { $0.page < $1.page }
            for (i, mark) in marks.enumerated() {
                let end = i + 1 < marks.count ? marks[i + 1].page : doc.pageCount
                let body = pageText(mark.page..<max(mark.page + 1, end))
                if !body.isEmpty {
                    chapters.append(Chapter(index: chapters.count, title: mark.title, paragraphs: body))
                }
            }
        }
        if chapters.isEmpty {
            // 无书签：每 20 页一章；扫描版 PDF 抽不到文本则明确报错
            let perChapter = 20
            var start = 0
            while start < doc.pageCount {
                let end = min(start + perChapter, doc.pageCount)
                let body = pageText(start..<end)
                if !body.isEmpty {
                    chapters.append(Chapter(index: chapters.count,
                                            title: "第 \(start + 1)–\(end) 页", paragraphs: body))
                }
                start = end
            }
        }
        guard !chapters.isEmpty else {
            throw ParseError.corrupt("PDF 未抽到文本（可能是扫描版图片 PDF，第一波不做 OCR）")
        }
        return ParsedBook(title: title, author: author, chapters: chapters)
    }
}

// MARK: - CBZ（ZIP 图片序）

enum CBZParser {
    static func parse(url: URL, workDir: URL) throws -> ParsedBook {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ParseError.corrupt("CBZ 不是有效的 ZIP") }
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
        let entries = archive.filter { entry in
            imageExts.contains((entry.path as NSString).pathExtension.lowercased())
                && !entry.path.contains("__MACOSX")
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !entries.isEmpty else { throw ParseError.emptyContent }

        let pagesDir = workDir.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: pagesDir, withIntermediateDirectories: true)
        var names: [String] = []
        for (i, entry) in entries.enumerated() {
            let ext = (entry.path as NSString).pathExtension.lowercased()
            let name = String(format: "%04d.%@", i, ext)
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            try data.write(to: pagesDir.appendingPathComponent(name))
            names.append(name)
        }
        let chapter = Chapter(index: 0, title: BookParser.fallbackTitle(url),
                              paragraphs: [], imageNames: names)
        return ParsedBook(title: BookParser.fallbackTitle(url), author: "", chapters: [chapter])
    }
}
