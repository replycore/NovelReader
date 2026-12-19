import XCTest
@testable import NovelReader

/// 第三波 DOC（Word 97-2003）测试：按 [MS-CFB]/[MS-DOC]/[MS-OLEPS] 规格
/// 手工构造最小样本。关键偏移在注释中写推导，构造代码用字面偏移而非引用
/// 解析器内部常量，避免构造与解析同错互证。
///
/// 样本布局（扇区 512 字节，majorVersion=3）：
/// - WordDocument 流 4608 字节（≥4096 cutoff，走普通 FAT 链，9 个扇区）
/// - 1Table/0Table 流 38 字节、\005SummaryInformation 流 128 字节
///   （<4096，走 ministream 的 64 字节 mini 扇区链）
/// - 扇区分配：0=FAT，1=目录，2=MiniFAT，3=ministream，4...12=WordDocument
/// - ministream 内容：mini0=Table(38B)，mini1->mini2=Summary(128B)，共 192B
final class Wave3DOCTests: XCTestCase {

    // MARK: 字节工具

    private func le16(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]
    }
    private func le32(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF),
         UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]
    }
    private func put16(_ bytes: inout [UInt8], _ offset: Int, _ value: Int) {
        bytes.replaceSubrange(offset..<(offset + 2), with: le16(value))
    }
    private func put32(_ bytes: inout [UInt8], _ offset: Int, _ value: Int) {
        bytes.replaceSubrange(offset..<(offset + 4), with: le32(value))
    }
    private func utf16le(_ string: String) -> [UInt8] {
        Array(string.utf16).flatMap { le16(Int($0)) }
    }
    private func padded(_ bytes: [UInt8], to size: Int) -> [UInt8] {
        bytes + [UInt8](repeating: 0, count: max(0, size - bytes.count))
    }

    private func tempFile(_ name: String, _ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: 样本构造

    /// 正文两 piece：
    /// piece1 压缩（8-bit）：Chapter 1 + Hello “DOC”!（0x93/0x94 按
    ///   FcCompressed 表映射为 “ ”）、0x0B 软换行、0x07 单元格标记；
    /// piece2 未压缩 UTF-16LE：第二章 + 带域（0x13 指令 0x14 结果 0x15）。
    private var piece1: [UInt8] {
        Array("Chapter 1 Start\rHello ".utf8) + [0x93]
            + Array("DOC".utf8) + [0x94]
            + Array("!\u{0B}Next line\u{07}Cell\r".utf8)
    }
    private var piece2Text: String {
        "第二章 钟声\r远处\u{13} HYPERLINK \"https://example.com\" \u{14}有钟声。\u{15}\r"
    }

    private func makeWordDocument(encrypted: Bool, useOneTable: Bool,
                                  clxSize: Int) -> [UInt8] {
        // FIB 推导（[MS-DOC] 2.5.1）：FibBase 32B；csw@32=14 → FibRgW97
        // 28B；cslw@32+2+28=62，=22 → FibRgLw97 @64 共 88B，其中 ccpText
        // 是第 3 项 @64+12=76；cbRgFcLcb@64+88=152，=93 → FibRgFcLcb97
        // @154，fcClx/lcbClx 是第 33 对 @154+33*8=418/422；cswNew@154+93*8
        // =898。FIB 总长 900B，正文 piece 放在其后的 1024 / 2048 处。
        var stream = [UInt8](repeating: 0, count: 4608)
        put16(&stream, 0, 0xA5EC)   // wIdent
        put16(&stream, 2, 0x00C1)   // nFib（Word 97）
        // flags@10：bit8 fEncrypted、bit9 fWhichTblStm
        put16(&stream, 10, (encrypted ? 0x0100 : 0) | (useOneTable ? 0x0200 : 0))
        put16(&stream, 32, 14)      // csw
        put16(&stream, 62, 22)      // cslw
        put32(&stream, 76, piece1.count + Array(piece2Text.utf16).count) // ccpText
        put16(&stream, 152, 93)     // cbRgFcLcb
        put32(&stream, 418, 0)      // fcClx：Clx 在 Table 流偏移 0
        put32(&stream, 422, clxSize) // lcbClx
        put16(&stream, 898, 0)      // cswNew
        stream.replaceSubrange(1024..<(1024 + piece1.count), with: piece1)
        let piece2 = utf16le(piece2Text)
        stream.replaceSubrange(2048..<(2048 + piece2.count), with: piece2)
        return stream
    }

    private func makeTableStream() -> [UInt8] {
        // Clx = Prc(tag 01 + u16 长度 2 + 2B) + Pcdt(tag 02 + u32 长度 + PlcPcd)
        // PlcPcd = 3 个 CP(i32) + 2 个 Pcd(8B：flags u16 + fc u32 + prm u16)
        //        = 12+16 = 28B；Clx 总长 (1+2+2)+(1+4+28) = 38B。
        let cp1 = piece1.count
        let cp2 = cp1 + Array(piece2Text.utf16).count
        var clx: [UInt8] = [0x01] + le16(2) + [0, 0]
        clx += [0x02] + le32(28)
        clx += le32(0) + le32(cp1) + le32(cp2)              // aCP
        // Pcd1：压缩 piece，fc = bit30 | (真实偏移 1024 * 2)
        clx += le16(0) + le32(0x4000_0000 | (1024 * 2)) + le16(0)
        // Pcd2：未压缩 piece，fc = 真实偏移 2048
        clx += le16(0) + le32(2048) + le16(0)
        return clx
    }

    private func makeSummaryStream() -> [UInt8] {
        // [MS-OLEPS]：流头 28B + (FMTID 16B + offset u32) = 48B，属性集 @48。
        // 属性集：size u32 + count u32 + 3*(id u32 + offset u32) = 32B 头；
        // 值（type u16 + 填充 u16 + 数据，4B 对齐）：
        //   代码页 id1 @32：VT_I2(2) + 1200，共 8B
        //   标题   id2 @40：VT_LPWSTR(31) + 字符数 5（含 NUL）+ 10B + 填充 2B = 20B
        //   作者   id4 @60：同上 20B。属性集大小 32+8+20+20=80，流长 48+80=128。
        var stream = [UInt8](repeating: 0, count: 128)
        put16(&stream, 0, 0xFFFE)   // byteOrder
        put16(&stream, 2, 0)        // version
        put32(&stream, 24, 1)       // numPropertySets
        // FMTID_SummaryInformation {F29F85E0-4FF9-1068-AB91-08002B27B3D9}，
        // GUID 前三段小端写出。
        let fmtid: [UInt8] = [0xE0, 0x85, 0x9F, 0xF2, 0xF9, 0x4F, 0x68, 0x10,
                              0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9]
        stream.replaceSubrange(28..<44, with: fmtid)
        put32(&stream, 44, 48)      // 属性集偏移
        put32(&stream, 48, 80)      // 属性集 size
        put32(&stream, 52, 3)       // 属性个数
        put32(&stream, 56, 1); put32(&stream, 60, 32)  // id1 代码页 @集内32
        put32(&stream, 64, 2); put32(&stream, 68, 40)  // id2 标题 @集内40
        put32(&stream, 72, 4); put32(&stream, 76, 60)  // id4 作者 @集内60
        put16(&stream, 48 + 32, 2)        // VT_I2
        put16(&stream, 48 + 32 + 4, 1200) // 代码页 1200（UTF-16LE）
        put16(&stream, 48 + 40, 31)       // VT_LPWSTR
        put32(&stream, 48 + 40 + 4, 5)    // 字符数含结尾 NUL
        stream.replaceSubrange((48 + 48)..<(48 + 48 + 8), with: utf16le("雾桥夜话"))
        put16(&stream, 48 + 60, 31)
        put32(&stream, 48 + 60 + 4, 5)
        stream.replaceSubrange((48 + 68)..<(48 + 68 + 8), with: utf16le("测试作者"))
        return stream
    }

    /// 目录条目 128B（[MS-CFB] 2.6.1）：名称 UTF-16LE @0（64B 区）、
    /// nameLength u16 @64（含结尾 NUL 的字节数）、objectType u8 @66、
    /// left/right/child u32 @68/72/76（无 = 0xFFFFFFFF）、
    /// startingSector u32 @116、streamSize u64 @120。
    private func directoryEntry(name: String, type: UInt8,
                                startSector: Int, size: Int) -> [UInt8] {
        var entry = [UInt8](repeating: 0, count: 128)
        let nameBytes = utf16le(name)
        entry.replaceSubrange(0..<nameBytes.count, with: nameBytes)
        put16(&entry, 64, nameBytes.count + 2)
        entry[66] = type
        put32(&entry, 68, 0xFFFF_FFFF)
        put32(&entry, 72, 0xFFFF_FFFF)
        put32(&entry, 76, 0xFFFF_FFFF)
        put32(&entry, 116, startSector)
        put32(&entry, 120, size)
        put32(&entry, 124, 0)
        return entry
    }

    private func makeDOC(encrypted: Bool = false, useOneTable: Bool = true,
                         includeSummary: Bool = true) -> Data {
        let table = makeTableStream()
        let summary = makeSummaryStream()
        let wordDocument = makeWordDocument(
            encrypted: encrypted, useOneTable: useOneTable, clxSize: table.count)

        // ministream：mini0 = Table(38B 补到 64)，mini1+mini2 = Summary(128B)
        var miniStream = padded(table, to: 64)
        if includeSummary { miniStream += summary }

        // Header 512B（[MS-CFB] 2.2）：签名 @0、minor @24、major @26、
        // byteOrder @28、sectorShift @30、miniSectorShift @32、
        // numDirectorySectors @40（v3 为 0）、numFATSectors @44、
        // firstDirectorySector @48、transaction @52、miniCutoff @56、
        // firstMiniFATSector @60、numMiniFATSectors @64、
        // firstDIFATSector @68、numDIFATSectors @72、DIFAT[109] @76。
        var header = [UInt8](repeating: 0, count: 512)
        header.replaceSubrange(0..<8,
                               with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        put16(&header, 24, 0x003E)
        put16(&header, 26, 3)
        put16(&header, 28, 0xFFFE)
        put16(&header, 30, 9)       // 扇区 2^9 = 512
        put16(&header, 32, 6)       // mini 扇区 2^6 = 64
        put32(&header, 40, 0)
        put32(&header, 44, 1)       // 1 个 FAT 扇区
        put32(&header, 48, 1)       // 目录在扇区 1
        put32(&header, 52, 0)
        put32(&header, 56, 4096)    // mini stream cutoff
        put32(&header, 60, 2)       // MiniFAT 在扇区 2
        put32(&header, 64, 1)
        put32(&header, 68, 0xFFFF_FFFE) // 无 DIFAT 链（ENDOFCHAIN）
        put32(&header, 72, 0)
        for i in 0..<109 { put32(&header, 76 + i * 4, 0xFFFF_FFFF) } // FREESECT
        put32(&header, 76, 0)       // DIFAT[0]：FAT 在扇区 0

        // FAT 扇区：128 个 u32。0=FATSECT，1/2/3 链尾，4...11 串到下一扇区，
        // 12 链尾，其余 FREESECT。
        var fat = [UInt8](repeating: 0, count: 512)
        for i in 0..<128 { put32(&fat, i * 4, 0xFFFF_FFFF) }
        put32(&fat, 0, 0xFFFF_FFFD) // FATSECT
        put32(&fat, 1 * 4, 0xFFFF_FFFE)
        put32(&fat, 2 * 4, 0xFFFF_FFFE)
        put32(&fat, 3 * 4, 0xFFFF_FFFE)
        for sector in 4..<12 { put32(&fat, sector * 4, sector + 1) }
        put32(&fat, 12 * 4, 0xFFFF_FFFE)

        // 目录扇区：4 条目 * 128B = 512B。root 的链是 ministream（扇区 3，
        // 大小为 ministream 实际字节数）；小流起始扇区是 mini 扇区号。
        var directory: [UInt8] = []
        directory += directoryEntry(name: "Root Entry", type: 5,
                                    startSector: 3, size: miniStream.count)
        directory += directoryEntry(name: "WordDocument", type: 2,
                                    startSector: 4, size: wordDocument.count)
        directory += directoryEntry(name: useOneTable ? "1Table" : "0Table",
                                    type: 2, startSector: 0, size: table.count)
        if includeSummary {
            directory += directoryEntry(name: "\u{05}SummaryInformation",
                                        type: 2, startSector: 1, size: summary.count)
        } else {
            directory += [UInt8](repeating: 0, count: 128) // 空条目
        }

        // MiniFAT 扇区：mini0 链尾（Table）；mini1->mini2 链尾（Summary）。
        var miniFat = [UInt8](repeating: 0, count: 512)
        for i in 0..<128 { put32(&miniFat, i * 4, 0xFFFF_FFFF) }
        put32(&miniFat, 0, 0xFFFF_FFFE)
        if includeSummary {
            put32(&miniFat, 1 * 4, 2)
            put32(&miniFat, 2 * 4, 0xFFFF_FFFE)
        }

        // 扇区 n 在文件偏移 (n+1)*512：头 + 扇区0...3 + WordDocument 9 扇区。
        let file = header + fat + directory + miniFat
            + padded(miniStream, to: 512) + wordDocument
        return Data(file)
    }

    // MARK: 用例

    func testDOCParseCompressedAndUnicodePieces() throws {
        let book = try DOCParser.parse(url: try tempFile("a.doc", makeDOC()))
        XCTAssertEqual(book.title, "雾桥夜话")   // SummaryInformation id2
        XCTAssertEqual(book.author, "测试作者")   // SummaryInformation id4
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[0].title, "Chapter 1 Start")
        XCTAssertEqual(book.chapters[0].paragraphs,
                       ["Hello \u{201C}DOC\u{201D}!", "Next line", "Cell"])
        XCTAssertEqual(book.chapters[1].title, "第二章 钟声")
        // 域指令 HYPERLINK 被跳过，只保留域结果「有钟声。」
        XCTAssertEqual(book.chapters[1].paragraphs, ["远处有钟声。"])
    }

    func testDOCZeroTableAndFallbackTitle() throws {
        // fWhichTblStm=0 → 0Table；无摘要流 → 标题用文件名。
        let data = makeDOC(useOneTable: false, includeSummary: false)
        let book = try DOCParser.parse(url: try tempFile("雾桥.doc", data))
        XCTAssertEqual(book.title, "雾桥")
        XCTAssertEqual(book.author, "")
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters[1].paragraphs, ["远处有钟声。"])
    }

    func testDOCEncryptedThrows() throws {
        let url = try tempFile("locked.doc", makeDOC(encrypted: true))
        XCTAssertThrowsError(try DOCParser.parse(url: url)) { error in
            XCTAssertTrue((error as? ParseError)?.errorDescription?
                .contains("加密") == true, "\(error)")
        }
    }

    func testDOCBadSignatureCorrupt() throws {
        var data = makeDOC()
        data[0] = 0x00
        let url = try tempFile("bad.doc", data)
        XCTAssertThrowsError(try DOCParser.parse(url: url)) { error in
            guard let parseError = error as? ParseError,
                  case .corrupt(let detail) = parseError else {
                return XCTFail("应抛 corrupt，实为 \(error)")
            }
            XCTAssertTrue(detail.contains("签名"), detail)
        }
    }
}
