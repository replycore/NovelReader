import Compression
import XCTest
import ZIPFoundation
@testable import NovelReader

final class NovelReaderTests: XCTestCase {

    // MARK: TXT 分章

    func testTXTSplitChapters() {
        let text = """
        序章
        雾起青桥，夜色沉沉。
        第一章 桥洞里的灯
        灯还亮着。
        他推门进去。
        第二章 钟声
        远处有钟声。
        """
        let chapters = TXTParser.splitChapters(text)
        XCTAssertEqual(chapters.count, 3)
        XCTAssertEqual(chapters[0].title, "序章")
        XCTAssertEqual(chapters[1].title, "第一章 桥洞里的灯")
        XCTAssertEqual(chapters[1].paragraphs.count, 2)
        XCTAssertEqual(chapters[2].paragraphs, ["远处有钟声。"])
    }

    func testTXTNoChapterTitlesSingleChapter() {
        let chapters = TXTParser.splitChapters("第一段。\n第二段。")
        XCTAssertEqual(chapters.count, 1)
        XCTAssertEqual(chapters[0].paragraphs.count, 2)
    }

    func testTXTGBKDecode() {
        // "中文" 的 GBK 编码
        let data = Data([0xD6, 0xD0, 0xCE, 0xC4])
        XCTAssertEqual(TXTParser.decode(data), "中文")
    }

    // MARK: 过滤管线四种动作

    func testFilterDelete() {
        let rules = [FilterRule(keyword: "本章完", action: .delete)]
        let result = FilterPipeline.apply("灯还亮着，本章完。", rules: rules)
        XCTAssertEqual(result.text, "灯还亮着，。")
        XCTAssertEqual(result.hits.first?.count, 1)
    }

    func testFilterReplace() {
        let rules = [FilterRule(keyword: "淼", action: .replace, replacement: "水")]
        let result = FilterPipeline.apply("淼淼站在雾里。", rules: rules)
        XCTAssertEqual(result.text, "水水站在雾里。")
        XCTAssertEqual(result.hits.first?.count, 2)
    }

    func testFilterSkipSentence() {
        let rules = [FilterRule(keyword: "求推荐票", action: .skipSentence)]
        let result = FilterPipeline.apply("灯还亮着。求推荐票，谢谢大家。钟声响了。", rules: rules)
        XCTAssertEqual(result.text, "灯还亮着。钟声响了。")
        XCTAssertEqual(result.hits.first?.count, 1)
    }

    func testFilterPronounce() {
        let rules = [FilterRule(keyword: "行长", action: .pronounce, replacement: "航长")]
        let result = FilterPipeline.apply("行长来了。", rules: rules)
        XCTAssertEqual(result.text, "航长来了。")
    }

    func testFilterRegexAndDisabled() {
        let regexRule = FilterRule(keyword: "第\\d+页", action: .delete, isRegex: true)
        XCTAssertEqual(FilterPipeline.apply("见第12页说明。", rules: [regexRule]).text, "见说明。")
        var disabled = FilterRule(keyword: "本章完", action: .delete)
        disabled.enabled = false
        let result = FilterPipeline.apply("本章完。", rules: [disabled])
        XCTAssertEqual(result.text, "本章完。")
        XCTAssertTrue(result.hits.isEmpty)
    }

    func testFilterDefaultRulesOnPrototypeSentence() {
        let result = FilterPipeline.apply(
            "桥洞里的灯还亮着，本章完，求推荐票。淼淼站在雾里，听见远处有钟声。",
            rules: FilterRule.defaults)
        XCTAssertEqual(result.text, "水水站在雾里，听见远处有钟声。")
        XCTAssertEqual(result.hits.count, 3)
    }

    // MARK: SSML 生成

