import XCTest
@testable import NovelReader

/// 第三波 A：HUFF/CDIC 解码 + KF8 骨架/片段重组。
///
/// 向量推导原则：全部按公开规格（fileformats.org MOBI/AZW3 页）手算，
/// 不用解码器反推。HUFF/CDIC 核心公式：
/// - dict1 项 u32：bits0-4 码长、bit7 终止位、bits8-31 为 maxcode 存储值，
///   展开 maxcode = ((存储值+1) << (32−码长)) − 1。
/// - 短语号 r = (展开maxcode − code) >> (32−码长)，code 为码流接下来 32 位。
///   等价地在码长位空间内 r = maxcode存储值 − 码值，即码值从 maxcode 往下数。
/// - 剩余位数 < 下一码长时停，尾部填充位不解。
final class Wave3MOBITests: XCTestCase {

    // MARK: 构造工具（按规格写字节，与解码器无共享逻辑）

    private func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private func be32(_ v: Int) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    /// HUFF 记录：头 24 字节（'HUFF'、24、表1偏移=24、表2偏移=24+1024、8 字节未用），
    /// 表1 256 项由 dict1Entry 按首字节给出，表2 32 对 (min,max) 默认 (0,0)。
    private func makeHUFF(dict1Entry: (Int) -> Int,
                          dict2: [Int: (min: Int, max: Int)] = [:]) -> [UInt8] {
        var record = Array("HUFF".utf8) + be32(24) + be32(24) + be32(24 + 256 * 4)
        record += [UInt8](repeating: 0, count: 8)
        for i in 0..<256 { record += be32(dict1Entry(i)) }
        for length in 1...32 {
            let pair = dict2[length] ?? (min: 0, max: 0)
            record += be32(pair.min) + be32(pair.max)
        }
        return record
    }

    /// CDIC 记录：头 16 字节（'CDIC'、16、短语总数、bits），随后 u16 偏移表
    /// （偏移相对记录偏移 16），再逐短语：u16 头（bit15 字面、bits0-14 长度）+ 字节。
    private func makeCDIC(phraseCount: Int, bits: Int,
                          phrases: [(bytes: [UInt8], literal: Bool)]) -> [UInt8] {
        var offsets: [UInt8] = []
        var body: [UInt8] = []
        var cursor = phrases.count * 2 // 偏移表占的字节数，首短语紧跟其后
        for phrase in phrases {
            offsets += be16(cursor)
            let header = (phrase.literal ? 0x8000 : 0) | phrase.bytes.count
            body += be16(header) + phrase.bytes
            cursor += 2 + phrase.bytes.count
        }
        return Array("CDIC".utf8) + be32(16) + be32(phraseCount) + be32(bits)
            + offsets + body
    }

