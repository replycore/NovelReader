import Foundation
import PDFKit
import ZIPFoundation

/// 统一解析入口：按扩展名分发（D-04 第一波 / D-13 第二波）。
/// 解不了的特性抛 unsupportedFeature 写明原因，绝不假装支持。
/// - Parameter workDir: 该书的沙盒目录（漫画图片页解到 workDir/pages/）
enum BookParser {
    /// fallbackTitle：源文件名（去扩展名）。导入管线把原文件
    /// 拷贝改名为 original.<ext> 后再解析（D-57），解析器
    /// 无元数据时必须回落源文件名，不能拿存储文件名 original
    /// 当书名；nil 时回落 url 本身基名（直接解析源文件路径）。
    static func parse(url: URL, workDir: URL,
                      fallbackTitle: String? = nil) throws -> ParsedBook {
        let ext = url.pathExtension.lowercased()
        let fb = normalizedTitle(fallbackTitle) ?? BookParser.fallbackTitle(url)
        var parsed: ParsedBook
        switch ext {
        case "txt": parsed = try TXTParser.parse(url: url, fallbackTitle: fb)
        case "epub": parsed = try EPUBParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "fb2": parsed = try FB2Parser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "html", "htm": parsed = try HTMLParser.parse(url: url, fallbackTitle: fb)
        case "pdf": parsed = try PDFParser.parse(url: url, fallbackTitle: fb)
        case "cbz": parsed = try CBZParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "docx": parsed = try DOCXParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "rtf": parsed = try RTFParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "mobi", "azw", "azw3", "prc": parsed = try MOBIParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "cbt": parsed = try CBTParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "cbr", "rar": parsed = try RARParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "zip": parsed = try ZIPContainerParser.parseComic(url: url, workDir: workDir, fallbackTitle: fb)
        case "umd": parsed = try UMDParser.parse(url: url, fallbackTitle: fb)
        case "chm": parsed = try CHMParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "djvu": parsed = try DJVUParser.parse(url: url, workDir: workDir, fallbackTitle: fb)
        case "doc": parsed = try DOCParser.parse(url: url, fallbackTitle: fb)
        default: throw ParseError.unknownFormat(ext)
        }
        // 元数据标题为空/纯空白（空 dc:title、空 PDF Title 等）
        // 一律回落文件名，书架不出现空书名（D-57）
        parsed.title = normalizedTitle(parsed.title) ?? fb
        return parsed
    }

