import Compression
import Foundation
import ZIPFoundation

// 第二波格式解析（D-13~D-17）。原则：能真解的真解；
// 解不了的特性抛 ParseError.unsupportedFeature 写明原因，绝不假装支持。

// MARK: - 字节工具

enum ByteReader {
    static func u16le(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 2 <= b.count else { return 0 }
        return Int(b[o]) | Int(b[o + 1]) << 8
    }
    static func u32le(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
    }
    static func u64le(_ b: [UInt8], _ o: Int) -> Int {
        let lo = u32le(b, o)
        let hi = u32le(b, o + 4)
        return lo | hi << 32
    }
    static func u32be(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
    }
    static func ascii(_ b: [UInt8], _ o: Int, _ length: Int) -> String {
        guard o >= 0, o + length <= b.count else { return "" }
        return String(bytes: Array(b[o..<(o + length)]), encoding: .ascii) ?? ""
    }
}

/// 漫画图片页落盘（CBZ/CBT/CBR/ZIP 图片共用同一渲染路：pages/ + imageNames）
enum ComicPages {
    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp"]

    static func book(title: String, images: [(name: String, data: Data)],
                     workDir: URL) throws -> ParsedBook {
        let sorted = images.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        guard !sorted.isEmpty else { throw ParseError.emptyContent }
        let pagesDir = workDir.appendingPathComponent("pages", isDirectory: true)
        try FileManager.default.createDirectory(at: pagesDir, withIntermediateDirectories: true)
        var names: [String] = []
        for (i, image) in sorted.enumerated() {
            let ext = (image.name as NSString).pathExtension.lowercased()
            let name = String(format: "%04d.%@", i, ext.isEmpty ? "jpg" : ext)
            try image.data.write(to: pagesDir.appendingPathComponent(name))
            names.append(name)
        }
        let chapter = Chapter(index: 0, title: title, paragraphs: [], imageNames: names)
        return ParsedBook(title: title, author: "", chapters: [chapter])
    }
}

// MARK: - DOCX

/// DOCX = ZIP + word/document.xml。XMLParser 抽 w:t、w:p 分段，
/// 标题样式（Heading1/2、标题 1/2 或 outlineLvl 0/1）切章，core.xml 取标题作者。
enum DOCXParser {
    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ParseError.corrupt("DOCX 不是有效的 ZIP") }

        func entryData(_ path: String) -> Data? {
            guard let entry = archive[path],
                  entry.uncompressedSize <= 100_000_000 else { return nil }
            var data = Data()
            do { _ = try archive.extract(entry) { data.append($0) } } catch { return nil }
            return data
        }

        guard let document = entryData("word/document.xml") else {
            throw ParseError.corrupt("DOCX 缺少 word/document.xml")
        }
        var title = (fallbackTitle ?? BookParser.fallbackTitle(url))
        var author = ""
        if let core = entryData("docProps/core.xml"),
           let coreText = String(data: core, encoding: .utf8) {
            if let t = TextCleaner.firstMatch("<dc:title[^>]*>(.*?)</dc:title>", in: coreText) {
                title = TextCleaner.stripTags(t)
            }
            if let a = TextCleaner.firstMatch("<dc:creator[^>]*>(.*?)</dc:creator>", in: coreText) {
                author = TextCleaner.stripTags(a)
            }
        }

        // 图片关系表（第十波 D-48）：word/_rels/document.xml.rels
        // rId -> Target（相对 word/，如 media/image1.png）
        var imageRels: [String: String] = [:]
        if let relsData = entryData("word/_rels/document.xml.rels"),
           let rels = String(data: relsData, encoding: .utf8),
           let regex = try? NSRegularExpression(pattern: "<Relationship\\b[^>]*>") {
            for m in regex.matches(in: rels, range: NSRange(rels.startIndex..., in: rels)) {
                let tag = String(rels[Range(m.range, in: rels)!])
                if let id = TextCleaner.firstMatch("Id\\s*=\\s*\"([^\"]+)\"", in: tag),
                   let target = TextCleaner.firstMatch(
                       "Target\\s*=\\s*\"([^\"]+)\"", in: tag) {
                    imageRels[id] = target
                }
            }
        }

        let delegate = DOCXDelegate()
        let parser = XMLParser(data: document)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ParseError.corrupt("DOCX document.xml 解析失败：\(parser.parserError?.localizedDescription ?? "未知")")
        }
        var writer = InlineImageWriter(workDir: workDir, prefix: "docx")
        let chapters = delegate.chapters().map { chapter -> Chapter in
            let extracted = InlineImageExtractor.extractMarkers(
                paragraphs: chapter.paragraphs) { key in
                // key 为 rId；关系缺失/目标文件缺失/EMF·WMF 等
                // iOS 解不了的格式跳过该图，正文不受影响
                guard let target = imageRels[key] else { return nil }
                let path = target.hasPrefix("/")
                    ? String(target.dropFirst())
                    : InlineImageExtractor.resolveRelative(
                        baseDir: "word", src: target)
                guard let data = entryData(path),
                      let ext = InlineImageExtractor.imageExtension(data: data)
                else { return nil }
                return writer.save(key: path, data: data, ext: ext)
            }
            return Chapter(index: chapter.index, title: chapter.title,
                           paragraphs: extracted.paragraphs,
                           imageNames: chapter.imageNames,
                           inlineImages: extracted.inlineImages)
        }
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: title, author: author, chapters: chapters)
    }
}

private final class DOCXDelegate: NSObject, XMLParserDelegate {
    /// (文本, 是否标题段)
    private var paragraphs: [(String, Bool)] = []
    private var inParagraph = false
    private var inText = false
    private var current = ""
    private var currentIsHeading = false
    private var skipDepth = 0 // w:instrText 等不取

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String]) {
        switch elementName {
        case "w:p":
            inParagraph = true
            current = ""
            currentIsHeading = false
        case "w:pStyle" where inParagraph:
            let style = attributes["w:val"] ?? ""
            let lower = style.lowercased()
            if lower.hasPrefix("heading1") || lower.hasPrefix("heading2")
                || style.hasPrefix("标题 1") || style.hasPrefix("标题 2")
                || style.hasPrefix("标题1") || style.hasPrefix("标题2") {
                currentIsHeading = true
            }
        case "w:outlineLvl" where inParagraph:
            if let value = attributes["w:val"], let level = Int(value), level <= 1 {
                currentIsHeading = true
            }
        case "w:t":
            inText = true
        case "a:blip", "v:imagedata":
            // 内嵌图引用（第十波）：r:embed（DrawingML）/ r:id（VML）
            if inParagraph,
               let rid = attributes["r:embed"] ?? attributes["r:id"] {
                current += "\u{E000}\(rid)\u{E001}"
            }
        case "w:tab" where inParagraph:
            current += " "
        case "w:br", "w:cr":
            if inParagraph { current += "\n" }
        case "w:instrText", "w:delText":
            skipDepth += 1
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText, skipDepth == 0 { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "w:t":
            inText = false
        case "w:instrText", "w:delText":
            skipDepth = max(0, skipDepth - 1)
        case "w:p":
            inParagraph = false
            for line in current.components(separatedBy: "\n") {
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { paragraphs.append((text, currentIsHeading)) }
            }
            current = ""
        default:
            break
        }
    }

    func chapters() -> [Chapter] {
        // 有标题段按标题切章；否则退回 TXT 章节正则
        guard paragraphs.contains(where: { $0.1 }) else {
            return TXTParser.splitChapters(paragraphs.map(\.0).joined(separator: "\n"))
        }
        var chapters: [Chapter] = []
        var title = "正文"
        var body: [String] = []
        func flush() {
            if !body.isEmpty {
                chapters.append(Chapter(index: chapters.count, title: title, paragraphs: body))
            }
            body = []
        }
        // 纯图章 body 只有标记段，同样保留（extractMarkers 后段落可为空）
        for (text, isHeading) in paragraphs {
            if isHeading {
                flush()
                // 标题段里的图片标记不进标题，作新章首段标记保留位置
                var cleanTitle = ""
                var rest = text[...]
                var markers: [String] = []
                while let open = rest.firstIndex(of: "\u{E000}"),
                      let close = rest[open...].firstIndex(of: "\u{E001}") {
                    cleanTitle += rest[..<open]
                    markers.append(String(rest[open...close]))
                    rest = rest[rest.index(after: close)...]
                }
                cleanTitle += rest
                title = cleanTitle.trimmingCharacters(in: .whitespaces)
                body.append(contentsOf: markers)
            } else {
                body.append(text)
            }
        }
        flush()
        return chapters
    }
}

