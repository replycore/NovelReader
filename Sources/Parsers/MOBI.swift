import Foundation

/// MOBI / AZW / AZW3(KF8) / PRC 解析（D-13）。
/// PDB 记录表 → PalmDOC 头 → MOBI 头/EXTH → 文本记录解压拼 HTML → 分段切章。
/// - compression 1 无压缩、2 PalmDOC LZ77、17480 HUFF/CDIC（HuffCdic.swift）真解；
///   HUFF 记录缺失/签名不对/解码失败抛 ParseError.corrupt 带原因。
/// - encryption 非 0 抛 DRM 错误。
/// - AZW3/KF8（fileVersion ≥ 8 且 FDST 记录存在）：按骨架/片段索引重组 flow 0
///   的 XHTML 再切章（图片不渲染）；索引缺失或重组任一步对不上时退回直抽
///   文本记录（骨架+片段原文拼接，靠 mbp:pagebreak 与 h1/h2 切章），不整本失败。
///   MOBI+KF8 合并文件（BOUNDARY）的 KF8 部分未处理，走直抽。
/// - 内嵌图（第九波 D-46）：MOBI 头 firstImageIndex（记录 0 偏移 108）
///   起的图片记录，按 img recindex（经典 MOBI，1 起）与
///   kindle:embed:XXXX（KF8，base32 序号）引用提取落盘
///   workDir/images/，按原文位置插入。KF8 embed 序号映射未经
///   真实样本验证（见 DESIGN D-46 风险），recindex 为规格直读。
enum MOBIParser {

    static func parse(url: URL, workDir: URL? = nil, fallbackTitle: String? = nil) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        let records = try pdbRecords(bytes)
        guard let record0 = records.first, record0.count >= 16 else {
            throw ParseError.corrupt("MOBI 记录 0 缺失或过短")
        }

        // PalmDOC 头（记录 0 前 16 字节，大端）
        let compression = be16(record0, 0)
        let textLength = Int(be32(record0, 4))
        let textRecordCount = Int(be16(record0, 8))
        let encryption = be16(record0, 12)
        if encryption != 0 { throw ParseError.drmProtected }
        guard compression == 1 || compression == 2 || compression == 17480 else {
            throw ParseError.corrupt("MOBI 未知压缩类型 \(compression)")
        }

        // MOBI 头（记录 0 偏移 16 起）；老 PRC 可能没有 MOBI 头
        var encoding: UInt32 = 1252
        var extraDataFlags: UInt32 = 0
        var fileVersion: UInt32 = 0
        var huffmanRecordOffset: UInt32 = 0
        var huffmanRecordCount: UInt32 = 0
        var firstImageIndex: UInt32 = 0xFFFF_FFFF
        var fdstRecord: UInt32 = 0xFFFF_FFFF
        var fragmentIndexRecord: UInt32 = 0xFFFF_FFFF
        var skeletonIndexRecord: UInt32 = 0xFFFF_FFFF
        var fullName: String?
        var exthTitle: String?
        var exthAuthor: String?
        let hasMOBI = record0.count >= 20
            && Array(record0[16..<20]) == Array("MOBI".utf8)
        if hasMOBI {
            let headerLength = Int(be32(record0, 20))
            if record0.count >= 32 { encoding = be32(record0, 28) }
            if record0.count >= 40 { fileVersion = be32(record0, 36) }
            // HUFF/CDIC 记录位置（记录 0 偏移 112/116）
            if record0.count >= 120 {
                huffmanRecordOffset = be32(record0, 112)
                huffmanRecordCount = be32(record0, 116)
            }
            // firstImageIndex（记录 0 偏移 108）：图片记录起始
            if record0.count >= 112 { firstImageIndex = be32(record0, 108) }
            // KF8 字段（记录 0 偏移 192 FDST、248 片段索引、252 骨架索引）
            if record0.count >= 196 { fdstRecord = be32(record0, 192) }
            if record0.count >= 256 {
                fragmentIndexRecord = be32(record0, 248)
                skeletonIndexRecord = be32(record0, 252)
            }
            if record0.count >= 92 {
                let nameOffset = Int(be32(record0, 84))
                let nameLength = Int(be32(record0, 88))
                if nameOffset >= 0, nameLength > 0,
                   nameOffset + nameLength <= record0.count {
                    fullName = decodeText(Array(record0[nameOffset..<(nameOffset + nameLength)]),
                                          encoding: encoding)
                }
            }
            if record0.count >= 244 { extraDataFlags = be32(record0, 240) }
            // EXTH 紧跟 MOBI 头，exthFlags 在记录 0 偏移 128，bit 0x40 表示有 EXTH
            if record0.count >= 132, be32(record0, 128) & 0x40 != 0 {
                let exthStart = 16 + headerLength
                let exth = parseEXTH(record0, start: exthStart, encoding: encoding)
                exthTitle = exth[503]
                exthAuthor = exth[100]
            }
        }