    /// 标题规范化：去首尾空白，空串视为无标题
    static func normalizedTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(
            in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        return trimmed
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

// MARK: - 内嵌图提取（第九波 D-46）

/// XHTML/HTML 中 img 位置提取：先把 img/image 标签换成私有标记，
/// 段落切分后按标记出现位置生成 InlineImage（插入点=该段之前），
/// resolve 把 src/recindex 映射为已落盘文件名，映射不到的图跳过
/// 不留空位。无图文档结果与 paragraphs(fromHTML:) 一致。
enum InlineImageExtractor {
    static func split(html: String,
                      resolve: (String) -> String?)
        -> (paragraphs: [String], inlineImages: [InlineImage]) {
        var sources: [String] = []
        var marked = html
        let tagPattern = "(?is)<(img|image)\\b[^>]*>"
        if let regex = try? NSRegularExpression(pattern: tagPattern) {
            let ns = marked as NSString
            var out = ""
            var last = 0
            for m in regex.matches(in: marked,
                                   range: NSRange(location: 0, length: ns.length)) {
                let tag = ns.substring(with: m.range)
                let source = TextCleaner.firstMatch(
                    #"recindex\s*=\s*["']([^"']+)["']"#, in: tag)
                    .map { "recindex:\($0)" }
                    ?? TextCleaner.firstMatch(
                        #"(?:src|xlink:href|href)\s*=\s*["']([^"']+)["']"#, in: tag)
                out += ns.substring(with: NSRange(
                    location: last, length: m.range.location - last))
                if let source, !source.isEmpty {
                    out += "\n\n\u{E000}\(sources.count)\u{E001}\n\n"
                    sources.append(source)
                }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            marked = out
        }
        var paragraphs: [String] = []
        var images: [InlineImage] = []
        for raw in TextCleaner.paragraphs(fromHTML: marked) {
            // 标记可能与文字同段：逐段扫描拆分，图按出现顺序定位
            var rest = raw[...]
            while let open = rest.firstIndex(of: "\u{E000}"),
                  let close = rest[open...].firstIndex(of: "\u{E001}") {
                let before = rest[..<open]
                    .trimmingCharacters(in: .whitespaces)
                if !before.isEmpty { paragraphs.append(before) }
                let indexText = rest[rest.index(after: open)..<close]
                if let index = Int(indexText), sources.indices.contains(index),
                   let fileName = resolve(sources[index]) {
                    images.append(InlineImage(
                        paragraphIndex: paragraphs.count, fileName: fileName))
                }
                rest = rest[rest.index(after: close)...]
            }
            let tail = rest.trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { paragraphs.append(tail) }
        }
        return (paragraphs, images)
    }

    /// 相对路径规范化：xhtml 所在目录 + src，处理 ../ 与 ./
    static func resolveRelative(baseDir: String, src: String) -> String {
        let decoded = src.removingPercentEncoding ?? src
        let joined = baseDir.isEmpty ? decoded : "\(baseDir)/\(decoded)"
        var parts: [String] = []
        for part in joined.components(separatedBy: "/") {
            if part == ".." { if !parts.isEmpty { parts.removeLast() } }
            else if part != "." && !part.isEmpty { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }
}


/// 内嵌图落盘器（第十波 D-48，复用 D-46 机制）：同 key 只存一份，
/// 文件名 <prefix>-<序号>.<ext> 落 workDir/images/；workDir 为 nil
/// （单测/无沙盒）或写盘失败返回 nil，调用方降级为无图不崩。
struct InlineImageWriter {
    let workDir: URL?
    let prefix: String
    private var saved: [String: String] = [:]

    init(workDir: URL?, prefix: String) {
        self.workDir = workDir
        self.prefix = prefix
    }

    mutating func save(key: String, data: Data, ext: String) -> String? {
        guard let workDir, !data.isEmpty else { return nil }
        if let existing = saved[key] { return existing }
        let safeExt = ["jpg", "jpeg", "png", "gif", "webp", "bmp"]
            .contains(ext.lowercased()) ? ext.lowercased() : "img"
        let name = "\(prefix)-\(saved.count).\(safeExt)"
        let dir = workDir.appendingPathComponent("images", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent(name))
        } catch { return nil }
        saved[key] = name
        return name
    }
}

extension InlineImageExtractor {
    /// 段落内私有标记（\u{E000}key\u{E001}）提取：DOCX/RTF/FB2
    /// 解析时把图片引用写成标记混在段落文本里，此处按出现位置
    /// 生成 InlineImage 并从文本中摘掉标记；标记独占的段落摘后
    /// 为空则不保留，图插入点为其后第一段之前（章末图为
    /// paragraphs.count）。resolve 返回 nil 的图跳过不留空位。
    static func extractMarkers(paragraphs: [String],
                               resolve: (String) -> String?)
        -> (paragraphs: [String], inlineImages: [InlineImage]) {
        var outParagraphs: [String] = []
        var images: [InlineImage] = []
        for raw in paragraphs {
            var rest = raw[...]
            var text = ""
            var pendingKeys: [String] = []
            while let open = rest.firstIndex(of: "\u{E000}"),
                  let close = rest[open...].firstIndex(of: "\u{E001}") {
                text += rest[..<open]
                pendingKeys.append(String(rest[rest.index(after: open)..<close]))
                rest = rest[rest.index(after: close)...]
            }
            text += rest
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            // 图在本段文字之前出现与否不细分：统一插在本段之前，
            // 与 D-46 段间插图渲染一致；纯标记段图落在下一段之前
            for key in pendingKeys {
                if let fileName = resolve(key) {
                    images.append(InlineImage(
                        paragraphIndex: outParagraphs.count, fileName: fileName))
                }
            }
            if !trimmed.isEmpty { outParagraphs.append(trimmed) }
        }
        return (outParagraphs, images)
    }

    /// 按魔数判图片扩展名；判不出返回 nil（调用方降级跳过，
    /// 如 RTF 的 EMF/WMF 矢量图 iOS 无解码器，不冒充已支持）
    static func imageExtension(data: Data) -> String? {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "jpg" }
        if b.count >= 4, Array(b[0..<4]) == [0x89, 0x50, 0x4E, 0x47] { return "png" }
        if b.count >= 4, Array(b[0..<4]) == Array("GIF8".utf8) { return "gif" }
        if b.count >= 2, b[0] == 0x42, b[1] == 0x4D { return "bmp" }
        if b.count >= 12, Array(b[0..<4]) == Array("RIFF".utf8),
           Array(b[8..<12]) == Array("WEBP".utf8) { return "webp" }
        return nil
    }
}

// MARK: - TXT

enum TXTParser {
    static func parse(url: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        guard let text = decode(data) else { throw ParseError.corrupt("TXT 编码无法识别") }
        let chapters = splitChapters(text)
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: (fallbackTitle ?? BookParser.fallbackTitle(url)), author: "", chapters: chapters)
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

    /// 分章走 TXTChapterSplitter（第十一波 D-49）：卷/章/特殊章/
    /// 英文/纯数字标题、目录页抑制、无标题均匀分章兜底。
    /// RTF/DOC 等纯文本路径共用同一识别。
    static func splitChapters(_ text: String) -> [Chapter] {
        TXTChapterSplitter.split(text)
    }
}

// MARK: - EPUB

enum EPUBParser {
    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ParseError.corrupt("EPUB 不是有效的 ZIP") }

        func entryData(_ path: String) -> Data? {
            guard let entry = archive[path],
                  entry.uncompressedSize <= 100_000_000 else { return nil }
            var data = Data()
            do { _ = try archive.extract(entry) { data.append($0) } } catch { return nil }
            return data
        }
        func entryText(_ path: String) -> String? {
            entryData(path).flatMap { String(data: $0, encoding: .utf8) }
        }
        // 内嵌图落盘（D-46）：同图多处引用只存一份，文件名序号+扩展名
        var extractedImages: [String: String] = [:]
        func extractImage(path: String) -> String? {
            guard let workDir else { return nil }
            if let existing = extractedImages[path] { return existing }
            guard let data = entryData(path), !data.isEmpty else { return nil }
            let ext = (path as NSString).pathExtension.lowercased()
            let safeExt = ["jpg", "jpeg", "png", "gif", "webp", "bmp", "svg"]
                .contains(ext) ? ext : "img"
            let name = "epub-\(extractedImages.count).\(safeExt)"
            let dir = workDir.appendingPathComponent("images", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                try data.write(to: dir.appendingPathComponent(name))
            } catch { return nil }
            extractedImages[path] = name
            return name
        }

        if archive["META-INF/encryption.xml"] != nil { throw ParseError.drmProtected }
        guard let container = entryText("META-INF/container.xml"),
              let opfPath = TextCleaner.firstMatch("full-path\\s*=\\s*\"([^\"]+)\"", in: container),
              let opf = entryText(opfPath) else {
            throw ParseError.corrupt("EPUB 缺少 container/OPF")
        }
        let opfDir = (opfPath as NSString).deletingLastPathComponent

        let title = TextCleaner.firstMatch("<dc:title[^>]*>(.*?)</dc:title>", in: opf)
            .map(TextCleaner.stripTags) ?? (fallbackTitle ?? BookParser.fallbackTitle(url))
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
            let xhtmlDir = (path as NSString).deletingLastPathComponent
            let split = InlineImageExtractor.split(html: xhtml) { src in
                extractImage(path: InlineImageExtractor.resolveRelative(
                    baseDir: xhtmlDir, src: src))
            }
            let paragraphs = split.paragraphs
            guard !paragraphs.isEmpty || !split.inlineImages.isEmpty else { continue }
            let heading = TextCleaner.firstMatch("<h[1-3][^>]*>(.*?)</h[1-3]>", in: xhtml)
                .map(TextCleaner.stripTags)
                ?? TextCleaner.firstMatch("<title[^>]*>(.*?)</title>", in: xhtml).map(TextCleaner.stripTags)
                ?? paragraphs.first.map { String($0.prefix(30)) }
                ?? "第\(chapters.count + 1)章"
            // 首段若与标题相同则去掉，避免重复
            var body = paragraphs
            var inlineImages = split.inlineImages
            if body.first == heading {
                body.removeFirst()
                // 首段（标题）被去掉后图插入点整体前移一段
                inlineImages = inlineImages.map {
                    InlineImage(paragraphIndex: max($0.paragraphIndex - 1, 0),
                                fileName: $0.fileName)
                }
            }
            chapters.append(Chapter(index: chapters.count, title: heading,
                                    paragraphs: body, inlineImages: inlineImages))
        }
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: title, author: author, chapters: chapters)
    }
}

// MARK: - FB2

enum FB2Parser {
    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        let delegate = FB2Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ParseError.corrupt("FB2 XML 解析失败：\(parser.parserError?.localizedDescription ?? "未知")")
        }
        guard !delegate.chapters.isEmpty else { throw ParseError.emptyContent }
        // 内嵌图（第十波 D-48）：body 内 <image href="#id"> 标记
        // 按原文位置落盘 <binary> base64；binary 缺失/解码失败/
        // 格式判不出（魔数）跳过该图，正文不受影响
        var writer = InlineImageWriter(workDir: workDir, prefix: "fb2")
        let binaries = delegate.binaries
        let chapters = delegate.chapters.map { chapter -> Chapter in
            let extracted = InlineImageExtractor.extractMarkers(
                paragraphs: chapter.paragraphs) { key in
                guard let binary = binaries[key],
                      let data = Data(base64Encoded: binary.base64,
                                      options: .ignoreUnknownCharacters),
                      let ext = InlineImageExtractor.imageExtension(data: data)
                        ?? binary.contentTypeExt
                else { return nil }
                return writer.save(key: key, data: data, ext: ext)
            }
            return Chapter(index: chapter.index, title: chapter.title,
                           paragraphs: extracted.paragraphs,
                           imageNames: chapter.imageNames,
                           inlineImages: extracted.inlineImages)
        }
        return ParsedBook(title: delegate.bookTitle ?? (fallbackTitle ?? BookParser.fallbackTitle(url)),
                          author: delegate.author, chapters: chapters)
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
    /// <binary id> 图片数据（第十波）：id -> (content-type 推导扩展名, base64)
    var binaries: [String: (contentTypeExt: String?, base64: String)] = [:]
    private var currentBinaryID: String?
    private var currentBinaryExt: String?
    /// 段内 <image> 待当前段结束后再插（保持图在段后顺序）
    private var pendingImageKeys: [String] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        elementStack.append(elementName.lowercased())
        buffer = ""
        if elementName.lowercased() == "binary" {
            currentBinaryID = attributes["id"]
            let type = (attributes["content-type"] ?? "").lowercased()
            currentBinaryExt = type.contains("png") ? "png"
                : type.contains("gif") ? "gif"
                : (type.contains("jpeg") || type.contains("jpg")) ? "jpg" : nil
        }
        if inBody, elementName.lowercased() == "image" {
            // href 形如 "#img1"（l:href/xlink:href/href 任一属性名）
            let href = attributes.values.first { $0.hasPrefix("#") }
            if let href {
                let key = String(href.dropFirst())
                if elementStack.dropLast().last == "p" {
                    pendingImageKeys.append(key)
                } else {
                    currentParagraphs.append("\u{E000}\(key)\u{E001}")
                }
            }
        }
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
            for key in pendingImageKeys {
                currentParagraphs.append("\u{E000}\(key)\u{E001}")
            }
            pendingImageKeys = []
        case "binary":
            if let id = currentBinaryID {
                binaries[id] = (currentBinaryExt,
                                buffer.filter { !$0.isWhitespace })
            }
            currentBinaryID = nil
            currentBinaryExt = nil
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
        // 纯图章（段落全是图片标记）保留，extractMarkers 后段落可为空
        chapters.append(Chapter(index: chapters.count,
                                title: currentTitle ?? "第\(chapters.count + 1)章",
                                paragraphs: currentParagraphs))
        currentParagraphs = []
        currentTitle = nil
    }
}