    private func makePDB(records: [[UInt8]]) -> Data {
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

    /// 记录 0：PalmDOC 头 16 + MOBI 头 264（KF8 标准长）+ fullName。
    /// 字段偏移（记录 0 相对）：compression 0、textLength 4、textRecordCount 8、
    /// encoding 28、fileVersion 36、fullNameOffset 84、fullNameLength 88、
    /// huffmanRecordOffset 112、huffmanRecordCount 116、fdstRecord 192、
    /// extraDataFlags 240、fragmentIndex 248、skeletonIndex 252。
    private func makeRecord0(compression: Int, textLength: Int, textRecordCount: Int,
                             version: Int = 6, extraDataFlags: Int = 0,
                             huffmanOffset: Int = 0, huffmanCount: Int = 0,
                             fdstRecord: Int = 0xFFFF_FFFF,
                             fragmentIndex: Int = 0xFFFF_FFFF,
                             skeletonIndex: Int = 0xFFFF_FFFF,
                             fullName: String = "雾桥夜话") -> [UInt8] {
        let headerLength = 264
        var record0 = be16(compression) + be16(0) + be32(textLength)
            + be16(textRecordCount) + be16(4096) + be16(0) + be16(0)
        var mobi = [UInt8](repeating: 0xFF, count: headerLength)
        // 先全填 0xFF（未设字段的惯例值），再逐项写需要的字段
        func set(_ relOffset: Int, _ value: Int) {
            mobi.replaceSubrange(relOffset..<(relOffset + 4), with: be32(value))
        }
        mobi.replaceSubrange(0..<4, with: Array("MOBI".utf8))
        set(4, headerLength)
        set(8, 2)              // type: book
        set(12, 65001)         // encoding UTF-8（记录 0 偏移 28）
        set(20, version)       // fileVersion（记录 0 偏移 36）
        let nameBytes = Array(fullName.utf8)
        set(68, 16 + headerLength) // fullNameOffset（记录 0 偏移 84）
        set(72, nameBytes.count)   // fullNameLength（记录 0 偏移 88）
        set(96, huffmanOffset)     // 记录 0 偏移 112
        set(100, huffmanCount)     // 记录 0 偏移 116
        set(112, 0)                // exthFlags：无 EXTH（记录 0 偏移 128）
        set(176, fdstRecord)       // 记录 0 偏移 192
        set(224, extraDataFlags)   // 记录 0 偏移 240
        set(232, fragmentIndex)    // 记录 0 偏移 248
        set(236, skeletonIndex)    // 记录 0 偏移 252
        record0 += mobi + nameBytes
        return record0
    }

    private func tempFile(_ name: String, _ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wave3-\(name)")
        try data.write(to: url)
        return url
    }

    // MARK: HUFF/CDIC 向量 1：字面短语（CDIC 全手写字节）

    func testHuffLiteralPhrasesHandWritten() throws {
        // 字典 4 短语，全部码长 2、maxcode 存储值 3：
        // dict1 项 = (3<<8) | 终止位0x80 | 码长2 = 0x00000382（每首字节相同，
        // 因 2 位码的首字节高 2 位即全部码位）。
        // 码值 = 3 − 短语号：短语0=11、1=10、2=01、3=00。
        let huff = makeHUFF(dict1Entry: { _ in 0x0000_0382 }, dict2: [2: (min: 0, max: 3)])
        // CDIC 手写（逐字节）：
        //   43 44 49 43  'CDIC'
        //   00 00 00 10  headerLength=16
        //   00 00 00 04  phraseCount=4（全部 CDIC 合计）
        //   00 00 00 02  bits=2（本条至多 2^2=4 个短语）
        //   00 08        短语0 偏移 8（相对偏移16；偏移表 4×2=8 字节，首短语紧跟）
        //   00 0C        短语1 偏移 12
        //   00 10        短语2 偏移 16
        //   00 14        短语3 偏移 20
        //   80 02 41 42  短语0：头 0x8002=字面+长2，字节 'A''B'
        //   80 02 43 44  短语1 'CD'
        //   80 02 45 46  短语2 'EF'
        //   80 02 47 48  短语3 'GH'
        let cdic: [UInt8] = [
            0x43, 0x44, 0x49, 0x43, 0x00, 0x00, 0x00, 0x10,
            0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x02,
            0x00, 0x08, 0x00, 0x0C, 0x00, 0x10, 0x00, 0x14,
            0x80, 0x02, 0x41, 0x42, 0x80, 0x02, 0x43, 0x44,
            0x80, 0x02, 0x45, 0x46, 0x80, 0x02, 0x47, 0x48,
        ]
        let decoder = try HuffCdicDecoder(huff: huff, cdics: [cdic])
        // 码流短语序 0,1,2,3 → 位 11 10 01 00 = 0xE4，恰好 8 位无填充
        XCTAssertEqual(try decoder.decode([0xE4]), Array("ABCDEFGH".utf8))
        // 码流 3,3,3,3 → 位 00 00 00 00 = 0x00
        XCTAssertEqual(try decoder.decode([0x00]), Array("GHGHGHGH".utf8))
        // 填充位不解：0xC0 = 11 00 00 00 是 4 个完整码（0,3,3,3）；
        // 两字节 0xE4 0x80 前 4 码同上，后 8 位 10 00 00 00 = 短语1,3,3,3
        XCTAssertEqual(try decoder.decode([0xC0]), Array("ABGHGHGH".utf8))
        XCTAssertEqual(try decoder.decode([0xE4, 0x80]),
                       Array("ABCDEFGHCDGHGHGH".utf8))
    }

    // MARK: 向量 2：嵌套引用短语（非字面短语递归解码）

    func testHuffNestedPhrase() throws {
        // 字典 2 短语，码长 1、maxcode 存储值 1：
        // dict1 项 = (1<<8)|0x80|1 = 0x00000181；码值 = 1−短语号：
        // 短语0 码 '1'，短语1 码 '0'。
        let huff = makeHUFF(dict1Entry: { _ in 0x0000_0181 }, dict2: [1: (min: 0, max: 1)])
        // 短语0 字面 "XY"；短语1 非字面，字节 0xFF = 八个 '1' 码 = 短语0×8
        // （嵌套码流必须恰好填满字节，否则填充位会解出多余短语——真实编码器同理）。
        let cdic = makeCDIC(phraseCount: 2, bits: 1, phrases: [
            (bytes: Array("XY".utf8), literal: true),
            (bytes: [0xFF], literal: false),
        ])
        let decoder = try HuffCdicDecoder(huff: huff, cdics: [cdic])
        // 码流 0x7F = 位 0 1111111：短语1（展开 XY×8）+ 短语0×7 = XY×15
        let expected = Array(String(repeating: "XY", count: 15).utf8)
        XCTAssertEqual(try decoder.decode([0x7F]), expected)
        // 二次使用走缓存，结果一致
        XCTAssertEqual(try decoder.decode([0x7F]), expected)
    }

    func testHuffSelfReferencingPhraseThrows() throws {
        // 同向量 2，但短语1 的码流 0x00 = 八个 '0' 码 = 引用自身 → 必须抛错不死循环
        let huff = makeHUFF(dict1Entry: { _ in 0x0000_0181 }, dict2: [1: (min: 0, max: 1)])
        let cdic = makeCDIC(phraseCount: 2, bits: 1, phrases: [
            (bytes: Array("XY".utf8), literal: true),
            (bytes: [0x00], literal: false),
        ])
        let decoder = try HuffCdicDecoder(huff: huff, cdics: [cdic])
        XCTAssertThrowsError(try decoder.decode([0x00])) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("HUFF/CDIC") == true)
        }
    }

    // MARK: 向量 3：非终止 dict1 + dict2 mincode 递增码长

    func testHuffNonTerminalDict2() throws {
        // 短语0 码长1 码值1；短语1、2 码长10 码值 0x1FF、0x1FE
        // （10 位空间 maxcode 存储值 0x200：r = 0x200−码值 → 1、2；
        //  mincode 存储值 = 最小 10 位码 0x1FE）。
        // dict1：首字节 ≥0x80（码以 1 开头）→ 码长1 终止 max=1 → 0x181；
        //        首字节 <0x80 → 码长9 非终止（规格：非终止项码长必 ≥9；
        //        max 字段不用填 0）→ 0x009。解码时 code（短语1 为
        //        0x1FF<<22=0x7FC00000）< mincode[9] 展开值
        //        （存储值取 9 位最大值 0x1FF，展开 0x1FF<<23=0xFF800000，
        //        表示 9 位无码），码长递增到 10 后 code ≥ mincode[10]
        //        展开值（0x1FE<<22=0x7F800000）停下，取 maxcode[10]。
        let huff = makeHUFF(
            dict1Entry: { $0 >= 0x80 ? 0x0000_0181 : 0x0000_0009 },
            dict2: [1: (min: 0, max: 1), 9: (min: 0x1FF, max: 0x1FF),
                    10: (min: 0x1FE, max: 0x200)])
        let cdic = makeCDIC(phraseCount: 3, bits: 2, phrases: [
            (bytes: Array("A".utf8), literal: true),
            (bytes: Array("BC".utf8), literal: true),
            (bytes: Array("DE".utf8), literal: true),
        ])
        let decoder = try HuffCdicDecoder(huff: huff, cdics: [cdic])
        // 码流：短语1(10位 0111111111) 短语0(1) 短语2(10位 0111111110) 短语0×3(111)
        // = 24 位 01111111 11101111 11110111 = 7F EF F7
        XCTAssertEqual(try decoder.decode([0x7F, 0xEF, 0xF7]),
                       Array("BCADEAAA".utf8))
    }

    // MARK: 向量 4：跨 CDIC 记录（短语编号跨条连续）

    func testHuffAcrossCDICRecords() throws {
        // 6 短语码长3、maxcode 存储值 7：dict1 项 = (7<<8)|0x80|3 = 0x783，
        // 码值 = 7−短语号。bits=2 每条至多 4 个：CDIC1 载短语0-3，
        // CDIC2 载短语4-5（n=min(4, 6−4)=2）。
        let huff = makeHUFF(dict1Entry: { _ in 0x0000_0783 }, dict2: [3: (min: 0, max: 7)])
        let cdic1 = makeCDIC(phraseCount: 6, bits: 2, phrases: (0...3).map {
            (bytes: Array("P\($0)".utf8), literal: true)
        })
        let cdic2 = makeCDIC(phraseCount: 6, bits: 2, phrases: (4...5).map {
            (bytes: Array("P\($0)".utf8), literal: true)
        })
        let decoder = try HuffCdicDecoder(huff: huff, cdics: [cdic1, cdic2])
        // 码流短语序 5,4,0,1,2,3,5,4 → 码值 010 011 111 110 101 100 010 011
        // = 24 位 01001111 11101011 00010011 = 4F EB 13
        XCTAssertEqual(try decoder.decode([0x4F, 0xEB, 0x13]),
                       Array("P5P4P0P1P2P3P5P4".utf8))
        // 码值 000 → 短语号 7，超出字典 6 个 → 抛错
        XCTAssertThrowsError(try decoder.decode([0x00])) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("HUFF/CDIC") == true)
        }
    }

    func testHuffBadSignatureThrows() {
        let huff = makeHUFF(dict1Entry: { _ in 0x0000_0382 })
        var badCDIC = makeCDIC(phraseCount: 1, bits: 0,
                               phrases: [(bytes: Array("A".utf8), literal: true)])
        badCDIC[0] = 0x58 // 'XDIC'
        XCTAssertThrowsError(try HuffCdicDecoder(huff: huff, cdics: [badCDIC]))
        var badHUFF = huff
        badHUFF[0] = 0x58
        XCTAssertThrowsError(try HuffCdicDecoder(huff: badHUFF, cdics: [badCDIC]))
    }

    // MARK: 全链：PDB + MOBI 头 compression 17480（含 trailing entries 剥离）

    func testMOBIHuffFullChain() throws {
        // 同向量 1 的码表（4 短语码长2，码值=3−短语号），短语为 HTML 片段：
        // 0:"<h1>第一章 雾起</h1>"(25B) 1:"<p>灯还亮着。</p>"(22B)
        // 2:"<mbp:pagebreak/>"(16B)   3:"<h1>第二章 钟声</h1><p>远处有钟声。</p>"(50B)
        // 全文 113 字节。文本记录码流序 0,1,2,3 = 位 11 10 01 00 = 0xE4；
        // extraDataFlags bit1 置位，记录尾附 trailing entry [0xEE, 0x82]
        // （变长整数 0x82 表示该条长 2），剥离后只剩 0xE4 再解码。
        let huff = makeHUFF(dict1Entry: { _ in 0x0000_0382 }, dict2: [2: (min: 0, max: 3)])
        let cdic = makeCDIC(phraseCount: 4, bits: 2, phrases: [
            (bytes: Array("<h1>第一章 雾起</h1>".utf8), literal: true),
            (bytes: Array("<p>灯还亮着。</p>".utf8), literal: true),
            (bytes: Array("<mbp:pagebreak/>".utf8), literal: true),
            (bytes: Array("<h1>第二章 钟声</h1><p>远处有钟声。</p>".utf8), literal: true),
        ])
        let record0 = makeRecord0(compression: 17480, textLength: 113, textRecordCount: 1,
                                  extraDataFlags: 0b10, huffmanOffset: 2, huffmanCount: 2)
        let data = makePDB(records: [record0, [0xE4, 0xEE, 0x82], huff, cdic])
        let book = try MOBIParser.parse(url: try tempFile("huff.mobi", data))
        XCTAssertEqual(book.title, "雾桥夜话")
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[0].title, "第一章 雾起")
        XCTAssertEqual(book.chapters[0].paragraphs, ["灯还亮着。"])
        XCTAssertEqual(book.chapters[1].title, "第二章 钟声")
        XCTAssertEqual(book.chapters[1].paragraphs, ["远处有钟声。"])
    }

    func testMOBIHuffMissingRecordsThrows() throws {
        // compression 17480 但 MOBI 头 huffman 偏移/计数为 0 → corrupt 带 HUFF/CDIC 字样
        let record0 = makeRecord0(compression: 17480, textLength: 1, textRecordCount: 1)
        let data = makePDB(records: [record0, [0x61]])
        XCTAssertThrowsError(try MOBIParser.parse(url: try tempFile("nohuff.mobi", data))) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("HUFF/CDIC") == true)
        }
    }

    // MARK: KF8 骨架/片段重组
    //
    // 样本按规格手算：骨架 "<html><body></body></html>" 26 字节，
    // 片段插入点在 "<body>" 后 = 骨架内偏移 12。
    // flow0 = 骨架0(0..26) 片段0(26..66, 40B) 骨架1(66..92) 片段1(92..135, 43B)，
    // flow1 = CSS "body{margin:0}"(14B)，全文 149 字节。
    // insertPosition（key）= 骨架起点 + 12：文件0 为 "12"，文件1 为 "78"。

    /// INDX meta 记录：192 字节头 + TAGX + 一条汇总条目 + IDXT。
    /// 头字段：headerLength@4、idxtStart@20、count(条目记录数)@24、
    /// encoding@28、totalEntries@36、cncxCount@52。
    /// TAGX：'TAGX' + 总长 + controlByteCount + 每标签 4 字节(tag,valuesPerEntry,mask,endFlag)。
    private func makeINDXMeta(tagSpecs: [[UInt8]], totalEntries: Int,
                              lastKey: String) -> [UInt8] {
        let headerLength = 192
        let tagx = Array("TAGX".utf8) + be32(12 + tagSpecs.count * 4) + be32(1)
            + tagSpecs.flatMap { $0 }
        let summary = [UInt8(lastKey.utf8.count)] + Array(lastKey.utf8) + [0]
        let idxtStart = headerLength + tagx.count + summary.count
        var header = [UInt8](repeating: 0, count: headerLength)
        header.replaceSubrange(0..<4, with: Array("INDX".utf8))
        header.replaceSubrange(4..<8, with: be32(headerLength))
        header.replaceSubrange(20..<24, with: be32(idxtStart))
        header.replaceSubrange(24..<28, with: be32(1)) // 1 条条目记录
        header.replaceSubrange(28..<32, with: be32(65001))
        header.replaceSubrange(36..<40, with: be32(totalEntries))
        // cncxCount@52 = 0（重组不用 CNCX）
        return header + tagx + summary
            + Array("IDXT".utf8) + be16(headerLength + tagx.count)
    }

    /// INDX 条目记录：192 字节头 + 条目 + 'IDXT' + u16 条目偏移表。
    private func makeINDXEntries(entries: [[UInt8]]) -> [UInt8] {
        let headerLength = 192
        let idxtStart = headerLength + entries.reduce(0) { $0 + $1.count }
        var header = [UInt8](repeating: 0, count: headerLength)
        header.replaceSubrange(0..<4, with: Array("INDX".utf8))
        header.replaceSubrange(4..<8, with: be32(headerLength))
        header.replaceSubrange(20..<24, with: be32(idxtStart))
        header.replaceSubrange(24..<28, with: be32(entries.count))
        header.replaceSubrange(28..<32, with: be32(65001))
        var offsets: [UInt8] = []
        var cursor = headerLength
        for entry in entries {
            offsets += be16(cursor)
            cursor += entry.count
        }
        return header + entries.flatMap { $0 } + Array("IDXT".utf8) + offsets
    }

    private func makeKF8(fragmentKey0: String) -> Data {
        let skeleton = Array("<html><body></body></html>".utf8)      // 26B
        let fragment0 = Array("<h1>第一章</h1><p>灯还亮着。</p>".utf8) // 40B
        let fragment1 = Array("<h1>第二章</h1><p>远处有钟声。</p>".utf8) // 43B
        let css = Array("body{margin:0}".utf8)                        // 14B
        let rawText = skeleton + fragment0 + skeleton + fragment1 + css // 149B

        // FDST：'FDST' + tableOffset=12 + flowCount=2 + (0,135) + (135,149)
        let fdst = Array("FDST".utf8) + be32(12) + be32(2)
            + be32(0) + be32(135) + be32(135) + be32(149)

        // 骨架索引 TAGX：tag1(1值,mask01) 片段数；tag6(2值,mask02) 起点/长度；结束标记
        let skeletonMeta = makeINDXMeta(
            tagSpecs: [[1, 1, 0x01, 0], [6, 2, 0x02, 0], [0, 0, 0, 1]],
            totalEntries: 2, lastKey: "SKEL0000000001")
        // 条目 = key长 + key + 控制字节 + 前向变长整数值（<128 时一字节 = 值|0x80）
        // 骨架0：控制 0x03（tag1、tag6 均有），值：片段数1=0x81，起点0=0x80，长度26=0x9A
        // 骨架1：值：1=0x81，起点66=0xC2，长度26=0x9A
        let skeletonEntries = makeINDXEntries(entries: [
            [14] + Array("SKEL0000000000".utf8) + [0x03, 0x81, 0x80, 0x9A],
            [14] + Array("SKEL0000000001".utf8) + [0x03, 0x81, 0xC2, 0x9A],
        ])

        // 片段索引 TAGX：tag2(1,mask01) CNCX引用；tag3(1,mask02) 文件号；
        // tag4(1,mask04) 序号；tag6(2,mask08) 起点/长度；结束标记
        let fragmentMeta = makeINDXMeta(
            tagSpecs: [[2, 1, 0x01, 0], [3, 1, 0x02, 0], [4, 1, 0x04, 0],
                       [6, 2, 0x08, 0], [0, 0, 0, 1]],
            totalEntries: 2, lastKey: "78")
        // 片段0：key=insertPosition，控制 0x0F，值：cncx0=0x80，文件0=0x80，
        //        序号0=0x80，起点26=0x9A，长度40=0xA8
        // 片段1：key "78"，值：0x80，文件1=0x81，序号1=0x81，起点92=0xDC，长度43=0xAB
        let fragmentEntries = makeINDXEntries(entries: [
            [UInt8(fragmentKey0.utf8.count)] + Array(fragmentKey0.utf8)
                + [0x0F, 0x80, 0x80, 0x80, 0x9A, 0xA8],
            [2] + Array("78".utf8) + [0x0F, 0x80, 0x81, 0x81, 0xDC, 0xAB],
        ])

        // 记录序：0 头、1 文本、2 FDST、3 片段meta、4 片段条目、5 骨架meta、6 骨架条目
        let record0 = makeRecord0(compression: 1, textLength: rawText.count,
                                  textRecordCount: 1, version: 8,
                                  fdstRecord: 2, fragmentIndex: 3, skeletonIndex: 5)
        return makePDB(records: [record0, rawText, fdst,
                                 fragmentMeta, fragmentEntries,
                                 skeletonMeta, skeletonEntries])
    }

    func testKF8SkeletonFragmentReassembly() throws {
        let book = try MOBIParser.parse(url: try tempFile("kf8.azw3", makeKF8(fragmentKey0: "12")))
        // 重组后每文件一章；CSS flow 不进正文（直抽则会混入且顺序错）
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[0].title, "第一章")
        XCTAssertEqual(book.chapters[0].paragraphs, ["灯还亮着。"])
        XCTAssertEqual(book.chapters[1].title, "第二章")
        XCTAssertEqual(book.chapters[1].paragraphs, ["远处有钟声。"])
        let allText = book.chapters.flatMap { $0.paragraphs }.joined()
        XCTAssertFalse(allText.contains("margin"))
    }

    func testKF8BadInsertPositionFallsBackToDirectExtraction() throws {
        // insertPosition 9999 超出骨架 → 重组放弃，退回直抽，不整本失败
        let book = try MOBIParser.parse(
            url: try tempFile("kf8bad.azw3", makeKF8(fragmentKey0: "9999")))
        XCTAssertFalse(book.chapters.isEmpty)
        let allText = book.chapters.flatMap { $0.paragraphs }.joined()
        XCTAssertTrue(allText.contains("灯还亮着"), allText)
    }
}