        // HUFF/CDIC：先按 MOBI 头给的记录位置建解码器（1 条 HUFF + 若干 CDIC）
        var huffDecoder: HuffCdicDecoder?
        if compression == 17480 {
            let offset = Int(huffmanRecordOffset)
            let count = Int(huffmanRecordCount)
            guard hasMOBI, offset > 0, count >= 2,
                  offset + count <= records.count else {
                throw ParseError.corrupt(
                    "HUFF/CDIC：MOBI 头未给出有效的 HUFF/CDIC 记录位置"
                    + "（offset=\(huffmanRecordOffset)，count=\(huffmanRecordCount)）")
            }
            huffDecoder = try HuffCdicDecoder(
                huff: records[offset],
                cdics: Array(records[(offset + 1)..<(offset + count)]))
        }

        // 文本记录 1...textRecordCount，去 trailing entries 后按压缩方式解
        var textBytes: [UInt8] = []
        textBytes.reserveCapacity(max(textLength, 0))
        let available = min(textRecordCount, records.count - 1)
        guard available > 0 else { throw ParseError.corrupt("MOBI 无文本记录") }
        for i in 1...available {
            var record = records[i]
            if hasMOBI, extraDataFlags != 0 {
                record = stripTrailingEntries(record, flags: extraDataFlags)
            }
            if compression == 2 {
                textBytes += palmDocDecompress(record)
            } else if compression == 17480, let huffDecoder {
                textBytes += try huffDecoder.decode(record)
            } else {
                textBytes += record
            }
            if textLength > 0, textBytes.count >= textLength { break }
        }
        if textLength > 0, textBytes.count > textLength {
            textBytes = Array(textBytes.prefix(textLength))
        }
        guard !textBytes.isEmpty else { throw ParseError.emptyContent }

        // KF8：version ≥ 8 且 FDST 存在时按骨架/片段重组 flow 0；
        // 重组失败（索引缺失/对不上）退回直抽原文，不整本失败。
        var htmlBytes = textBytes
        if hasMOBI, fileVersion >= 8,
           let reassembled = kf8Reassemble(
               rawText: textBytes, records: records,
               fdstRecord: fdstRecord,
               fragmentIndexRecord: fragmentIndexRecord,
               skeletonIndexRecord: skeletonIndexRecord) {
            htmlBytes = reassembled
        }
        let html = decodeText(htmlBytes, encoding: encoding)