    func testSSMLPausesAndProsody() {
        var settings = TTSSettings()
        settings.prosody.enabled = false // 旧六档路径（D-45 自然听书关）
        settings.rate = 20
        settings.pitch = -10
        let ssml = SSMLBuilder.build(title: "第一章", paragraphs: ["灯还亮着，他说。"],
                                     settings: settings)
        XCTAssertTrue(ssml.contains("Comma-exact\" value=\"100ms\""))
        XCTAssertTrue(ssml.contains("Enumerationcomma-exact\" value=\"100ms\""))
        XCTAssertTrue(ssml.contains("Semicolon-exact\" value=\"150ms\""))
        // 句间取 sentence(250)/ellipsis(300) 较大值
        XCTAssertTrue(ssml.contains("Sentenceboundary-exact\" value=\"300ms\""))
        XCTAssertTrue(ssml.contains("<break time=\"400ms\"/>"))
        XCTAssertTrue(ssml.contains("rate=\"+20%\""))
        XCTAssertTrue(ssml.contains("pitch=\"-10%\""))
        XCTAssertTrue(ssml.contains("zh-CN-XiaoxiaoNeural"))
    }

    func testSSMLParagraphBreakAndEscaping() {
        var legacy = TTSSettings()
        legacy.prosody.enabled = false
        let ssml = SSMLBuilder.build(title: nil,
                                     paragraphs: ["A & B <测试>", "第二段 \"引号\""],
                                     settings: legacy)
        XCTAssertTrue(ssml.contains("A &amp; B &lt;测试&gt;"))
        XCTAssertTrue(ssml.contains("&quot;引号&quot;"))
        XCTAssertTrue(ssml.contains("<break time=\"500ms\"/>"))
        XCTAssertFalse(ssml.contains("<测试>"))
    }

    // MARK: 简繁

    func testSimplifiedToTraditional() {
        // 系统 CFStringTransform Hans-Hant 不转「里→裡」，用其确实转换的字验证
        XCTAssertEqual(ChineseConverter.toTraditional("汉字学习"), "漢字學習")
        XCTAssertEqual(ChineseConverter.toSimplified("橋洞裡的燈"), "桥洞里的灯")
        XCTAssertEqual(ChineseConverter.convert("汉字", traditional: false), "汉字")
    }

    // MARK: 句子切分

    func testSentenceSplitter() {
        let sentences = SentenceSplitter.split("灯还亮着。他说：“走吧！”雾散了……天亮了")
        XCTAssertEqual(sentences, ["灯还亮着。", "他说：“走吧！”", "雾散了……", "天亮了"])
    }

    // MARK: 格式分波

    func testFormatWaves() {
        XCTAssertTrue(BookFormat.wave1.contains("epub"))
        XCTAssertTrue(BookFormat.wave2.contains("azw3"))
        XCTAssertTrue(BookFormat.wave2.contains("docx"))
        XCTAssertTrue(BookFormat.partial.contains("chm"))
        XCTAssertTrue(BookFormat.wave3.contains("doc"))
        XCTAssertTrue(BookFormat.unsupported.isEmpty)
        XCTAssertTrue(BookFormat.wave1.isDisjoint(with: BookFormat.wave2))
        XCTAssertTrue(BookFormat.supported.isDisjoint(with: BookFormat.unsupported))
    }

    // MARK: 第二波工具