// MARK: - RTF

/// RTF 完整词法解析：控制字/控制符号、\'xx 按代码页（\ansicpg936 等）解、
/// \uN Unicode（跳过 \uc 个回退字符）、\par 分段、跳过 fonttbl/colortbl/info/pict
/// 等目标组与 \* 未知目标组、\{ \} \\ 转义。分章走 TXT 章节正则。
enum RTFParser {
    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        let (text, images) = parseTextWithImages([UInt8](data))
        var writer = InlineImageWriter(workDir: workDir, prefix: "rtf")
        let chapters = TXTParser.splitChapters(text).map { chapter -> Chapter in
            let extracted = InlineImageExtractor.extractMarkers(
                paragraphs: chapter.paragraphs) { key in
                // key 为图片序号；EMF/WMF 等魔数判不出的跳过该图
                guard let index = Int(key), images.indices.contains(index),
                      let ext = InlineImageExtractor.imageExtension(
                          data: images[index])
                else { return nil }
                return writer.save(key: key, data: images[index], ext: ext)
            }
            return Chapter(index: chapter.index, title: chapter.title,
                           paragraphs: extracted.paragraphs,
                           imageNames: chapter.imageNames,
                           inlineImages: extracted.inlineImages)
        }
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: (fallbackTitle ?? BookParser.fallbackTitle(url)), author: "", chapters: chapters)
    }

    private struct State {
        var codepage: Int = 1252
        var ucSkip: Int = 1
        var ignore: Bool = false
        /// \pict 捕获（第十波）：所在组深度（stack.count），
        /// hex 文本与 \bin 原始字节二选一累积
        var pictDepth: Int?
        var pictHex: String = ""
        var pictBinary = Data()
        var pictBinRemaining: Int = 0
    }

    private static let skipDestinations: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "object", "header",
        "footer", "headerl", "headerr", "headerf", "footerl", "footerr", "footerf",
        "footnote", "annotation", "generator", "themedata", "colorschememapping",
        "latentstyles", "datastore", "listtable", "listoverridetable", "rsidtbl",
        "mmathPr", "wgrffmtfilter", "fldinst", "nonshppict", "shpinst", "shp",
        "do", "background", "filetbl", "revtbl", "bkmkstart", "bkmkend",
    ]

    static func parseText(_ bytes: [UInt8]) -> String {
        parseTextWithImages(bytes).text
    }

    /// 正文 + 内嵌图数据（第十波）：\pict 组 hex/\bin 捕获，
    /// 正文在图位置留私有标记（序号）；{\*\shppict{\pict}} 取
    /// 新格式、{\nonshppict} 旧回退整组跳过防重复图。
    static func parseTextWithImages(_ bytes: [UInt8])
        -> (text: String, images: [Data]) {
        var images: [Data] = []
        var out = ""
        var pending: [UInt8] = [] // 待按代码页解码的字节（\'xx 与裸高位字节）
        var stack: [State] = [State()]
        var skipFallback = 0 // \uN 后待跳过的回退字符数
        var i = 0

        func flushPending() {
            guard !pending.isEmpty else { return }
            out += decodeBytes(pending, codepage: stack.last?.codepage ?? 1252)
            pending.removeAll()
        }
        func appendText(_ s: String) {
            flushPending()
            out += s
        }

        while i < bytes.count {
            let byte = bytes[i]
            // \binN 原始字节：可含花括号/反斜杠，逐字节吞不走词法
            if let top = stack.last, top.pictBinRemaining > 0 {
                stack[stack.count - 1].pictBinary.append(byte)
                stack[stack.count - 1].pictBinRemaining -= 1
                i += 1
                continue
            }
            switch byte {
            case 0x7B: // {
                flushPending()
                stack.append(stack.last ?? State())
                i += 1
            case 0x7D: // }
                flushPending()
                if let top = stack.last, top.pictDepth == stack.count {
                    // \pict 组结束：hex 解码（奇数位/非法字符容错），
                    // 有数据才留标记；空 pict 不留空位
                    var data = top.pictBinary
                    if data.isEmpty {
                        let hex = top.pictHex.filter { $0.isHexDigit }
                        var index = hex.startIndex
                        while let next = hex.index(index, offsetBy: 2,
                                                   limitedBy: hex.endIndex),
                              next > index {
                            if let byte = UInt8(hex[index..<next], radix: 16) {
                                data.append(byte)
                            }
                            index = next
                        }
                    }
                    if !data.isEmpty {
                        flushPending() // 图前待解码字节先入正文保序
                        out += "\u{E000}\(images.count)\u{E001}"
                        images.append(data)
                    }
                }
                if stack.count > 1 { stack.removeLast() }
                i += 1
            case 0x5C: // \ 控制字/控制符号
                i += 1
                guard i < bytes.count else { break }
                let next = bytes[i]
                if next == 0x27 { // \'xx
                    let hex = Array(bytes[(i + 1)..<min(i + 3, bytes.count)])
                    if hex.count == 2, let value = UInt8(String(bytes: hex, encoding: .ascii) ?? "",
                                                         radix: 16) {
                        if skipFallback > 0 {
                            skipFallback -= 1
                        } else if stack.last?.ignore != true {
                            pending.append(value)
                        }
                    }
                    i += 3
                } else if isASCIILetter(next) {
                    // 控制字：字母 + 可选带符号数字 + 可选单个空格分隔符
                    var j = i
                    while j < bytes.count, isASCIILetter(bytes[j]) { j += 1 }
                    let word = String(bytes: Array(bytes[i..<j]), encoding: .ascii) ?? ""
                    var number: Int?
                    var k = j
                    var sign = 1
                    if k < bytes.count, bytes[k] == 0x2D { sign = -1; k += 1 }
                    var digits = ""
                    while k < bytes.count, bytes[k] >= 0x30, bytes[k] <= 0x39 {
                        digits.append(Character(UnicodeScalar(bytes[k])))
                        k += 1
                    }
                    if !digits.isEmpty { number = sign * (Int(digits) ?? 0) }
                    if k < bytes.count, bytes[k] == 0x20 { k += 1 } // 分隔空格不算正文
                    i = k
                    if word == "pict", stack.last?.ignore != true {
                        flushPending()
                        stack[stack.count - 1].pictDepth = stack.count
                        stack[stack.count - 1].pictHex = ""
                        stack[stack.count - 1].pictBinary = Data()
                    } else if word == "bin", let number, number > 0,
                              stack.last?.pictDepth != nil {
                        stack[stack.count - 1].pictBinRemaining = number
                        // \binN 后紧跟一个分隔空格不算数据（RTF 规范）
                        if i < bytes.count, bytes[i] == 0x20 { i += 1 }
                    }
                    let result = handleControlWord(
                        word, number: number,
                        ignore: stack.last?.ignore == true,
                        ucSkip: stack.last?.ucSkip ?? 1)
                    if result.ignoreGroup, !stack.isEmpty {
                        stack[stack.count - 1].ignore = true
                    }
                    if let codepage = result.codepage, !stack.isEmpty {
                        stack[stack.count - 1].codepage = codepage
                    }
                    if let uc = result.ucSkip, !stack.isEmpty {
                        stack[stack.count - 1].ucSkip = uc
                    }
                    if let skip = result.skipFallback { skipFallback = skip }
                    if let text = result.text { appendText(text) }
                } else {
                    // 控制符号
                    i += 1
                    if stack.last?.ignore != true {
                        switch next {
                        case 0x7B, 0x7D, 0x5C: // \{ \} \\
                            if skipFallback > 0 { skipFallback -= 1 }
                            else { appendText(String(Character(UnicodeScalar(next)))) }
                        case 0x2A: // \* 未知目标组：整组跳过；
                            // 但 {\*\shppict{\pict}} 是新格式图片，
                            // 不跳过（旧回退 nonshppict 在跳过表内）
                            let lookahead = String(
                                bytes: Array(bytes[i..<min(i + 9, bytes.count)]),
                                encoding: .ascii) ?? ""
                            if !lookahead.hasPrefix("\\shppict"),
                               !stack.isEmpty {
                                stack[stack.count - 1].ignore = true
                            }
                        case 0x7E: appendText("\u{00A0}") // \~ 不换行空格
                        case 0x5F: appendText("-")        // \_ 不换行连字符
                        case 0x2D: break                  // \- 可选连字符
                        default: break
                        }
                    } else if next == 0x2A {
                        // 已在忽略组内，无需处理
                    }
                }
            case 0x0D, 0x0A:
                i += 1 // RTF 源码换行不算正文
            default:
                i += 1
                if let top = stack.last, top.pictDepth == stack.count {
                    // \pict 组内裸字符是 hex 数据（空白忽略）
                    if byte != 0x20, byte != 0x09 {
                        stack[stack.count - 1].pictHex.append(
                            Character(UnicodeScalar(byte)))
                    }
                    continue
                }
                if stack.last?.ignore == true { continue }
                if skipFallback > 0 {
                    skipFallback -= 1
                    continue
                }
                if byte >= 0x80 {
                    pending.append(byte)
                } else {
                    appendText(String(Character(UnicodeScalar(byte))))
                }
            }
        }
        flushPending()
        return (out, images)
    }

    private struct ControlResult {
        var text: String?
        var codepage: Int?
        var ucSkip: Int?
        var skipFallback: Int?
        var ignoreGroup = false
    }

    private static func handleControlWord(
        _ word: String, number: Int?, ignore: Bool, ucSkip: Int
    ) -> ControlResult {
        var result = ControlResult()
        if skipDestinations.contains(word) {
            result.ignoreGroup = true
            return result
        }
        guard !ignore else { return result }
        switch word {
        case "par", "sect", "page", "line":
            result.text = "\n"
        case "tab":
            result.text = "\t"
        case "ansicpg":
            result.codepage = number
        case "uc":
            result.ucSkip = number.map { max(0, $0) }
        case "u":
            if let number {
                let value = number < 0 ? number + 65536 : number
                if let scalar = UnicodeScalar(UInt32(value)) {
                    result.text = String(Character(scalar))
                }
                result.skipFallback = ucSkip
            }
        case "emdash": result.text = "—"
        case "endash": result.text = "–"
        case "bullet": result.text = "•"
        case "lquote": result.text = "‘"
        case "rquote": result.text = "’"
        case "ldblquote": result.text = "“"
        case "rdblquote": result.text = "”"
        case "ellipsis": result.text = "…"
        default:
            break // 其余格式控制字忽略
        }
        return result
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    static func decodeBytes(_ bytes: [UInt8], codepage: Int) -> String {
        let data = Data(bytes)
        switch codepage {
        case 65001:
            return String(data: data, encoding: .utf8) ?? String(decoding: bytes, as: UTF8.self)
        case 936, 54936:
            let enc = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: enc))
                ?? String(decoding: bytes, as: UTF8.self)
        case 950:
            let enc = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5.rawValue))
            return String(data: data, encoding: String.Encoding(rawValue: enc))
                ?? String(decoding: bytes, as: UTF8.self)
        case 932:
            return String(data: data, encoding: .shiftJIS)
                ?? String(decoding: bytes, as: UTF8.self)
        default:
            return String(data: data, encoding: .windowsCP1252)
                ?? String(decoding: bytes, as: UTF8.self)
        }
    }
}