        let pdbName = pdbTitle(bytes)
        let title = exthTitle ?? fullName ?? pdbName ?? (fallbackTitle ?? BookParser.fallbackTitle(url))
        // 内嵌图提取（D-46）：recindex/kindle:embed → 图片记录落盘
        var extractedImages: [Int: String] = [:]
        func extractImage(recordIndex: Int) -> String? {
            guard let workDir, records.indices.contains(recordIndex) else { return nil }
            if let existing = extractedImages[recordIndex] { return existing }
            let data = Data(records[recordIndex])
            guard !data.isEmpty else { return nil }
            let name = "mobi-\(recordIndex).\(imageExtension(data))"
            let dir = workDir.appendingPathComponent("images", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                try data.write(to: dir.appendingPathComponent(name))
            } catch { return nil }
            extractedImages[recordIndex] = name
            return name
        }
        let chapters = chapters(fromMOBIHTML: html) { source in
            guard firstImageIndex != 0xFFFF_FFFF else { return nil }
            let base = Int(firstImageIndex)
            if source.hasPrefix("recindex:"),
               let n = Int(source.dropFirst("recindex:".count)), n >= 1 {
                return extractImage(recordIndex: base + n - 1)
            }
            if source.hasPrefix("kindle:embed:") {
                let token = String(source.dropFirst("kindle:embed:".count))
                    .split(separator: "?").first.map(String.init) ?? ""
                if let n = Int(token, radix: 32), n >= 1 {
                    return extractImage(recordIndex: base + n - 1)
                }
            }
            return nil
        }
        guard !chapters.isEmpty else { throw ParseError.emptyContent }
        return ParsedBook(title: title, author: exthAuthor ?? "", chapters: chapters)
    }

    // MARK: PDB 记录表

    /// PDB 头 78 字节：名称 32、属性/版本/时间等、type 60、creator 64、
    /// 记录数 BE u16 @76；随后每条记录 8 字节（偏移 BE u32 + 属性/ID 4 字节）。
    static func pdbRecords(_ bytes: [UInt8]) throws -> [[UInt8]] {
        guard bytes.count >= 78 else { throw ParseError.corrupt("文件过短，不是 PDB/MOBI") }
        let count = Int(be16(bytes, 76))
        guard count > 0, bytes.count >= 78 + count * 8 else {
            throw ParseError.corrupt("PDB 记录表损坏")
        }
        var offsets: [Int] = []
        for i in 0..<count {
            offsets.append(Int(be32(bytes, 78 + i * 8)))
        }
        var records: [[UInt8]] = []
        for i in 0..<count {
            let start = offsets[i]
            let end = i + 1 < count ? offsets[i + 1] : bytes.count
            guard start >= 0, start <= end, end <= bytes.count else {
                throw ParseError.corrupt("PDB 记录偏移越界")
            }
            records.append(Array(bytes[start..<end]))
        }
        return records
    }

    static func pdbTitle(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 32 else { return nil }
        let name = bytes[0..<32].prefix { $0 != 0 }
        let text = String(bytes: Array(name), encoding: .utf8)?
            .trimmingCharacters(in: .whitespaces)
        return (text?.isEmpty == false) ? text : nil
    }

    // MARK: EXTH

    /// EXTH：标识 "EXTH"、总长 u32、条数 u32，随后每条 type/length/value（length 含头 8）。
    static func parseEXTH(_ record0: [UInt8], start: Int, encoding: UInt32) -> [UInt32: String] {
        var result: [UInt32: String] = [:]
        guard start >= 0, start + 12 <= record0.count,
              Array(record0[start..<(start + 4)]) == Array("EXTH".utf8) else { return result }
        let totalLength = Int(be32(record0, start + 4))
        let count = Int(be32(record0, start + 8))
        var pos = start + 12
        let limit = min(start + totalLength, record0.count)
        for _ in 0..<count {
            guard pos + 8 <= limit else { break }
            let type = be32(record0, pos)
            let length = Int(be32(record0, pos + 4))
            guard length >= 8, pos + length <= limit + 8 else { break }
            let valueEnd = min(pos + length, record0.count)
            if valueEnd > pos + 8 {
                let value = decodeText(Array(record0[(pos + 8)..<valueEnd]), encoding: encoding)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\0 \t\r\n"))
                if !value.isEmpty, result[type] == nil { result[type] = value }
            }
            pos += length
        }
        return result
    }

    // MARK: trailing entries

    /// extraDataFlags：bit0 = 末尾多字节字符重叠标记；其余每个置位 bit 对应一条
    /// 以向后变长整数编码长度的 trailing entry（KindleUnpack 同款算法）。
    static func stripTrailingEntries(_ record: [UInt8], flags: UInt32) -> [UInt8] {
        var size = record.count
        var testFlags = flags >> 1
        while testFlags != 0 {
            if testFlags & 1 != 0 {
                size -= variableLengthIntegerSize(record, end: size)
            }
            testFlags >>= 1
        }
        if flags & 1 != 0, size > 0 {
            size -= Int(record[size - 1] & 0x3) + 1
        }
        guard size >= 0 else { return [] }
        return Array(record.prefix(size))
    }

    /// 从 end 向前读变长整数（每字节低 7 位，最高位为终止标记），返回其数值。
    private static func variableLengthIntegerSize(_ bytes: [UInt8], end: Int) -> Int {
        var value = 0
        var shift = 0
        var pos = end - 1
        while pos >= 0, shift < 28 {
            let byte = bytes[pos]
            value |= Int(byte & 0x7F) << shift
            shift += 7
            if byte & 0x80 != 0 { break }
            pos -= 1
        }
        return value
    }

    // MARK: PalmDOC LZ77

    /// PalmDOC LZ77 解码：
    /// 0x00 字面；0x01-0x08 后跟该数量字面字节；0x09-0x7F 字面；
    /// 0x80-0xBF 与下一字节组成回引用（距离 11 位、长度 3 位+3）；
    /// 0xC0-0xFF 输出空格 + (byte ^ 0x80)。
    static func palmDocDecompress(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count * 2)
        var i = 0
        while i < input.count {
            let byte = input[i]
            i += 1
            switch byte {
            case 0x00, 0x09...0x7F:
                out.append(byte)
            case 0x01...0x08:
                let count = Int(byte)
                for _ in 0..<count where i < input.count {
                    out.append(input[i])
                    i += 1
                }
            case 0x80...0xBF:
                guard i < input.count else { break }
                let next = input[i]
                i += 1
                let distance = (Int(byte & 0x3F) << 8 | Int(next)) >> 3
                let length = Int(next & 0x7) + 3
                guard distance > 0, distance <= out.count else { continue }
                var start = out.count - distance
                for _ in 0..<length {
                    out.append(out[start])
                    start += 1
                }
            default: // 0xC0...0xFF
                out.append(0x20)
                out.append(byte ^ 0x80)
            }
        }
        return out
    }

    // MARK: HTML 分章

    /// mbp:pagebreak 与 h1/h2 切章；无标记则整本一章。
    /// 图片记录扩展名按魔数判定（记录本身无文件名）
    static func imageExtension(_ data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8 { return "jpg" }
        if b.count >= 4, Array(b[0..<4]) == [0x89, 0x50, 0x4E, 0x47] { return "png" }
        if b.count >= 3, Array(b[0..<3]) == Array("GIF".utf8) { return "gif" }
        if b.count >= 12, Array(b[0..<4]) == Array("RIFF".utf8),
           Array(b[8..<12]) == Array("WEBP".utf8) { return "webp" }
        if b.count >= 2, Array(b[0..<2]) == Array("BM".utf8) { return "bmp" }
        return "img"
    }

    static func chapters(fromMOBIHTML html: String,
                         resolveImage: (String) -> String? = { _ in nil }) -> [Chapter] {
        var marked = html.replacingOccurrences(
            of: "(?i)<mbp:pagebreak[^>]*/>", with: "\u{1}CHAPTER\u{1}",
            options: .regularExpression)
        marked = marked.replacingOccurrences(
            of: "(?i)<mbp:pagebreak[^>]*>", with: "\u{1}CHAPTER\u{1}",
            options: .regularExpression)
        // h1/h2 前插入章节标记（首个标题不切，避免空首章在下面过滤）
        marked = marked.replacingOccurrences(
            of: "(?i)<h[12][\\s>]", with: "\u{1}CHAPTER\u{1}$0",
            options: .regularExpression)
        let parts = marked.components(separatedBy: "\u{1}CHAPTER\u{1}")
        var chapters: [Chapter] = []
        for part in parts {
            let split = InlineImageExtractor.split(html: part, resolve: resolveImage)
            let paragraphs = split.paragraphs
            guard !paragraphs.isEmpty || !split.inlineImages.isEmpty else { continue }
            let heading = TextCleaner.firstMatch("<h[1-6][^>]*>(.*?)</h[1-6]>", in: part)
                .map(TextCleaner.stripTags)
            var body = paragraphs
            var inlineImages = split.inlineImages
            if let heading, body.first == heading {
                body.removeFirst()
                inlineImages = inlineImages.map {
                    InlineImage(paragraphIndex: max($0.paragraphIndex - 1, 0),
                                fileName: $0.fileName)
                }
            }
            let title = heading ?? "第\(chapters.count + 1)章"
            chapters.append(Chapter(index: chapters.count, title: title,
                                    paragraphs: body, inlineImages: inlineImages))
        }
        return chapters
    }

    // MARK: KF8 骨架/片段重组
    //
    // 规格来源（2026-12-19 查公开规格后独立实现）：
    // - fileformats.org《AZW3 — Text, flows and links》：FDST 记录布局
    //   （'FDST' + tableOffset + flowCount + 每 flow 的 start/end 对，flow 0
    //   为全部 XHTML，其余为 CSS/SVG）；flow 0 内每文件 = 骨架后直接跟其片段；
    //   重组 = 取骨架字节，逐片段插入到「insertPosition − 骨架在 flow 0 的
    //   起点」处，insertPosition 按正在构建的文本计数（先插入的片段推移后者）。
    // - 同站《AZW3 — Skeleton, fragment and other indexes》：骨架索引 tag 1 =
    //   片段数、tag 6 = (骨架起点, 长度)；片段索引 key = insertPosition 十进制
    //   字符串，tag 3 = 文件号、tag 6 = (起点, 长度)，重组只用长度（片段紧跟
    //   骨架顺序存放）；MOBI 头偏移（记录 0 相对）FDST 192、片段索引 248、
    //   骨架索引 252、fileVersion 36。
    // - 同站《MOBI — Index and other records》：INDX 头字段、TAGX 表、条目
    //   （key 长度字节 + key + 控制字节 + 前向变长整数值）、控制字节掩码解码
    //   （掩码全置且多位时先读一个变长整数表示值区字节数）、IDXT 偏移表。
    // 任一步对不上返回 nil，调用方退回直抽路径。

    private struct INDXEntry {
        var key: String
        var tags: [Int: [Int]]
    }

    private struct INDXTagSpec {
        var tag: Int
        var valuesPerEntry: Int
        var mask: Int
        var endFlag: Bool
    }

    /// 重组 flow 0 的全部 XHTML 文件，文件间以 mbp:pagebreak 分隔；失败返回 nil。
    static func kf8Reassemble(rawText: [UInt8], records: [[UInt8]],
                              fdstRecord: UInt32,
                              fragmentIndexRecord: UInt32,
                              skeletonIndexRecord: UInt32) -> [UInt8]? {
        // FDST：取 flow 0 范围
        guard fdstRecord != 0xFFFF_FFFF, Int(fdstRecord) < records.count else { return nil }
        let fdst = records[Int(fdstRecord)]
        guard fdst.count >= 12, Array(fdst[0..<4]) == Array("FDST".utf8) else { return nil }
        let tableOffset = Int(be32(fdst, 4))
        let flowCount = Int(be32(fdst, 8))
        guard flowCount >= 1, tableOffset >= 12,
              tableOffset + flowCount * 8 <= fdst.count else { return nil }
        let flow0Start = Int(be32(fdst, tableOffset))
        let flow0End = Int(be32(fdst, tableOffset + 4))
        guard flow0Start >= 0, flow0Start <= flow0End, flow0End <= rawText.count
        else { return nil }
        let flow0 = Array(rawText[flow0Start..<flow0End])

        guard fragmentIndexRecord != 0xFFFF_FFFF,
              skeletonIndexRecord != 0xFFFF_FFFF,
              let skeletons = parseINDX(records: records, start: Int(skeletonIndexRecord)),
              let fragments = parseINDX(records: records, start: Int(fragmentIndexRecord)),
              !skeletons.isEmpty else { return nil }

        // 片段按文件号分组，组内保持索引顺序（即存放顺序）
        var fragmentsByFile: [Int: [(insertPosition: Int, length: Int)]] = [:]
        for fragment in fragments {
            guard let insertPosition = Int(fragment.key),
                  let fileNumber = fragment.tags[3]?.first,
                  let pair = fragment.tags[6], pair.count >= 2 else { return nil }
            fragmentsByFile[fileNumber, default: []].append(
                (insertPosition: insertPosition, length: pair[1]))
        }

        var files: [[UInt8]] = []
        for (fileNumber, skeleton) in skeletons.enumerated() {
            guard let fragmentCount = skeleton.tags[1]?.first,
                  let pair = skeleton.tags[6], pair.count >= 2 else { return nil }
            let skeletonStart = pair[0]
            let skeletonLength = pair[1]
            guard skeletonStart >= 0, skeletonLength >= 0,
                  skeletonStart + skeletonLength <= flow0.count else { return nil }
            let ownFragments = fragmentsByFile[fileNumber] ?? []
            guard ownFragments.count == fragmentCount else { return nil }

            var rebuilt = Array(flow0[skeletonStart..<(skeletonStart + skeletonLength)])
            // 片段紧跟骨架顺序存放，只用长度推进游标（同 KindleUnpack/calibre）
            var cursor = skeletonStart + skeletonLength
            for fragment in ownFragments {
                guard fragment.length >= 0, cursor + fragment.length <= flow0.count
                else { return nil }
                let piece = Array(flow0[cursor..<(cursor + fragment.length)])
                cursor += fragment.length
                let insertAt = fragment.insertPosition - skeletonStart
                guard insertAt >= 0, insertAt <= rebuilt.count else { return nil }
                rebuilt.insert(contentsOf: piece, at: insertAt)
            }
            files.append(rebuilt)
        }
        guard !files.isEmpty else { return nil }
        let separator = Array("\n<mbp:pagebreak/>\n".utf8)
        var joined: [UInt8] = []
        for (index, file) in files.enumerated() {
            if index > 0 { joined += separator }
            joined += file
        }
        return joined
    }

    /// 解析一个 INDX 索引（meta 记录 + 条目记录）；任一步对不上返回 nil。
    /// CNCX 字符串不读（骨架/片段重组不需要 tag 2 的选择器）。
    private static func parseINDX(records: [[UInt8]], start: Int) -> [INDXEntry]? {
        guard start >= 0, start < records.count else { return nil }
        let meta = records[start]
        guard meta.count >= 56, Array(meta[0..<4]) == Array("INDX".utf8) else { return nil }
        let headerLength = Int(be32(meta, 4))
        let entryRecordCount = Int(be32(meta, 24))
        guard entryRecordCount > 0, entryRecordCount <= 4096,
              start + 1 + entryRecordCount <= records.count else { return nil }

        // TAGX：优先头偏移 180 的 tagxStart（指向 'TAGX' 时），否则紧跟 INDX 头
        var tagxStart = headerLength
        if meta.count >= 184 {
            let candidate = Int(be32(meta, 180))
            if candidate >= 0, candidate + 4 <= meta.count,
               Array(meta[candidate..<(candidate + 4)]) == Array("TAGX".utf8) {
                tagxStart = candidate
            }
        }
        guard tagxStart >= 0, tagxStart + 12 <= meta.count,
              Array(meta[tagxStart..<(tagxStart + 4)]) == Array("TAGX".utf8)
        else { return nil }
        let tagxLength = Int(be32(meta, tagxStart + 4))
        let controlByteCount = Int(be32(meta, tagxStart + 8))
        guard tagxLength >= 12, (tagxLength - 12) % 4 == 0,
              tagxStart + tagxLength <= meta.count,
              controlByteCount >= 1, controlByteCount <= 8 else { return nil }
        var tagSpecs: [INDXTagSpec] = []
        for offset in stride(from: tagxStart + 12, to: tagxStart + tagxLength, by: 4) {
            tagSpecs.append(INDXTagSpec(tag: Int(meta[offset]),
                                    valuesPerEntry: Int(meta[offset + 1]),
                                    mask: Int(meta[offset + 2]),
                                    endFlag: meta[offset + 3] == 1))
        }
        guard !tagSpecs.isEmpty else { return nil }

        var entries: [INDXEntry] = []
        for recordIndex in (start + 1)..<(start + 1 + entryRecordCount) {
            let record = records[recordIndex]
            guard record.count >= 28,
                  Array(record[0..<4]) == Array("INDX".utf8) else { return nil }
            let idxtStart = Int(be32(record, 20))
            let entryCount = Int(be32(record, 24))
            guard entryCount >= 0, entryCount <= 65536,
                  idxtStart >= 0, idxtStart + 4 + entryCount * 2 <= record.count,
                  Array(record[idxtStart..<(idxtStart + 4)]) == Array("IDXT".utf8)
            else { return nil }
            var offsets: [Int] = []
            for i in 0..<entryCount {
                offsets.append(Int(be16(record, idxtStart + 4 + i * 2)))
            }
            for (i, entryStart) in offsets.enumerated() {
                let entryEnd = i + 1 < offsets.count ? offsets[i + 1] : idxtStart
                guard let entry = parseINDXEntry(record, start: entryStart, end: entryEnd,
                                                 tagSpecs: tagSpecs,
                                                 controlByteCount: controlByteCount)
                else { return nil }
                entries.append(entry)
            }
        }
        return entries
    }

    private static func parseINDXEntry(
        _ record: [UInt8], start: Int, end: Int,
        tagSpecs: [INDXTagSpec],
        controlByteCount: Int
    ) -> INDXEntry? {
        guard start >= 0, start < end, end <= record.count else { return nil }
        let keyLength = Int(record[start])
        let controlStart = start + 1 + keyLength
        guard controlStart + controlByteCount <= end else { return nil }
        let key = String(decoding: record[(start + 1)..<controlStart], as: UTF8.self)
        var pos = controlStart + controlByteCount
        var controlIndex = 0
        var tags: [Int: [Int]] = [:]
        for spec in tagSpecs {
            if spec.endFlag {
                controlIndex += 1
                continue
            }
            guard controlIndex < controlByteCount, spec.mask != 0 else { return nil }
            let value = Int(record[controlStart + controlIndex]) & spec.mask
            if value == 0 { continue }
            if value == spec.mask, spec.mask.nonzeroBitCount > 1 {
                // 掩码全置且多位：先读变长整数 = 值区字节数，再读满该字节数的变长整数
                guard let (byteCount, consumed) = forwardVWI(record, pos: pos, end: end)
                else { return nil }
                pos += consumed
                let valuesEnd = pos + byteCount
                guard valuesEnd <= end else { return nil }
                var values: [Int] = []
                while pos < valuesEnd {
                    guard let (v, used) = forwardVWI(record, pos: pos, end: valuesEnd)
                    else { return nil }
                    values.append(v)
                    pos += used
                }
                guard pos == valuesEnd else { return nil }
                tags[spec.tag] = values
            } else {
                let count = (value >> spec.mask.trailingZeroBitCount) * spec.valuesPerEntry
                guard count > 0, count <= 1024 else { return nil }
                var values: [Int] = []
                for _ in 0..<count {
                    guard let (v, used) = forwardVWI(record, pos: pos, end: end)
                    else { return nil }
                    values.append(v)
                    pos += used
                }
                tags[spec.tag] = values
            }
        }
        return INDXEntry(key: key, tags: tags)
    }

    /// 前向变长整数：每字节低 7 位，bit7 置位为末字节。返回 (值, 消费字节数)。
    private static func forwardVWI(_ bytes: [UInt8], pos: Int, end: Int) -> (Int, Int)? {
        var value = 0
        var consumed = 0
        while pos + consumed < end, consumed < 8 {
            let byte = bytes[pos + consumed]
            consumed += 1
            value = (value << 7) | Int(byte & 0x7F)
            if byte & 0x80 != 0 { return (value, consumed) }
        }
        return nil
    }

    // MARK: 工具

    static func decodeText(_ bytes: [UInt8], encoding: UInt32) -> String {
        let data = Data(bytes)
        if encoding == 65001, let s = String(data: data, encoding: .utf8) { return s }
        // 1252 及未知编码按 Windows-1252；中文 MOBI 多为 65001
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func be16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }
}