    private func tempFile(_ name: String, _ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// ZIPFoundation Archive(.create) 要求文件不存在，只给路径不建文件
    private func tempURLForCreate(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    private func be16(_ value: Int) -> [UInt8] {
        [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }
    private func be32(_ value: Int) -> [UInt8] {
        [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF),
         UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }
    private func le32(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF),
         UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]
    }

    // MARK: PalmDOC LZ77 向量

    func testPalmDocDecompress() {
        // 字面 abc + 回引用(距离3,长6) = abcabcabc
        XCTAssertEqual(MOBIParser.palmDocDecompress(
            [0x61, 0x62, 0x63, 0x80, 0x1B]),
            Array("abcabcabc".utf8))
        // 0x01-0x08 字面串
        XCTAssertEqual(MOBIParser.palmDocDecompress([0x03, 0x78, 0x79, 0x7A]),
                       Array("xyz".utf8))
        // 0xC0-0xFF 空格+字符；0x00 字面
        XCTAssertEqual(MOBIParser.palmDocDecompress([0xE1, 0x00, 0x62]),
                       [0x20, 0x61, 0x00, 0x62])
    }

    func testMOBIStripTrailingEntries() {
        // flags bit1 置位：末尾一条 trailing entry，变长整数 0x82 表示长度 2
        let record: [UInt8] = [0x61, 0x62, 0x63, 0xEE, 0x82]
        XCTAssertEqual(MOBIParser.stripTrailingEntries(record, flags: 0b10),
                       [0x61, 0x62, 0x63])
        // bit0：末字节低 2 位 +1 为重叠标记长度
        let record2: [UInt8] = [0x61, 0x62, 0x01]
        XCTAssertEqual(MOBIParser.stripTrailingEntries(record2, flags: 0b01),
                       [0x61])
    }

    // MARK: MOBI 最小 PDB 构造

    private func makeMOBI(compression: Int, encryption: Int = 0,
                          textRecords: [[UInt8]], textLength: Int) -> Data {
        // EXTH：100 作者 / 503 标题
        func exthRecord(_ type: Int, _ value: String) -> [UInt8] {
            let bytes = Array(value.utf8)
            return be32(type) + be32(bytes.count + 8) + bytes
        }
        let exthBody = exthRecord(100, "测试作者") + exthRecord(503, "雾桥夜话")
        let exth = Array("EXTH".utf8) + be32(exthBody.count + 12) + be32(2) + exthBody
        let fullName = Array("FullName".utf8)
        let headerLength = 232
        var record0: [UInt8] = []
        record0 += be16(compression) + be16(0) + be32(textLength)
        record0 += be16(textRecords.count) + be16(4096) + be16(encryption) + be16(0)
        var mobi = [UInt8](repeating: 0, count: headerLength)
        mobi.replaceSubrange(0..<4, with: Array("MOBI".utf8))
        mobi.replaceSubrange(4..<8, with: be32(headerLength))
        mobi.replaceSubrange(8..<12, with: be32(2))       // type
        mobi.replaceSubrange(12..<16, with: be32(65001))  // UTF-8
        let nameOffset = 16 + headerLength + exth.count
        mobi.replaceSubrange(68..<72, with: be32(nameOffset))
        mobi.replaceSubrange(72..<76, with: be32(fullName.count))
        mobi.replaceSubrange(112..<116, with: be32(0x40)) // EXTH flags
        record0 += mobi + exth + fullName

        let records = [record0] + textRecords
        var pdb = [UInt8](repeating: 0, count: 78)
        pdb.replaceSubrange(0..<4, with: Array("Test".utf8))
        pdb.replaceSubrange(60..<64, with: Array("BOOK".utf8))
        pdb.replaceSubrange(64..<68, with: Array("MOBI".utf8))
        pdb.replaceSubrange(76..<78, with: be16(records.count))
        var offset = 78 + records.count * 8
        var entries: [UInt8] = []
        for record in records {
            entries += be32(offset) + [0, 0, 0, 0]
            offset += record.count
        }
        return Data(pdb + entries + records.flatMap { $0 })
    }

    func testMOBIUncompressed() throws {
        let html = "<html><body><h1>第一章 雾起</h1><p>灯还亮着。</p>"
            + "<mbp:pagebreak/><h1>第二章 钟声</h1><p>远处有钟声。</p></body></html>"
        let bytes = Array(html.utf8)
        let data = makeMOBI(compression: 1, textRecords: [bytes], textLength: bytes.count)
        let book = try MOBIParser.parse(url: try tempFile("a.mobi", data))
        XCTAssertEqual(book.title, "雾桥夜话")
        XCTAssertEqual(book.author, "测试作者")
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[0].paragraphs, ["灯还亮着。"])
        XCTAssertEqual(book.chapters[1].title, "第二章 钟声")
    }

    func testMOBIPalmDocCompressed() throws {
        // 明文 "abcabcabc" 的 PalmDOC 编码
        let compressed: [UInt8] = [0x61, 0x62, 0x63, 0x80, 0x1B]
        let data = makeMOBI(compression: 2, textRecords: [compressed], textLength: 9)
        let book = try MOBIParser.parse(url: try tempFile("b.azw3", data))
        XCTAssertEqual(book.chapters.first?.paragraphs, ["abcabcabc"])
    }