// MARK: - HTML

enum HTMLParser {
    static func parse(url: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        guard let html = TXTParser.decode(data) else { throw ParseError.corrupt("HTML 编码无法识别") }
        let title = TextCleaner.firstMatch("<title[^>]*>(.*?)</title>", in: html)
            .map(TextCleaner.stripTags) ?? (fallbackTitle ?? BookParser.fallbackTitle(url))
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
    static func parse(url: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        guard let doc = PDFDocument(url: url) else { throw ParseError.corrupt("PDF 无法打开") }
        if doc.isEncrypted && doc.isLocked { throw ParseError.drmProtected }
        let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
            ?? (fallbackTitle ?? BookParser.fallbackTitle(url))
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
    static func parse(url: URL, workDir: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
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
        var totalBytes: UInt64 = 0
        for (i, entry) in entries.enumerated() {
            totalBytes += entry.uncompressedSize
            guard entry.uncompressedSize <= 50_000_000,
                  totalBytes <= 500_000_000 else {
                throw ParseError.corrupt("漫画页解压总量过大")
            }
            let ext = (entry.path as NSString).pathExtension.lowercased()
            let name = String(format: "%04d.%@", i, ext)
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            try data.write(to: pagesDir.appendingPathComponent(name))
            names.append(name)
        }
        let chapter = Chapter(index: 0, title: (fallbackTitle ?? BookParser.fallbackTitle(url)),
                              paragraphs: [], imageNames: names)
        return ParsedBook(title: (fallbackTitle ?? BookParser.fallbackTitle(url)), author: "", chapters: [chapter])
    }
}