// MARK: - tar / CBT

/// tar（ustar）解析：512 字节块头、八进制/base-256 大小、prefix 前缀、
/// GNU 长名 'L'、pax 'x' 的 path=。CBT 抽图片序按 CBZ 同路渲染。
enum TarParser {
    struct Entry {
        var name: String
        var data: Data
        var isFile: Bool
    }

    static func entries(_ bytes: [UInt8]) throws -> [Entry] {
        var result: [Entry] = []
        var offset = 0
        var pendingLongName: String?
        while offset + 512 <= bytes.count {
            let header = Array(bytes[offset..<(offset + 512)])
            if header.allSatisfy({ $0 == 0 }) { break } // 结束零块
            let name = cString(header, 0, 100)
            let size = tarNumber(header, 124, 12)
            let typeFlag = header[156]
            let prefix = cString(header, 345, 155)
            let fullName = pendingLongName
                ?? (prefix.isEmpty ? name : "\(prefix)/\(name)")
            pendingLongName = nil
            let dataStart = offset + 512
            let dataEnd = min(dataStart + size, bytes.count)
            let data = Data(bytes[dataStart..<dataEnd])
            switch typeFlag {
            case 0x4C: // 'L' GNU 长名，数据是下一条目的名字
                pendingLongName = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            case 0x78: // 'x' pax 扩展头，取 path=
                if let text = String(data: data, encoding: .utf8),
                   let path = TextCleaner.firstMatch("path=([^\n]+)", in: text) {
                    pendingLongName = path
                }
            case 0x30, 0x00: // '0' 或 NUL 普通文件
                result.append(Entry(name: fullName, data: data, isFile: true))
            default:
                break // 目录/链接等跳过
            }
            offset = dataStart + ((size + 511) / 512) * 512
        }
        guard !result.isEmpty else { throw ParseError.corrupt("tar 内没有文件条目") }
        return result
    }