    func testMOBIHuffAndDRMErrors() throws {
        let huff = makeMOBI(compression: 17480, textRecords: [[0x61]], textLength: 1)
        XCTAssertThrowsError(try MOBIParser.parse(url: try tempFile("c.mobi", huff))) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("HUFF/CDIC") == true)
        }
        let drm = makeMOBI(compression: 1, encryption: 2,
                           textRecords: [[0x61]], textLength: 1)
        XCTAssertThrowsError(try MOBIParser.parse(url: try tempFile("d.azw", drm))) {
            XCTAssertEqual($0 as? ParseError, .drmProtected)
        }
    }

    // MARK: RTF

    func testRTFChineseEscapesAndUnicode() {
        let rtf = "{\\rtf1\\ansi\\ansicpg936{\\fonttbl{\\f0 Arial;}}"
            + "\\'b5\\'da\\'d2\\'bb\\'d5\\'c2\\par \\'d6\\'d0\\'ce\\'c4\\par \\u20013\\'3f\\par \\{\\'c0\\'a8\\'ba\\'c5\\}}"
        let text = RTFParser.parseText(Array(rtf.utf8))
        XCTAssertTrue(text.contains("中文"), text)
        XCTAssertTrue(text.contains("中"), text) // \u20013，回退 \'3f 被跳过
        XCTAssertFalse(text.contains("?"), text)
        XCTAssertTrue(text.contains("{括号}"), text)
        XCTAssertFalse(text.contains("Arial"), text)
    }

    func testRTFParseChapters() throws {
        let rtf = "{\\rtf1\\ansi\\ansicpg936 "
            + "\\'b5\\'da\\'d2\\'bb\\'d5\\'c2\\'20\\'ce\\'ed\\'c6\\'f0\\par "
            + "\\'b5\\'c6\\'bb\\'b9\\'c1\\'c1\\'d7\\'c5\\'a1\\'a3\\par "
            + "\\'b5\\'da\\'b6\\'fe\\'d5\\'c2\\'20\\'d6\\'d3\\'c9\\'f9\\par "
            + "\\'d4\\'b6\\'b4\\'a6\\'d3\\'d0\\'d6\\'d3\\'c9\\'f9\\'a1\\'a3}"
        let book = try RTFParser.parse(url: try tempFile("a.rtf", Data(rtf.utf8)))
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[1].paragraphs, ["远处有钟声。"])
    }

    // MARK: DOCX（ZIPFoundation 构造）

    func testDOCXParse() throws {
        let url = try tempURLForCreate("a.docx")
        let archive = try Archive(url: url, accessMode: .create)
        let document = """
        <?xml version="1.0"?><w:document xmlns:w="urn:x"><w:body>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>第一章 雾起</w:t></w:r></w:p>
        <w:p><w:r><w:t>灯还</w:t></w:r><w:r><w:t>亮着。</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>第二章 钟声</w:t></w:r></w:p>
        <w:p><w:r><w:t>远处有钟声。</w:t></w:r></w:p>
        </w:body></w:document>
        """
        let core = """
        <?xml version="1.0"?><cp:coreProperties xmlns:dc="urn:y">
        <dc:title>雾桥夜话</dc:title><dc:creator>测试作者</dc:creator></cp:coreProperties>
        """
        for (path, text) in [("word/document.xml", document), ("docProps/core.xml", core)] {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file,
                                 uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<min(Int(position) + size, data.count))
            }
        }
        let book = try DOCXParser.parse(url: url)
        XCTAssertEqual(book.title, "雾桥夜话")
        XCTAssertEqual(book.author, "测试作者")
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[0].paragraphs, ["灯还亮着。"])
    }

    // MARK: tar / CBT

    private func makeTar(entries: [(String, Data)]) -> Data {
        var out = Data()
        for (name, data) in entries {
            var header = [UInt8](repeating: 0, count: 512)
            header.replaceSubrange(0..<name.utf8.count, with: Array(name.utf8))
            let sizeOctal = String(data.count, radix: 8)
            let sizeField = Array(sizeOctal.utf8)
            // 真 tar size 字段：ASCII '0' 左填充、八进制右对齐、NUL 结尾
            header.replaceSubrange(124..<135, with: [UInt8](repeating: 0x30, count: 11))
            header.replaceSubrange((124 + 11 - sizeField.count)..<135, with: sizeField)
            header[156] = 0x30
            header.replaceSubrange(257..<262, with: Array("ustar".utf8))
            out += Data(header)
            out += data
            let pad = (512 - data.count % 512) % 512
            out += Data(count: pad)
        }
        out += Data(count: 1024)
        return out
    }

    func testTarAndCBT() throws {
        let tar = makeTar(entries: [("002.jpg", Data([0xFF, 0xD8, 0x02])),
                                    ("001.jpg", Data([0xFF, 0xD8, 0x01])),
                                    ("readme.txt", Data("x".utf8))])
        let entries = try TarParser.entries([UInt8](tar))
        XCTAssertEqual(entries.count, 3)
        let url = try tempFile("a.cbt", tar)
        let workDir = url.deletingLastPathComponent()
        let book = try CBTParser.parse(url: url, workDir: workDir)
        XCTAssertEqual(book.chapters.first?.imageNames, ["0000.jpg", "0001.jpg"])
    }

    // MARK: ZIP 容器

    func testZIPContainerBooksAndComic() throws {
        let bookURL = try tempURLForCreate("books.zip")
        let archive = try Archive(url: bookURL, accessMode: .create)
        let txt = Data("第一章\n灯还亮着。".utf8)
        try archive.addEntry(with: "雾桥.txt", type: .file,
                             uncompressedSize: Int64(txt.count)) { position, size in
            txt.subdata(in: Int(position)..<min(Int(position) + size, txt.count))
        }
        let inner = try ZIPContainerParser.bookEntries(url: bookURL)
        XCTAssertEqual(inner?.count, 1)
        XCTAssertEqual(inner?.first?.name, "雾桥.txt")

        let comicURL = try tempURLForCreate("comic.zip")
        let comicArchive = try Archive(url: comicURL, accessMode: .create)
        let jpg = Data([0xFF, 0xD8, 0xFF])
        try comicArchive.addEntry(with: "001.jpg", type: .file,
                                  uncompressedSize: Int64(jpg.count)) { position, size in
            jpg.subdata(in: Int(position)..<min(Int(position) + size, jpg.count))
        }
        XCTAssertNil(try ZIPContainerParser.bookEntries(url: comicURL))
        let book = try ZIPContainerParser.parseComic(
            url: comicURL, workDir: comicURL.deletingLastPathComponent())
        XCTAssertEqual(book.chapters.first?.imageNames, ["0000.jpg"])
    }

    // MARK: RAR4 stored / 压缩报错

    private func makeRAR4(method: UInt8) -> Data {
        var bytes: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]
        // 主头 0x73
        bytes += [0, 0, 0x73, 0, 0, 13, 0] + [UInt8](repeating: 0, count: 6)
        // 文件头 0x74，头长 32+名字长
        let name = Array("001.jpg".utf8)
        let image: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0]
        bytes += [0, 0, 0x74, 0x00, 0x80] + [UInt8(36 + name.count), 0]
        bytes += le32(image.count) // ADD_SIZE
        bytes += le32(image.count) + le32(image.count) // pack/unp size
        bytes += [2] + le32(0) + le32(0)               // hostOS/crc/time
        bytes += [29, method]                          // unpVer/method
        bytes += [UInt8(name.count), 0] + le32(0)      // nameSize/attr
        bytes += name + image
        bytes += [0, 0, 0x7B, 0, 0, 7, 0]              // 结束块
        return Data(bytes)
    }

    func testRAR4StoredAndCompressed() throws {
        let url = try tempFile("a.cbr", makeRAR4(method: 0x30))
        let book = try RARParser.parse(url: url, workDir: url.deletingLastPathComponent())
        XCTAssertEqual(book.chapters.first?.imageNames, ["0000.jpg"])

        let compressedURL = try tempFile("b.cbr", makeRAR4(method: 0x33))
        XCTAssertThrowsError(try RARParser.parse(
            url: compressedURL, workDir: compressedURL.deletingLastPathComponent())) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("RAR 压缩暂不支持") == true)
        }
    }

    // MARK: UMD 最小样本构造

    private func zlibCompress(_ data: Data) -> Data {
        var destination = Data(count: data.count + 1024)
        let destinationCount = destination.count
        let written = destination.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return 0 }
                return compression_encode_buffer(dstBase, destinationCount,
                                                 srcBase, data.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        // zlib 头 + raw deflate + Adler32（解析端只剥尾 4 字节，此处填零）
        return Data([0x78, 0x9C]) + destination.prefix(written) + Data(count: 4)
    }

    private func makeUMD(bookType: UInt8 = 1) -> Data {
        func utf16(_ s: String) -> [UInt8] { Array(s.utf16).flatMap { le32(Int($0)).prefix(2) } }
        func attribute(_ type: UInt8, _ value: String) -> [UInt8] {
            let content = utf16(value)
            return [0x23, type, 0, 0, UInt8(content.count + 5)] + content
        }
        func bigBlock(_ type: UInt8, _ flag: UInt8, _ payload: [UInt8]) -> [UInt8] {
            [0x23, type, 0, flag, 0x09] + [1, 2, 3, 4] + [0x24] + [1, 2, 3, 4]
                + le32(payload.count + 9) + payload
        }
        let chapter1 = utf16("灯还亮着。\u{2029}他推门进去。")
        let chapter2 = utf16("远处有钟声。")
        let content = chapter1 + chapter2
        var bytes: [UInt8] = [0x89, 0x9B, 0x9A, 0xDE]
        bytes += [0x23, 0x01, 0, 0, 0x08, bookType, 0xAA, 0xBB]
        bytes += attribute(0x02, "雾桥夜话")
        bytes += attribute(0x03, "测试作者")
        bytes += [0x23, 0x0B, 0, 0, 0x09] + le32(content.count)
        bytes += bigBlock(0x83, 0, le32(0) + le32(chapter1.count))
        let titles = [utf16("第一章 雾起"), utf16("第二章 钟声")]
        bytes += bigBlock(0x84, 1, titles.flatMap { [UInt8($0.count)] + $0 })
        let compressed = zlibCompress(Data(content))
        bytes += [0x24, 5, 6, 7, 8] + le32(compressed.count + 9) + [UInt8](compressed)
        bytes += [0x23, 0xF1, 0, 0, 0x15] + [UInt8](repeating: 0, count: 16)
        bytes += bigBlock(0x81, 1, [5, 6, 7, 8])
        bytes += [0x23, 0x0C, 0, 1, 0x09] + le32(0)
        return Data(bytes)
    }

    func testUMDParse() throws {
        let book = try UMDParser.parse(url: try tempFile("a.umd", makeUMD()))
        XCTAssertEqual(book.title, "雾桥夜话")
        XCTAssertEqual(book.author, "测试作者")
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[0].title, "第一章 雾起")
        XCTAssertEqual(book.chapters[0].paragraphs, ["灯还亮着。", "他推门进去。"])
        XCTAssertEqual(book.chapters[1].paragraphs, ["远处有钟声。"])
    }

    func testUMDComicUnsupported() throws {
        XCTAssertThrowsError(try UMDParser.parse(
            url: try tempFile("b.umd", makeUMD(bookType: 2)))) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("漫画型 UMD") == true)
        }
    }

    // MARK: CHM 未压缩段 / LZX 报错

    private func encint(_ value: Int) -> [UInt8] {
        if value == 0 { return [0] }
        var groups: [UInt8] = []
        var v = value
        while v > 0 {
            groups.append(UInt8(v & 0x7F))
            v >>= 7
        }
        return groups.reversed().enumerated().map { index, byte in
            index == groups.count - 1 ? byte : byte | 0x80
        }
    }

    private func makeCHM(section: Int) -> Data {
        let html = Array("<html><head><title>第一章</title></head>"
            .appending("<body><p>灯还亮着。</p></body></html>").utf8)
        let name = Array("/a.htm".utf8)
        let entry = encint(name.count) + name + encint(section)
            + encint(0) + encint(html.count)
        let chunkSize = 4096
        var pmgl = [UInt8](repeating: 0, count: chunkSize)
        pmgl.replaceSubrange(0..<4, with: Array("PMGL".utf8))
        let freeSpace = chunkSize - 20 - entry.count
        pmgl.replaceSubrange(4..<8, with: le32(freeSpace))
        pmgl.replaceSubrange(12..<16, with: le32(0xFFFF_FFFF)) // prev = -1
        pmgl.replaceSubrange(16..<20, with: le32(0xFFFF_FFFF)) // next = -1
        pmgl.replaceSubrange(20..<(20 + entry.count), with: entry)

        var itsp = [UInt8](repeating: 0, count: 84)
        itsp.replaceSubrange(0..<4, with: Array("ITSP".utf8))
        itsp.replaceSubrange(4..<8, with: le32(1))
        itsp.replaceSubrange(8..<12, with: le32(84))
        itsp.replaceSubrange(16..<20, with: le32(chunkSize))
        itsp.replaceSubrange(44..<48, with: le32(1)) // chunk 数

        var itsf = [UInt8](repeating: 0, count: 96)
        itsf.replaceSubrange(0..<4, with: Array("ITSF".utf8))
        itsf.replaceSubrange(4..<8, with: le32(3))
        itsf.replaceSubrange(72..<76, with: le32(96))               // 目录偏移
        itsf.replaceSubrange(88..<92, with: le32(96 + 84 + chunkSize)) // 内容偏移
        return Data(itsf + itsp + pmgl + html)
    }

    func testCHMUncompressedAndLZXError() throws {
        let book = try CHMParser.parse(url: try tempFile("a.chm", makeCHM(section: 0)))
        XCTAssertEqual(book.chapters.first?.title, "第一章")
        XCTAssertEqual(book.chapters.first?.paragraphs, ["灯还亮着。"])

        XCTAssertThrowsError(try CHMParser.parse(
            url: try tempFile("b.chm", makeCHM(section: 1)))) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("LZX") == true)
        }
    }

    // MARK: DJVU TXTa / TXTz / 无文本层

    private func makeDJVU(chunks: [(String, [UInt8])]) -> Data {
        var body = Array("DJVU".utf8)
        for (id, data) in chunks {
            body += Array(id.utf8) + be32(data.count) + data
            if data.count % 2 == 1 { body.append(0) }
        }
        return Data(Array("AT&TFORM".utf8) + be32(body.count) + body)
    }

    func testDJVUTextLayerAndErrors() throws {
        let book = try DJVUParser.parse(url: try tempFile("a.djvu", makeDJVU(chunks: [
            ("TXTa", Array("灯还亮着。\n他推门进去。".utf8)),
        ])))
        XCTAssertEqual(book.chapters.first?.paragraphs, ["灯还亮着。", "他推门进去。"])

        // TXTz 已真解（D-24）；损坏 BZZ 流明确报错，不出乱码
        XCTAssertThrowsError(try DJVUParser.parse(url: try tempFile("b.djvu", makeDJVU(chunks: [
            ("TXTz", [1, 2, 3, 4]),
        ])))) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("BZZ") == true)
        }
        // 损坏 Sjbz 且无文本层：JB2 解码明确报错（第五波后不再是「无文本层」）
        XCTAssertThrowsError(try DJVUParser.parse(url: try tempFile("c.djvu", makeDJVU(chunks: [
            ("Sjbz", [1, 2, 3, 4]),
        ])))) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("JB2") == true)
        }
    }

    // MARK: DOC 明确不支持

    func testDOCBadSignatureCorrupt() throws {
        // 第三波 DOC 已真支持（D-20）；坏签名应抛 corrupt 而非暂不支持
        let url = try tempFile("a.doc", Data([0xD0, 0xCF, 0x11, 0xE0]))
        XCTAssertThrowsError(try BookParser.parse(
            url: url, workDir: url.deletingLastPathComponent())) {
            if case .corrupt = ($0 as? ParseError) ?? .emptyContent {} else {
                XCTFail("期望 corrupt，实际 \($0)")
            }
        }
    }
}