    private static func cString(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> String {
        let slice = bytes[offset..<min(offset + length, bytes.count)].prefix { $0 != 0 }
        return String(bytes: Array(slice), encoding: .utf8)
            ?? String(decoding: slice, as: UTF8.self)
    }

    /// tar 数字：八进制 ASCII；首字节高位为 1 时是 base-256 大端二进制
    private static func tarNumber(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> Int {
        guard offset + length <= bytes.count else { return 0 }
        if bytes[offset] & 0x80 != 0 {
            var value = Int(bytes[offset] & 0x7F)
            for i in 1..<length { value = value << 8 | Int(bytes[offset + i]) }
            return value
        }
        let text = cString(bytes, offset, length)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        return Int(text, radix: 8) ?? 0
    }
}

enum CBTParser {
    static func parse(url: URL, workDir: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let bytes = [UInt8](try Data(contentsOf: url))
        let images = try TarParser.entries(bytes)
            .filter { ComicPages.imageExts.contains(
                ($0.name as NSString).pathExtension.lowercased()) }
            .map { (name: $0.name, data: $0.data) }
        guard !images.isEmpty else {
            throw ParseError.corrupt("CBT 内没有图片页")
        }
        return try ComicPages.book(title: (fallbackTitle ?? BookParser.fallbackTitle(url)),
                                   images: images, workDir: workDir)
    }
}

// MARK: - ZIP 容器

/// ZIP 容器（D-15）：内含支持格式的书 → 逐本导入（LibraryStore.importBooks 对接）；
/// 内含图片 → 按漫画单本；两者皆无明确报错。
enum ZIPContainerParser {
    struct InnerBook {
        var name: String
        var data: Data
    }

    /// ZIP 内书籍条目；无书籍返回 nil（调用方再按漫画走）
    static func bookEntries(url: URL) throws -> [InnerBook]? {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ParseError.corrupt("ZIP 无法打开") }
        var books: [InnerBook] = []
        var totalBytes: UInt64 = 0
        for entry in archive where entry.type == .file {
            let name = (entry.path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            guard BookFormat.supported.contains(ext),
                  !entry.path.contains("__MACOSX"), !name.hasPrefix(".") else { continue }
            totalBytes += entry.uncompressedSize
            guard entry.uncompressedSize <= 200_000_000,
                  totalBytes <= 500_000_000 else {
                throw ParseError.corrupt("ZIP 内书籍解压总量过大")
            }
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            books.append(InnerBook(name: name, data: data))
        }
        return books.isEmpty ? nil : books
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func parseComic(url: URL, workDir: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) }
        catch { throw ParseError.corrupt("ZIP 无法打开") }
        var images: [(name: String, data: Data)] = []
        var totalBytes: UInt64 = 0
        var hasBooks = false
        for entry in archive where entry.type == .file {
            let name = (entry.path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            if BookFormat.supported.contains(ext) { hasBooks = true }
            guard ComicPages.imageExts.contains(ext),
                  !entry.path.contains("__MACOSX") else { continue }
            totalBytes += entry.uncompressedSize
            guard entry.uncompressedSize <= 50_000_000,
                  totalBytes <= 500_000_000 else {
                throw ParseError.corrupt("ZIP 内图片解压总量过大")
            }
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            images.append((entry.path, data))
        }
        if images.isEmpty {
            if hasBooks {
                throw ParseError.corrupt("ZIP 内含书籍文件，请从导入入口逐本导入")
            }
            throw ParseError.corrupt("ZIP 内既没有支持格式的书，也没有图片页")
        }
        return try ComicPages.book(title: (fallbackTitle ?? BookParser.fallbackTitle(url)),
                                   images: images, workDir: workDir)
    }
}

// MARK: - RAR / CBR（UnRAR 真解压，D-47 取代 D-14）

/// RAR4/RAR5 压缩与 stored 条目均经 vendored UnRAR（7.1.8，
/// 许可见 Sources/UnRAR/license.txt，仅解压）真解压；
/// 加密档案无口令明确报错不猜。旧 parseRAR4/5 头解析保留作
/// 结构对照与单测，不再是导入路径。
enum RARParser {
    /// 解压全部条目到临时目录并读回（条目名=相对路径）。
    static func extractEntries(url: URL) throws -> [(name: String, data: Data)] {
        let fm = FileManager.default
        let dest = fm.temporaryDirectory
            .appendingPathComponent("nr-unrar-\(UUID().uuidString)",
                                    isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dest) }
        let code = nr_unrar_extract_all(url.path, dest.path)
        guard code == 0 else {
            switch code {
            case 22, 24:
                throw ParseError.unsupportedFeature(
                    "该 RAR/CBR 已加密，需要口令，暂不支持导入")
            case 13, 14:
                throw ParseError.corrupt("不是有效的 RAR 文件（UnRAR 错误 \(code)）")
            default:
                throw ParseError.corrupt("RAR 解压失败（UnRAR 错误 \(code)）")
            }
        }
        var entries: [(name: String, data: Data)] = []
        if let enumerator = fm.enumerator(
            at: dest, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in enumerator {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?
                        .isRegularFile == true,
                      let data = try? Data(contentsOf: file) else { continue }
                let relative = String(file.path.dropFirst(dest.path.count + 1))
                entries.append((relative, data))
            }
        }
        return entries.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// RAR 包内书籍条目（与 ZIP 容器同路逐本导入）；无书籍 nil。
    static func bookEntries(url: URL) throws -> [ZIPContainerParser.InnerBook]? {
        let books = try extractEntries(url: url).compactMap { entry
            -> ZIPContainerParser.InnerBook? in
            let name = (entry.name as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            guard BookFormat.supported.contains(ext),
                  ext != "rar", ext != "cbr",
                  !entry.name.contains("__MACOSX"),
                  !name.hasPrefix(".") else { return nil }
            return ZIPContainerParser.InnerBook(name: name, data: entry.data)
        }
        return books.isEmpty ? nil : books
    }

    static func parse(url: URL, workDir: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let entries = try extractEntries(url: url)
        let images = entries.filter {
            ComicPages.imageExts.contains(($0.name as NSString).pathExtension.lowercased())
        }
        guard !images.isEmpty else {
            throw ParseError.corrupt("RAR 内没有图片页（内含书籍请从导入入口逐本导入）")
        }
        return try ComicPages.book(title: (fallbackTitle ?? BookParser.fallbackTitle(url)),
                                   images: images, workDir: workDir)
    }

    private static let compressedError = ParseError.unsupportedFeature(
        "RAR 压缩条目（旧头解析路径已停用，导入走 UnRAR 解压）")

    /// RAR4 块：CRC u16、类型 u8、flags u16、头长 u16，flags&0x8000 时跟 ADD_SIZE u32。
    /// 文件头 0x74（字段在块头与可选 ADD_SIZE 之后）：PACK_SIZE/UNP_SIZE u32、HOST_OS u8、CRC u32、时间 u32、
    /// UNP_VER u8、METHOD u8（0x30=stored）、NAME_SIZE u16、ATTR u32，
    /// flags&0x0100 时还有 HIGH_PACK/HIGH_UNP u32，随后文件名与数据。
    static func parseRAR4(_ bytes: [UInt8]) throws -> [(name: String, data: Data)] {
        var result: [(String, Data)] = []
        var pos = 7
        while pos + 7 <= bytes.count {
            let type = bytes[pos + 2]
            let flags = ByteReader.u16le(bytes, pos + 3)
            let headerSize = ByteReader.u16le(bytes, pos + 5)
            guard headerSize >= 7 else { break }
            var addSize = 0
            if flags & 0x8000 != 0 {
                addSize = ByteReader.u32le(bytes, pos + 7)
            }
            if type == 0x7B { break } // 结束块
            if type == 0x74 {
                // 字段基址：7 字节块头 + 可选 ADD_SIZE 4 字节
                let base = pos + 7 + (flags & 0x8000 != 0 ? 4 : 0)
                let packSize = ByteReader.u32le(bytes, base)
                let method = bytes.count > base + 18 ? bytes[base + 18] : 0
                let nameSize = ByteReader.u16le(bytes, base + 19)
                var nameOffset = base + 25
                if flags & 0x0100 != 0 { nameOffset += 8 }
                let name = String(bytes: Array(bytes[nameOffset..<min(nameOffset + nameSize, bytes.count)]),
                                  encoding: .utf8) ?? ""
                let dataStart = pos + headerSize
                let dataEnd = min(dataStart + packSize, bytes.count)
                let isImage = ComicPages.imageExts.contains(
                    (name as NSString).pathExtension.lowercased())
                if method != 0x30 {
                    if isImage { throw compressedError }
                } else if dataEnd >= dataStart {
                    result.append((name, Data(bytes[dataStart..<dataEnd])))
                }
            }
            pos += headerSize + addSize
        }
        return result
    }

    /// RAR5：签名 8 字节后每块 CRC u32、头长 vint、类型 vint、头 flags vint，
    /// flags&1 跟 extraSize vint，flags&2 跟 dataSize vint。
    /// 文件头（类型 2）：fileFlags、unpackedSize、attributes 均 vint，
    /// fileFlags&2 跟 mtime u32，&4 跟 dataCRC u32，随后 compressionInfo vint
    /// （method 在 bit7-9，0=stored）、hostOS vint、nameLength vint、文件名。
    static func parseRAR5(_ bytes: [UInt8]) throws -> [(name: String, data: Data)] {
        var result: [(String, Data)] = []
        var pos = 8
        while pos + 4 < bytes.count {
            var cursor = pos + 4 // 跳过头 CRC
            guard let (headerSize, afterSize) = readVint(bytes, cursor) else { break }
            cursor = afterSize
            let headerStart = cursor
            guard let (type, afterType) = readVint(bytes, cursor) else { break }
            cursor = afterType
            guard let (headerFlags, afterFlags) = readVint(bytes, cursor) else { break }
            cursor = afterFlags
            var dataSize = 0
            if headerFlags & 0x01 != 0 {
                guard let (_, next) = readVint(bytes, cursor) else { break }
                cursor = next
            }
            if headerFlags & 0x02 != 0 {
                guard let (size, next) = readVint(bytes, cursor) else { break }
                dataSize = size
                cursor = next
            }
            let dataStart = headerStart + headerSize
            if type == 4 {
                throw ParseError.unsupportedFeature("该 RAR 带加密头，暂不支持")
            }
            if type == 5 { break } // 结束头
            if type == 2 {
                guard let (fileFlags, n1) = readVint(bytes, cursor),
                      let (_, n2) = readVint(bytes, n1),       // unpackedSize
                      let (_, n3) = readVint(bytes, n2) else { break } // attributes
                cursor = n3
                if fileFlags & 0x02 != 0 { cursor += 4 } // mtime
                if fileFlags & 0x04 != 0 { cursor += 4 } // data CRC
                guard let (compression, n4) = readVint(bytes, cursor),
                      let (_, n5) = readVint(bytes, n4),       // hostOS
                      let (nameLength, n6) = readVint(bytes, n5) else { break }
                cursor = n6
                let nameEnd = min(cursor + nameLength, bytes.count)
                let name = String(bytes: Array(bytes[cursor..<nameEnd]), encoding: .utf8) ?? ""
                let method = (compression >> 7) & 0x7
                let isImage = ComicPages.imageExts.contains(
                    (name as NSString).pathExtension.lowercased())
                if method != 0 {
                    if isImage { throw compressedError }
                } else {
                    let dataEnd = min(dataStart + dataSize, bytes.count)
                    if dataEnd >= dataStart {
                        result.append((name, Data(bytes[dataStart..<dataEnd])))
                    }
                }
            }
            pos = dataStart + dataSize
        }
        return result
    }

    /// RAR5 vint：每字节低 7 位小端序，最高位表示继续
    static func readVint(_ bytes: [UInt8], _ offset: Int) -> (value: Int, next: Int)? {
        var value = 0
        var shift = 0
        var pos = offset
        while pos < bytes.count, shift < 63 {
            let byte = bytes[pos]
            pos += 1
            value |= Int(byte & 0x7F) << shift
            shift += 7
            if byte & 0x80 == 0 { return (value, pos) }
        }
        return nil
    }
}

// MARK: - UMD（文本型）

/// UMD 文本型（D-13）：头 89 9B 9A DE，'#' 分隔块顺序解析——
/// 0x01 文件头（第 10 字节 1=文本 2=漫画，漫画明确不支持）、
/// 属性块 0x02 标题/0x03 作者等（'#' 类型 0 0 长度字节，长度=内容字节+5，UTF-16LE）、
/// 0x0B 正文总长、0x83 章节偏移、0x84 章名（大块：随机数 '$' 随机数 长度 u32，
/// 长度=载荷+9）、'$' 正文 zlib 块（长度=压缩字节+9）、0xF1 块尾、0x81 块索引、0x0C 文件尾。
/// 结构经 umdlib 写入端源码核实；真实文件未实测，解析全程防御性校验。
enum UMDParser {
    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let bytes = [UInt8](try Data(contentsOf: url))
        guard bytes.count > 12, Array(bytes[0..<4]) == [0x89, 0x9B, 0x9A, 0xDE] else {
            throw ParseError.corrupt("不是 UMD 文件（头签名不匹配）")
        }
        var title: String?
        var author = ""
        var totalContentLength = 0
        var chapterOffsets: [Int] = []
        var chapterTitles: [String] = []
        var content = Data() // 解压后的 UTF-16LE 正文拼接

        var pos = 4
        while pos < bytes.count {
            let marker = bytes[pos]
            if marker == 0x24 { // '$' 正文 zlib 块
                guard pos + 9 <= bytes.count else { break }
                let length = ByteReader.u32le(bytes, pos + 5)
                let payload = length - 9
                guard payload > 0, pos + 9 + payload <= bytes.count else {
                    throw ParseError.corrupt("UMD 正文块长度越界")
                }
                let chunk = Data(bytes[(pos + 9)..<(pos + 9 + payload)])
                content += try inflateZlib(chunk)
                pos += 9 + payload
                continue
            }
            guard marker == 0x23, pos + 5 <= bytes.count else { // '#'
                throw ParseError.corrupt("UMD 块分隔符异常（偏移 \(pos)）")
            }
            let type = bytes[pos + 1]
            switch type {
            case 0x01: // 文件头：'#' 01 00 00 08 类型字节 随机2
                let bookType = bytes.count > pos + 5 ? bytes[pos + 5] : 1
                if bookType == 2 {
                    throw ParseError.unsupportedFeature("漫画型 UMD 暂不支持（仅支持文本型 UMD）")
                }
                pos += 8
            case 0x02...0x0A: // 属性块：长度字节 = 内容字节 + 5
                let length = Int(bytes[pos + 4])
                let payload = max(0, length - 5)
                let start = pos + 5
                let end = min(start + payload, bytes.count)
                let value = String(data: Data(bytes[start..<end]), encoding: .utf16LittleEndian)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0 \t\r\n")) ?? ""
                if type == 0x02, !value.isEmpty { title = value }
                if type == 0x03 { author = value }
                pos += 5 + payload
            case 0x0B: // 正文总长：'#' 0B 00 00 09 u32
                totalContentLength = ByteReader.u32le(bytes, pos + 5)
                pos += 9
            case 0x83, 0x84, 0x81, 0x82, 0x87: // 大块
                let (payload, next) = try bigBlock(bytes, pos)
                if type == 0x83 {
                    chapterOffsets = stride(from: 0, to: payload.count - 3, by: 4)
                        .map { ByteReader.u32le(payload, $0) }
                } else if type == 0x84 {
                    chapterTitles = parseChapterTitles(payload)
                }
                // 0x81 块索引 / 0x82 封面 / 0x87 页偏移：跳过不渲染
                pos = next
            case 0xF1: // 正文块尾：'#' F1 00 00 15 + 16 字节零
                pos += 21
            case 0x0C: // 文件尾
                pos = bytes.count
            default:
                throw ParseError.corrupt("UMD 未知块类型 0x\(String(type, radix: 16))")
            }
        }

        guard !content.isEmpty else { throw ParseError.emptyContent }
        if totalContentLength > 0, content.count > totalContentLength {
            content = content.prefix(totalContentLength)
        }
        let chapters = makeChapters(content: content, offsets: chapterOffsets,
                                    titles: chapterTitles)
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: title ?? (fallbackTitle ?? BookParser.fallbackTitle(url)),
                          author: author, chapters: chapters)
    }

    /// 大块：'#' 类型 00 标志 09 随机4 '$' 随机4 长度u32（=载荷+9）载荷
    private static func bigBlock(_ bytes: [UInt8], _ pos: Int) throws -> ([UInt8], Int) {
        guard pos + 18 <= bytes.count, bytes[pos + 9] == 0x24 else {
            throw ParseError.corrupt("UMD 大块结构异常（偏移 \(pos)）")
        }
        let length = ByteReader.u32le(bytes, pos + 14)
        let payload = length - 9
        guard payload >= 0, pos + 18 + payload <= bytes.count else {
            throw ParseError.corrupt("UMD 大块长度越界")
        }
        return (Array(bytes[(pos + 18)..<(pos + 18 + payload)]), pos + 18 + payload)
    }

    /// 章名载荷：每条 1 字节长度（UTF-16LE 字节数）+ 内容
    private static func parseChapterTitles(_ payload: [UInt8]) -> [String] {
        var titles: [String] = []
        var pos = 0
        while pos < payload.count {
            let length = Int(payload[pos])
            pos += 1
            let end = min(pos + length, payload.count)
            let title = String(data: Data(payload[pos..<end]), encoding: .utf16LittleEndian)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0 \t\r\n")) ?? ""
            titles.append(title)
            pos = end
        }
        return titles
    }

    private static func makeChapters(content: Data, offsets: [Int],
                                     titles: [String]) -> [Chapter] {
        func paragraphs(_ data: Data) -> [String] {
            let text = String(data: data, encoding: .utf16LittleEndian) ?? ""
            return text
                .replacingOccurrences(of: "\u{2029}", with: "\n")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        guard !offsets.isEmpty else {
            let body = paragraphs(content)
            return body.isEmpty ? [] : [Chapter(index: 0, title: "正文", paragraphs: body)]
        }
        var chapters: [Chapter] = []
        for (i, offset) in offsets.enumerated() {
            let end = i + 1 < offsets.count ? offsets[i + 1] : content.count
            guard offset >= 0, offset < end, end <= content.count else { continue }
            let body = paragraphs(content.subdata(in: offset..<end))
            let title = i < titles.count && !titles[i].isEmpty
                ? titles[i] : "第\(i + 1)章"
            if !body.isEmpty {
                chapters.append(Chapter(index: chapters.count, title: title, paragraphs: body))
            }
        }
        return chapters
    }

    /// zlib 流解压：去掉 2 字节 zlib 头与 4 字节 Adler32，
    /// 用 Compression 框架 COMPRESSION_ZLIB（raw deflate）解。
    static func inflateZlib(_ data: Data) throws -> Data {
        guard data.count > 6 else { throw ParseError.corrupt("UMD zlib 块过短") }
        let raw = data.subdata(in: 2..<(data.count - 4))
        var capacity = max(raw.count * 4, 65536)
        for _ in 0..<6 {
            var destination = Data(count: capacity)
            let written = destination.withUnsafeMutableBytes { dst -> Int in
                raw.withUnsafeBytes { src -> Int in
                    guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    else { return 0 }
                    return compression_decode_buffer(dstBase, capacity, srcBase, raw.count,
                                                     nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0, written < capacity {
                return destination.prefix(written)
            }
            if written == 0 {
                throw ParseError.corrupt("UMD 正文 zlib 解压失败")
            }
            capacity *= 2 // 恰好填满可能被截断，放大重试
        }
        throw ParseError.corrupt("UMD 正文 zlib 解压失败（输出过大）")
    }
}

// MARK: - CHM（仅未压缩段）

/// CHM：ITSF 头 → ITSP 目录 → PMGL 块条目（ENCINT 编码）。
/// 抽 HTML 主题成章：Uncompressed 段（section 0）直读；
/// MSCompressed 段（section 1）走 LZXDecoder（实验性，未经真实 CHM
/// 样本验证——解出后做合理性校验，不过则明确报错，不出乱码章节）。
enum CHMParser {
    struct Entry {
        var name: String
        var section: Int
        var offset: Int
        var length: Int
    }

    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let bytes = [UInt8](try Data(contentsOf: url))
        let (entries, contentOffset) = try directory(bytes)
        let htmlEntries = entries.filter {
            let lower = $0.name.lowercased()
            return (lower.hasSuffix(".htm") || lower.hasSuffix(".html"))
                && !$0.name.hasPrefix("::")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !htmlEntries.isEmpty else {
            throw ParseError.corrupt("CHM 内没有 HTML 主题")
        }
        // MSCompressed 段（section 1）整段 LZX 解压（实验性）。
        // HTML 在压缩段时失败明确报错（原行为）；只有图片在压缩段
        // 时解压失败降级为无图，正文照常读（第十波 D-48）
        var compressedSection: [UInt8]?
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "bmp", "webp"]
        let hasCompressedImage = entries.contains {
            $0.section == 1 && imageExts.contains(
                ($0.name as NSString).pathExtension.lowercased())
        }
        if htmlEntries.contains(where: { $0.section == 1 }) {
            compressedSection = try decompressMSCompressed(
                entries: entries, bytes: bytes, contentOffset: contentOffset)
        } else if hasCompressedImage {
            compressedSection = try? decompressMSCompressed(
                entries: entries, bytes: bytes, contentOffset: contentOffset)
        }
        // 图片条目索引：规范化路径（去前导 /、小写）-> 条目
        var imageEntries: [String: Entry] = [:]
        for entry in entries where !entry.name.hasPrefix("::") {
            let key = entry.name.hasPrefix("/")
                ? String(entry.name.dropFirst()).lowercased()
                : entry.name.lowercased()
            imageEntries[key] = entry
        }
        var writer = InlineImageWriter(workDir: workDir, prefix: "chm")
        func entryBytes(_ entry: Entry) -> Data? {
            if entry.section == 1 {
                guard let section = compressedSection,
                      entry.offset >= 0, entry.length >= 0,
                      entry.offset + entry.length <= section.count
                else { return nil }
                return Data(section[entry.offset..<(entry.offset + entry.length)])
            }
            guard entry.section == 0 else { return nil }
            let start = contentOffset + entry.offset
            guard entry.offset >= 0, entry.length >= 0,
                  start >= 0, start + entry.length <= bytes.count
            else { return nil }
            return Data(bytes[start..<(start + entry.length)])
        }
        if let other = htmlEntries.first(where: { $0.section != 0 && $0.section != 1 }) {
            throw ParseError.unsupportedFeature(
                "CHM 条目 \(other.name) 在未知内容段 \(other.section)，暂不支持")
        }
        var chapters: [Chapter] = []
        var bookTitle: String?
        for entry in htmlEntries {
            let data: Data
            if entry.section == 1 {
                guard let section = compressedSection,
                      entry.offset >= 0, entry.length >= 0,
                      entry.offset + entry.length <= section.count else {
                    throw ParseError.corrupt(
                        "CHM 条目 \(entry.name) 超出 MSCompressed 段解压范围")
                }
                let slice = Array(section[entry.offset..<(entry.offset + entry.length)])
                try validateDecodedHTML(slice, entryName: entry.name)
                data = Data(slice)
            } else {
                let start = contentOffset + entry.offset
                let end = min(start + entry.length, bytes.count)
                guard start >= 0, start < end else { continue }
                data = Data(bytes[start..<end])
            }
            guard let html = TXTParser.decode(data) else { continue }
            // 内嵌图按原文位置（第十波）：src 相对主题目录解析，
            // 条目缺失/段解不出/格式判不出跳过该图不崩
            let entryDir = (entry.name as NSString).deletingLastPathComponent
            let split = InlineImageExtractor.split(html: html) { src in
                let path = InlineImageExtractor.resolveRelative(
                    baseDir: entryDir.hasPrefix("/")
                        ? String(entryDir.dropFirst()) : entryDir,
                    src: src).lowercased()
                guard let imageEntry = imageEntries[path]
                        ?? imageEntries[String(path.drop(while: { $0 == "/" }))],
                      let imageData = entryBytes(imageEntry),
                      let ext = InlineImageExtractor.imageExtension(data: imageData)
                else { return nil }
                return writer.save(key: path, data: imageData, ext: ext)
            }
            let paragraphs = split.paragraphs
            guard !paragraphs.isEmpty || !split.inlineImages.isEmpty else { continue }
            let heading = TextCleaner.firstMatch("<title[^>]*>(.*?)</title>", in: html)
                .map(TextCleaner.stripTags)
                ?? TextCleaner.firstMatch("<h[1-3][^>]*>(.*?)</h[1-3]>", in: html)
                    .map(TextCleaner.stripTags)
                ?? (entry.name as NSString).lastPathComponent
            if bookTitle == nil { bookTitle = heading }
            var body = paragraphs
            var inlineImages = split.inlineImages
            if body.first == heading {
                body.removeFirst()
                inlineImages = inlineImages.map {
                    InlineImage(paragraphIndex: max($0.paragraphIndex - 1, 0),
                                fileName: $0.fileName)
                }
            }
            chapters.append(Chapter(index: chapters.count, title: heading,
                                    paragraphs: body, inlineImages: inlineImages))
        }
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: bookTitle ?? (fallbackTitle ?? BookParser.fallbackTitle(url)),
                          author: "", chapters: chapters)
    }

    // MARK: MSCompressed 段 LZX 解压（实验性）

    /// 系统条目名（ClamAV chmunpack.c 的 CHM_SYS_*_NAME）
    private static let controlDataName = "::DataSpace/Storage/MSCompressed/ControlData"
    private static let contentName = "::DataSpace/Storage/MSCompressed/Content"
    private static let resetTableName =
        "::DataSpace/Storage/MSCompressed/Transform/{7FC28940-9D31-11D0-9B27-00A0C91E9C7C}/InstanceData/ResetTable"

    /// 读 ControlData（窗口/reset interval）+ ResetTable（每帧压缩偏移），
    /// 整段解压 MSCompressed。结构来源：ClamAV chmunpack.c read_sys_control /
    /// read_sys_reset_table 与 Apache Tika ChmLzxcControlData/ResetTable：
    /// ControlData：u32 长、'LZXC'、u32 版本、u32 reset interval、u32 窗口大小
    /// （版本 1 单位字节，版本 2 单位 32KB 块）、u32 cache/未知；
    /// ResetTable：u32 版本、u32 条目数、u32 条目大小(4/8)、u32 表头长、
    /// u64 解压长、u64 压缩长、u64 帧长(0x8000)，随后每条目一个帧压缩偏移。
    private static func decompressMSCompressed(entries: [Entry], bytes: [UInt8],
                                               contentOffset: Int) throws -> [UInt8] {
        func systemEntry(_ name: String) throws -> Entry {
            guard let entry = entries.first(where: { $0.name == name }) else {
                throw ParseError.unsupportedFeature(
                    "该 CHM 缺少 \(name)，无法定位 LZX 压缩参数（实验性 CHM LZX 解码）")
            }
            guard entry.section == 0 else {
                throw ParseError.corrupt("CHM 系统条目 \(name) 不在未压缩段")
            }
            return entry
        }
        func section0Bytes(_ entry: Entry) throws -> [UInt8] {
            let start = contentOffset + entry.offset
            guard entry.offset >= 0, entry.length >= 0,
                  start >= 0, start + entry.length <= bytes.count else {
                throw ParseError.corrupt("CHM 系统条目 \(entry.name) 超出文件范围")
            }
            return Array(bytes[start..<(start + entry.length)])
        }

        let control = try section0Bytes(systemEntry(controlDataName))
        guard control.count >= 24, ByteReader.ascii(control, 4, 4) == "LZXC" else {
            throw ParseError.corrupt("CHM ControlData 签名/长度异常")
        }
        let version = ByteReader.u32le(control, 8)
        let multiplier: Int
        switch version {
        case 1: multiplier = 1
        case 2: multiplier = LZXDecoder.frameSize
        default:
            throw ParseError.unsupportedFeature(
                "CHM ControlData 版本 \(version) 暂不支持（仅 1/2）")
        }
        let resetInterval = ByteReader.u32le(control, 12) * multiplier
        let windowSize = ByteReader.u32le(control, 16) * multiplier
        guard windowSize >= 32768, windowSize <= 2097152,
              windowSize & (windowSize - 1) == 0 else {
            throw ParseError.unsupportedFeature(
                "CHM LZX 窗口大小 \(windowSize) 暂不支持（仅 32KB…2MB 的 2 的幂）")
        }
        let windowBits = Int(log2(Double(windowSize)).rounded())
        guard resetInterval > 0, resetInterval % LZXDecoder.frameSize == 0 else {
            throw ParseError.corrupt(
                "CHM LZX reset interval \(resetInterval) 不是 32KB 的整数倍")
        }

        let resetTable = try section0Bytes(systemEntry(resetTableName))
        guard resetTable.count >= 40 else {
            throw ParseError.corrupt("CHM ResetTable 长度异常")
        }
        let frameCount = ByteReader.u32le(resetTable, 4)
        let entrySize = ByteReader.u32le(resetTable, 8)
        let tableOffset = ByteReader.u32le(resetTable, 12)
        let uncompressedLength = ByteReader.u64le(resetTable, 16)
        let compressedLength = ByteReader.u64le(resetTable, 24)
        let frameLength = ByteReader.u64le(resetTable, 32)
        guard frameLength == LZXDecoder.frameSize else {
            throw ParseError.unsupportedFeature(
                "CHM ResetTable 帧长 \(frameLength) 暂不支持（仅 32768）")
        }
        guard entrySize == 4 || entrySize == 8, tableOffset >= 40,
              tableOffset + frameCount * entrySize <= resetTable.count else {
            throw ParseError.corrupt("CHM ResetTable 条目参数异常")
        }
        guard uncompressedLength >= 0, uncompressedLength <= 256 * 1024 * 1024 else {
            throw ParseError.unsupportedFeature(
                "CHM MSCompressed 段解压后 \(uncompressedLength) 字节，超出上限（256MB）")
        }
        let expectedFrames = (uncompressedLength + LZXDecoder.frameSize - 1)
            / LZXDecoder.frameSize
        guard frameCount >= expectedFrames else {
            throw ParseError.corrupt(
                "CHM ResetTable 帧数 \(frameCount) 少于解压长所需 \(expectedFrames)")
        }
        var frameOffsets: [Int] = []
        frameOffsets.reserveCapacity(expectedFrames)
        for i in 0..<expectedFrames {
            let at = tableOffset + i * entrySize
            frameOffsets.append(entrySize == 4
                ? ByteReader.u32le(resetTable, at)
                : ByteReader.u64le(resetTable, at))
        }

        let contentEntry = try systemEntry(contentName)
        var compressed = try section0Bytes(contentEntry)
        if compressedLength > 0, compressedLength < compressed.count {
            compressed = Array(compressed.prefix(compressedLength))
        }
        return try LZXDecoder.decompress(
            compressed: compressed, windowBits: windowBits,
            resetIntervalFrames: resetInterval / LZXDecoder.frameSize,
            uncompressedLength: uncompressedLength,
            frameOffsets: frameOffsets, intelMode: .chmFixed)
    }

    /// 解压结果合理性校验：实验性解码若与该文件不兼容，宁可明确报错
    /// 也不出乱码章节。可打印比例（ASCII 可打印/空白/≥0x80 的 GBK·UTF-8
    /// 字节）须 ≥90%，且须含 HTML 标签尖括号。
    private static func validateDecodedHTML(_ data: [UInt8], entryName: String) throws {
        guard !data.isEmpty else { return }
        var printable = 0
        var hasOpen = false
        var hasClose = false
        for byte in data {
            if byte == 0x3C { hasOpen = true }
            if byte == 0x3E { hasClose = true }
            if byte == 9 || byte == 10 || byte == 13
                || (byte >= 0x20 && byte <= 0x7E) || byte >= 0x80 {
                printable += 1
            }
        }
        let ratio = Double(printable) / Double(data.count)
        guard ratio >= 0.90, hasOpen, hasClose else {
            throw ParseError.corrupt(
                "CHM LZX 解压结果合理性校验失败（条目 \(entryName)，可打印比例 "
                + "\(Int(ratio * 100))%）：实验性 CHM LZX 解码可能不兼容该文件")
        }
    }

    /// ITSF 头（96 字节）：签名、版本、头长、时间、语言、2×GUID、
    /// section0 偏移/长 @56/64、section1（目录）偏移/长 @72/80、contentOffset @88。
    /// ITSP 目录头（84 字节）：签名、版本、头长、未知、chunkSize @16、密度、深度、
    /// root @28、firstPMGL @32、lastPMGL @36、未知、chunk 数 @44……
    /// PMGL 块：签名、freeSpace u32、未知 u32、prev i32、next i32，随后条目
    /// （nameLen/name/section/offset/length 均 ENCINT），尾部 quickref 占 freeSpace。
    static func directory(_ bytes: [UInt8]) throws -> (entries: [Entry], contentOffset: Int) {
        guard bytes.count >= 96, ByteReader.ascii(bytes, 0, 4) == "ITSF" else {
            throw ParseError.corrupt("不是 CHM 文件（ITSF 签名不匹配）")
        }
        let dirOffset = ByteReader.u64le(bytes, 72)
        let contentOffset = ByteReader.u64le(bytes, 88)
        guard dirOffset + 84 <= bytes.count,
              ByteReader.ascii(bytes, dirOffset, 4) == "ITSP" else {
            throw ParseError.corrupt("CHM 目录（ITSP）损坏")
        }
        let chunkSize = ByteReader.u32le(bytes, dirOffset + 16)
        let firstPMGL = ByteReader.u32le(bytes, dirOffset + 32)
        let lastPMGL = ByteReader.u32le(bytes, dirOffset + 36)
        let chunkCount = ByteReader.u32le(bytes, dirOffset + 44)
        guard chunkSize > 0, chunkCount > 0, chunkCount < 100000 else {
            throw ParseError.corrupt("CHM 目录参数异常")
        }
        var entries: [Entry] = []
        let chunksStart = dirOffset + 84
        var index = firstPMGL
        var visited = 0
        while index >= 0, index < chunkCount, visited <= chunkCount {
            visited += 1
            let chunkStart = chunksStart + index * chunkSize
            guard chunkStart + 20 <= bytes.count,
                  ByteReader.ascii(bytes, chunkStart, 4) == "PMGL" else { break }
            let freeSpace = ByteReader.u32le(bytes, chunkStart + 4)
            let nextChunk = Int32(bitPattern: UInt32(ByteReader.u32le(bytes, chunkStart + 16)))
            let entriesEnd = min(chunkStart + chunkSize - freeSpace, bytes.count)
            var pos = chunkStart + 20
            while pos < entriesEnd {
                guard let (nameLength, p1) = readEncint(bytes, pos), nameLength > 0,
                      p1 + nameLength <= entriesEnd else { break }
                let name = String(bytes: Array(bytes[p1..<(p1 + nameLength)]),
                                  encoding: .utf8) ?? ""
                guard let (section, p2) = readEncint(bytes, p1 + nameLength),
                      let (offset, p3) = readEncint(bytes, p2),
                      let (length, p4) = readEncint(bytes, p3) else { break }
                entries.append(Entry(name: name, section: section,
                                     offset: offset, length: length))
                pos = p4
            }
            if index == lastPMGL { break }
            index = Int(nextChunk)
        }
        guard !entries.isEmpty else { throw ParseError.corrupt("CHM 目录为空") }
        return (entries, contentOffset)
    }

    /// CHM ENCINT：大端 7 位组，最高位为继续标记
    static func readEncint(_ bytes: [UInt8], _ offset: Int) -> (value: Int, next: Int)? {
        var value = 0
        var pos = offset
        while pos < bytes.count {
            let byte = bytes[pos]
            pos += 1
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 { return (value, pos) }
            if pos - offset > 9 { return nil }
        }
        return nil
    }
}
