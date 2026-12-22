import Foundation

// MARK: - DOC（Word 97-2003 旧二进制，第三波）
//
// 按公开规格实现，不做启发式抽文本：
// - 容器：[MS-CFB] Compound File Binary（OLE 复合文档）
// - 正文：[MS-DOC] FIB →（fcClx/lcbClx）→ Table 流 Clx → Pcdt/PlcPcd piece table
// - 标题/作者：[MS-OLEPS] \005SummaryInformation 属性集（抽不到用文件名）
//
// 支持分级（整合者据此改格式分级与文案）：
// - 真支持：Word 97-2003（wIdent 0xA5EC）未加密文档的正文（主文档 story），
//   压缩（8-bit）与未压缩（UTF-16LE）piece 混合、fast-saved 多 piece 均可。
// - 明确不支持并抛带原因的错：加密/混淆文档（FibBase.fEncrypted）、
//   Word 95 及更早（wIdent 0xA5DC 等，FIB 结构不同）、加密 OOXML 套 CFB
//   （EncryptionInfo 流）。
// - 不抽取：页眉页脚/脚注/尾注/批注/文本框等子 story（按 ccpText 截断，
//   避免混入正文）、图片（Data 流）、域指令（只保留域结果）、格式/样式切章
//   （切章走 TXT 章节正则，与 RTF 同路）。

enum DOCParser {
    static func parse(url: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let data = try Data(contentsOf: url)
        return try parse(data: data,
                         fallbackTitle: fallbackTitle ?? BookParser.fallbackTitle(url))
    }

    static func parse(data: Data, fallbackTitle: String) throws -> ParsedBook {
        let cfb = try CompoundFile(bytes: [UInt8](data))

        guard let wordDocument = try cfb.stream(named: "WordDocument") else {
            // 加密的 DOCX 等 OOXML 会被套进 CFB，内含 EncryptionInfo 流而无
            // WordDocument（[MS-OFFCRYPTO]）；与「不是 Word 文档」区分报错。
            if try cfb.stream(named: "EncryptionInfo") != nil {
                throw ParseError.unsupportedFeature(
                    "该文件是加密的 Office 文档（CFB 内含 EncryptionInfo 流），暂不支持解密")
            }
            throw ParseError.corrupt("CFB 容器内缺少 WordDocument 流，不是 Word 97-2003 文档")
        }

        let fib = try FIB(wordDocument: wordDocument)
        if fib.isEncrypted {
            throw ParseError.unsupportedFeature(
                "该 DOC 已加密（FibBase.fEncrypted 置位），暂不支持解密；请先在 Word 中取消打开密码后另存")
        }

        let tableName = fib.usesOneTable ? "1Table" : "0Table"
        guard let table = try cfb.stream(named: tableName) else {
            throw ParseError.corrupt(
                "CFB 容器内缺少 \(tableName) 流（由 FibBase.fWhichTblStm 指定）")
        }

        let text = try extractMainText(wordDocument: wordDocument, table: table, fib: fib)
        let chapters = TXTParser.splitChapters(text)
        guard !chapters.isEmpty else { throw ParseError.emptyContent }

        // 摘要流损坏不影响正文：读失败按无摘要处理，用文件名兜底。
        var summary: (title: String?, author: String)?
        do {
            if let summaryBytes = try cfb.stream(named: "\u{05}SummaryInformation") {
                summary = SummaryInformation.parse(summaryBytes)
            }
        } catch {
            summary = nil
        }
        let title = summary?.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        return ParsedBook(title: title, author: summary?.author ?? "", chapters: chapters)
    }

    // MARK: Clx / PlcPcd（[MS-DOC] 2.8.35 Clx、2.8.36 Pcdt、2.8.37 PlcPcd）

    private static func extractMainText(wordDocument: [UInt8], table: [UInt8],
                                        fib: FIB) throws -> String {
        guard fib.lcbClx > 0 else {
            throw ParseError.corrupt("FIB 的 lcbClx 为 0，缺少 CLX piece table")
        }
        guard fib.fcClx >= 0, fib.fcClx <= table.count,
              fib.lcbClx <= table.count - fib.fcClx else {
            throw ParseError.corrupt("FIB 的 fcClx/lcbClx 超出 Table 流范围")
        }
        let clx = Array(table[fib.fcClx..<(fib.fcClx + fib.lcbClx)])

        // Clx = 零个或多个 Prc（tag 0x01 + u16 长度 + grpprl）+ 一个 Pcdt
        // （tag 0x02 + u32 长度 + PlcPcd）。
        var pos = 0
        var plcPcd: [UInt8]?
        while pos < clx.count {
            switch clx[pos] {
            case 0x01: // Prc：跳过，piece 的 prm 指向它只影响格式不影响文本
                guard pos + 3 <= clx.count else {
                    throw ParseError.corrupt("CLX 中 Prc 头截断")
                }
                let size = ByteReader.u16le(clx, pos + 1)
                guard size <= clx.count - (pos + 3) else {
                    throw ParseError.corrupt("CLX 中 Prc 长度越界")
                }
                pos += 3 + size
            case 0x02: // Pcdt
                guard pos + 5 <= clx.count else {
                    throw ParseError.corrupt("CLX 中 Pcdt 头截断")
                }
                let size = ByteReader.u32le(clx, pos + 1)
                guard size <= clx.count - (pos + 5) else {
                    throw ParseError.corrupt("CLX 中 Pcdt 长度越界")
                }
                plcPcd = Array(clx[(pos + 5)..<(pos + 5 + size)])
                pos = clx.count
            default:
                throw ParseError.corrupt(
                    "CLX 中未知记录类型 0x\(String(clx[pos], radix: 16))")
            }
        }
        guard let plc = plcPcd else {
            throw ParseError.corrupt("CLX 中没有 Pcdt piece table")
        }

        // PlcPcd：n 个 piece 时为 (n+1) 个 CP（i32）+ n 个 Pcd（各 8 字节），
        // 总长 4(n+1)+8n = 12n+4，故 n = (lcb-4)/12。
        guard plc.count >= 4, (plc.count - 4) % 12 == 0 else {
            throw ParseError.corrupt("PlcPcd 长度 \(plc.count) 不符合 12n+4")
        }
        let pieceCount = (plc.count - 4) / 12
        var cps: [Int] = []
        cps.reserveCapacity(pieceCount + 1)
        for i in 0...pieceCount {
            cps.append(Int(Int32(bitPattern: UInt32(ByteReader.u32le(plc, i * 4)))))
        }
        for i in 1..<cps.count where cps[i] < cps[i - 1] {
            throw ParseError.corrupt("PlcPcd 的 CP 数组不是非递减序列")
        }

        // CP 空间依次是主文档、脚注、页眉页脚、批注、尾注、文本框等 story；
        // 只取主文档 [0, ccpText)。FIB 无 ccpText 字段时（cslw 过小）才取全部。
        let cpLimit = fib.ccpText ?? cps.last ?? 0
        guard cpLimit >= 0 else { throw ParseError.corrupt("FIB 的 ccpText 为负数") }

        var raw = ""
        let pcdBase = (pieceCount + 1) * 4
        for i in 0..<pieceCount {
            let takeStart = max(cps[i], 0)
            let takeEnd = min(cps[i + 1], cpLimit)
            guard takeEnd > takeStart else { continue }
            let skip = takeStart - cps[i]          // piece 内跳过的字符数
            let charCount = takeEnd - takeStart
            // Pcd：flags u16 + fc（FcCompressed）u32 + prm u16，fc 在偏移 2。
            let fcRaw = ByteReader.u32le(plc, pcdBase + i * 8 + 2)
            let isCompressed = fcRaw & 0x4000_0000 != 0   // bit30 fCompressed
            let fc = fcRaw & 0x3FFF_FFFF
            if isCompressed {
                // 8-bit piece：真实偏移 fc/2，每 CP 一字节（[MS-DOC] FcCompressed
                // 的映射表，0x80-0x9F 段即 CP1252 的已定义位）。
                let start = fc / 2 + skip
                guard start >= 0, start <= wordDocument.count,
                      charCount <= wordDocument.count - start else {
                    throw ParseError.corrupt("piece \(i) 的压缩文本超出 WordDocument 流")
                }
                raw += decodeCompressed(Array(wordDocument[start..<(start + charCount)]))
            } else {
                // 未压缩 piece：UTF-16LE，每 CP 两字节。
                let start = fc + skip * 2
                let byteCount = charCount * 2
                guard start >= 0, start <= wordDocument.count,
                      byteCount <= wordDocument.count - start else {
                    throw ParseError.corrupt("piece \(i) 的 UTF-16 文本超出 WordDocument 流")
                }
                let slice = Array(wordDocument[start..<(start + byteCount)])
                let units = stride(from: 0, to: byteCount, by: 2)
                    .map { UInt16(ByteReader.u16le(slice, $0)) }
                // 孤立代理项以 U+FFFD 替代，不整篇失败。
                raw += String(decoding: units, as: UTF16.self)
            }
        }
        return normalizeSpecialCharacters(raw)
    }

    /// [MS-DOC] FcCompressed 映射：字节即 Unicode 码点，唯 0x80-0x9F 按表映射
    /// （与 CP1252 已定义位一致；CP1252 未定义的 0x81/0x8D/0x8F/0x90/0x9D
    /// 不在规格表中，按码点本身保留）。
    private static let compressedHighMap: [UInt8: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E,
        0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6,
        0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152,
        0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C,
        0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
        0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A,
        0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
    ]

    private static func decodeCompressed(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(bytes.count)
        for byte in bytes {
            let value = compressedHighMap[byte] ?? UInt32(byte)
            if let scalar = UnicodeScalar(value) { scalars.append(scalar) }
        }
        return String(scalars)
    }

    /// Word 特殊字符（[MS-DOC] 2.4.1 附近的特殊字符表）归一为段落流：
    /// 0x0D 段落标记、0x07 单元格/行标记、0x0B 软换行、0x0C 分页、0x0E 分栏
    /// 均作换行（TXT 切章会去掉空行）；0x13/0x14/0x15 域开始/分隔/结束——
    /// 简化处理：跳过域指令、保留域结果（嵌套域用栈跟踪；无分隔符的域整段
    /// 指令丢弃）；0x1E 不换行连字符还原为 '-'，0x1F 可选连字符及其余 C0
    /// 控制字符（图片/脚注/批注引用占位等）丢弃，制表符保留。
    private static func normalizeSpecialCharacters(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        // 域栈：true 表示该层已越过 0x14、正在输出域结果。
        var fieldStack: [Bool] = []
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x13: // 域开始
                fieldStack.append(false)
            case 0x14: // 域分隔：其后为域结果
                if !fieldStack.isEmpty { fieldStack[fieldStack.count - 1] = true }
            case 0x15: // 域结束
                if !fieldStack.isEmpty { fieldStack.removeLast() }
            default:
                if fieldStack.last == false { continue } // 域指令，不输出
                switch scalar.value {
                case 0x0D, 0x0A, 0x07, 0x0B, 0x0C, 0x0E:
                    out.append("\n")
                case 0x09:
                    out.append("\t")
                case 0x1E:
                    out.append("-")
                case 0x00...0x1F, 0x7F:
                    break // 占位/控制字符丢弃
                default:
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}

// MARK: - FIB（[MS-DOC] 2.5.1 Fib、2.5.2 FibBase、2.5.3/2.5.4/2.5.5 各数组）

private struct FIB {
    var isEncrypted: Bool
    var usesOneTable: Bool
    /// 主文档 CP 数（FibRgLw97.ccpText）；数组过短无此字段时为 nil
    var ccpText: Int?
    var fcClx: Int
    var lcbClx: Int

    init(wordDocument: [UInt8]) throws {
        // FibBase 固定 32 字节：wIdent u16 @0、nFib u16 @2、…、flags u16 @10。
        guard wordDocument.count >= 32 else {
            throw ParseError.corrupt("WordDocument 流短于 FibBase（32 字节）")
        }
        let wIdent = ByteReader.u16le(wordDocument, 0)
        guard wIdent == 0xA5EC else {
            // 0xA5DC 是 Word 6/95 的 wIdent，其 FIB 无 FibRgFcLcb97 piece table。
            if wIdent == 0xA5DC {
                throw ParseError.unsupportedFeature(
                    "该 DOC 是 Word 95 或更早版本（wIdent 0xA5DC），暂不支持；仅支持 Word 97-2003，请另存为新版 DOC 或 DOCX")
            }
            throw ParseError.corrupt(
                "WordDocument 流 wIdent 不是 0xA5EC（实为 0x\(String(wIdent, radix: 16))）")
        }
        // flags（@10 的 u16）：bit8 fEncrypted、bit9 fWhichTblStm、bit15
        // fObfuscated（仅 fEncrypted 时有意义）。即字节 11 的 bit0/bit1。
        let flags = ByteReader.u16le(wordDocument, 10)
        isEncrypted = flags & 0x0100 != 0
        usesOneTable = flags & 0x0200 != 0
        if isEncrypted {
            // 加密文档只有 FibBase 是明文，其后字段为密文不可解析；
            // 先返回，由调用方抛加密错误，不拿密文当偏移猜。
            ccpText = nil
            fcClx = 0
            lcbClx = 0
            return
        }

        // 后续三段均由计数字段定位，不硬编码偏移（nFib 不同则数组长度不同）：
        //   csw u16 @32 → FibRgW97（csw 个 u16；Word97 为 14）
        //   cslw u16 → FibRgLw97（cslw 个 u32；Word97 为 22，ccpText 为第 3 项）
        //   cbRgFcLcb u16 → FibRgFcLcb97（cbRgFcLcb 对 fc/lcb；Word97 为 93 对，
        //     fcClx/lcbClx 为第 33 对。标准布局下即 154+33*8=418=0x1A2，
        //     与 [MS-DOC] Clx 示例一致。）
        func require(_ offset: Int, _ length: Int, _ what: String) throws {
            guard offset >= 0, length >= 0, offset <= wordDocument.count,
                  length <= wordDocument.count - offset else {
                throw ParseError.corrupt("FIB 的 \(what) 超出 WordDocument 流")
            }
        }
        try require(32, 2, "csw")
        let csw = ByteReader.u16le(wordDocument, 32)
        let cslwOffset = 34 + csw * 2
        try require(cslwOffset, 2, "cslw")
        let cslw = ByteReader.u16le(wordDocument, cslwOffset)
        let rgLwOffset = cslwOffset + 2
        try require(rgLwOffset, cslw * 4, "FibRgLw97")
        ccpText = cslw > 3
            ? Int(Int32(bitPattern: UInt32(ByteReader.u32le(wordDocument, rgLwOffset + 3 * 4))))
            : nil
        let cbRgFcLcbOffset = rgLwOffset + cslw * 4
        try require(cbRgFcLcbOffset, 2, "cbRgFcLcb")
        let cbRgFcLcb = ByteReader.u16le(wordDocument, cbRgFcLcbOffset)
        guard cbRgFcLcb > 33 else {
            throw ParseError.unsupportedFeature(
                "该 DOC 的 FIB 只有 \(cbRgFcLcb) 对 fc/lcb（无 fcClx），不是 Word 97-2003 结构，暂不支持")
        }
        let fcClxOffset = cbRgFcLcbOffset + 2 + 33 * 8
        try require(fcClxOffset, 8, "fcClx/lcbClx")
        fcClx = ByteReader.u32le(wordDocument, fcClxOffset)
        lcbClx = ByteReader.u32le(wordDocument, fcClxOffset + 4)
    }
}

// MARK: - CFB 容器（[MS-CFB] 2.2 Header、2.3 DIFAT/FAT、2.6 Directory、2.7 MiniFAT）

private struct CompoundFile {
    private let bytes: [UInt8]
    private let sectorSize: Int
    private let miniSectorSize: Int
    private let miniCutoff: Int
    private let fat: [Int]       // 每项为下一扇区号或特殊值（见下）
    private let miniFat: [Int]
    private let miniStream: [UInt8]
    private let entries: [DirectoryEntry]

    // [MS-CFB] 特殊扇区号：FREESECT / ENDOFCHAIN / FATSECT / DIFSECT，
    // 常规扇区号必须 ≤ MAXREGSECT (0xFFFFFFFA)。
    private static let endOfChain = 0xFFFF_FFFE
    private static let maxRegularSector = 0xFFFF_FFFA

    private struct DirectoryEntry {
        var name: String
        var objectType: UInt8 // 0 空、1 storage、2 stream、5 root
        var startSector: Int
        var size: Int
    }

    init(bytes: [UInt8]) throws {
        self.bytes = bytes
        // Header 512 字节（v4 时补齐到一个 4096 扇区）：签名 @0、
        // majorVersion u16 @26、byteOrder u16 @28、sectorShift u16 @30、
        // miniSectorShift u16 @32、numFATSectors u32 @44、
        // firstDirectorySector u32 @48、miniStreamCutoff u32 @56、
        // firstMiniFATSector u32 @60、numMiniFATSectors u32 @64、
        // firstDIFATSector u32 @68、numDIFATSectors u32 @72、
        // DIFAT[109] u32 @76（共 436 字节）。
        let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        guard bytes.count >= 512, Array(bytes[0..<8]) == signature else {
            throw ParseError.corrupt("不是 OLE/CFB 复合文档（签名 D0CF11E0A1B11AE1 不匹配）")
        }
        guard ByteReader.u16le(bytes, 28) == 0xFFFE else {
            throw ParseError.corrupt("CFB byteOrder 不是 0xFFFE")
        }
        let majorVersion = ByteReader.u16le(bytes, 26)
        let sectorShift = ByteReader.u16le(bytes, 30)
        let miniSectorShift = ByteReader.u16le(bytes, 32)
        // 规格：v3 sectorShift=9（512）、v4 sectorShift=12（4096），
        // miniSectorShift 恒为 6（64）。
        guard (majorVersion == 3 && sectorShift == 9)
                || (majorVersion == 4 && sectorShift == 12) else {
            throw ParseError.corrupt(
                "CFB 版本/扇区大小组合异常（major=\(majorVersion)，sectorShift=\(sectorShift)）")
        }
        guard miniSectorShift == 6 else {
            throw ParseError.corrupt("CFB miniSectorShift 不是 6（实为 \(miniSectorShift)）")
        }
        sectorSize = 1 << sectorShift
        miniSectorSize = 1 << miniSectorShift
        let cutoff = ByteReader.u32le(bytes, 56)
        miniCutoff = cutoff > 0 ? cutoff : 4096

        // 先收集 DIFAT 列出的 FAT 扇区号：头内 109 项 + DIFAT 扇区链
        // （每扇区 sectorSize/4-1 项，末项为下一 DIFAT 扇区号）。
        var fatSectorIDs: [Int] = []
        for i in 0..<109 {
            let id = ByteReader.u32le(bytes, 76 + i * 4)
            if id <= Self.maxRegularSector { fatSectorIDs.append(id) }
        }
        var difatSector = ByteReader.u32le(bytes, 68)
        var visitedDifat: Set<Int> = []
        while difatSector != Self.endOfChain {
            guard difatSector <= Self.maxRegularSector,
                  !visitedDifat.contains(difatSector) else {
                throw ParseError.corrupt("CFB DIFAT 链异常（扇区 \(difatSector)）")
            }
            visitedDifat.insert(difatSector)
            let sector = try Self.sector(bytes, difatSector, sectorSize)
            let entriesPerSector = sectorSize / 4
            for i in 0..<(entriesPerSector - 1) {
                let id = ByteReader.u32le(sector, i * 4)
                if id <= Self.maxRegularSector { fatSectorIDs.append(id) }
            }
            difatSector = ByteReader.u32le(sector, (entriesPerSector - 1) * 4)
        }
        guard !fatSectorIDs.isEmpty else {
            throw ParseError.corrupt("CFB 没有 FAT 扇区")
        }

        var fat: [Int] = []
        for id in fatSectorIDs {
            let sector = try Self.sector(bytes, id, sectorSize)
            for offset in stride(from: 0, to: sectorSize, by: 4) {
                fat.append(ByteReader.u32le(sector, offset))
            }
        }
        self.fat = fat

        // 目录流：firstDirectorySector 起的 FAT 链，128 字节一条目。
        let directoryBytes = try Self.readChain(
            bytes: bytes, fat: fat, sectorSize: sectorSize,
            start: ByteReader.u32le(bytes, 48), what: "目录")
        var entries: [DirectoryEntry] = []
        var offset = 0
        while offset + 128 <= directoryBytes.count {
            let entry = Array(directoryBytes[offset..<(offset + 128)])
            offset += 128
            let objectType = entry[66]
            guard objectType != 0 else { continue } // 空条目
            // 名称：@0 起 64 字节 UTF-16LE，nameLength u16 @64 含结尾 NUL。
            let nameLength = ByteReader.u16le(entry, 64)
            var name = ""
            if nameLength >= 2, nameLength <= 64 {
                name = String(data: Data(entry[0..<(nameLength - 2)]),
                              encoding: .utf16LittleEndian) ?? ""
            }
            // 起始扇区 u32 @116、流大小 u64 @120（v3 高 4 字节应忽略）。
            let size = majorVersion == 3
                ? ByteReader.u32le(entry, 120)
                : ByteReader.u64le(entry, 120)
            entries.append(DirectoryEntry(
                name: name, objectType: objectType,
                startSector: ByteReader.u32le(entry, 116), size: size))
        }
        self.entries = entries

        // MiniFAT 链（firstMiniFATSector @60，可能为 ENDOFCHAIN 表示无小流）。
        var miniFat: [Int] = []
        let firstMiniFat = ByteReader.u32le(bytes, 60)
        if firstMiniFat != Self.endOfChain {
            let miniFatBytes = try Self.readChain(
                bytes: bytes, fat: fat, sectorSize: sectorSize,
                start: firstMiniFat, what: "MiniFAT")
            for offset in stride(from: 0, to: miniFatBytes.count - 3, by: 4) {
                miniFat.append(ByteReader.u32le(miniFatBytes, offset))
            }
        }
        self.miniFat = miniFat

        // ministream 是 root 条目（type 5）的普通 FAT 链，截到其声明大小。
        if let root = entries.first(where: { $0.objectType == 5 }),
           root.startSector != Self.endOfChain, root.size > 0 {
            let chain = try Self.readChain(
                bytes: bytes, fat: fat, sectorSize: sectorSize,
                start: root.startSector, what: "ministream")
            guard root.size <= chain.count else {
                throw ParseError.corrupt("CFB ministream 声明大小超出其扇区链")
            }
            miniStream = Array(chain[0..<root.size])
        } else {
            miniStream = []
        }
    }

    /// 按名取流（根目录下的 WordDocument/Table/SummaryInformation）。
    /// 目录条目本是红黑树，这里线性扫描全部条目按名匹配（同名嵌套 storage
    /// 内的流可能误配，Word 的关键流都在根下，可接受）。
    /// 流不存在返回 nil；存在但链损坏抛 corrupt，不掩盖。
    func stream(named name: String) throws -> [UInt8]? {
        guard let entry = entries.first(where: {
            $0.objectType == 2 && $0.name.lowercased() == name.lowercased()
        }) else { return nil }
        return try readStream(entry)
    }

    private func readStream(_ entry: DirectoryEntry) throws -> [UInt8] {
        guard entry.size >= 0 else {
            throw ParseError.corrupt("CFB 流 \(entry.name) 大小为负")
        }
        if entry.size == 0 { return [] }
        if entry.size < miniCutoff {
            // 小流：ministream 内的 64 字节 mini 扇区链，由 MiniFAT 串联。
            var result: [UInt8] = []
            var current = entry.startSector
            var visited: Set<Int> = []
            while current != Self.endOfChain {
                guard current <= Self.maxRegularSector, current < miniFat.count,
                      !visited.contains(current) else {
                    throw ParseError.corrupt("CFB 流 \(entry.name) 的 mini 扇区链异常")
                }
                visited.insert(current)
                let start = current * miniSectorSize
                guard start <= miniStream.count,
                      miniSectorSize <= miniStream.count - start else {
                    throw ParseError.corrupt("CFB 流 \(entry.name) 的 mini 扇区越界")
                }
                result += miniStream[start..<(start + miniSectorSize)]
                if result.count >= entry.size { break }
                current = miniFat[current]
            }
            guard result.count >= entry.size else {
                throw ParseError.corrupt("CFB 流 \(entry.name) 的 mini 扇区链过短")
            }
            return Array(result[0..<entry.size])
        }
        let chain = try Self.readChain(
            bytes: bytes, fat: fat, sectorSize: sectorSize,
            start: entry.startSector, what: "流 \(entry.name)")
        guard entry.size <= chain.count else {
            throw ParseError.corrupt("CFB 流 \(entry.name) 声明大小超出其扇区链")
        }
        return Array(chain[0..<entry.size])
    }

    /// 扇区 n 位于文件偏移 (n+1)*sectorSize（头占第一个扇区位置）。
    private static func sector(_ bytes: [UInt8], _ id: Int,
                               _ sectorSize: Int) throws -> [UInt8] {
        let start = (id + 1) * sectorSize
        guard id >= 0, start >= 0, start <= bytes.count,
              sectorSize <= bytes.count - start else {
            throw ParseError.corrupt("CFB 扇区 \(id) 超出文件范围")
        }
        return Array(bytes[start..<(start + sectorSize)])
    }

    /// 沿 FAT 链读完整条链（不截断，截断由调用方按声明大小做）。
    private static func readChain(bytes: [UInt8], fat: [Int], sectorSize: Int,
                                  start: Int, what: String) throws -> [UInt8] {
        var result: [UInt8] = []
        var current = start
        var visited: Set<Int> = []
        while current != endOfChain {
            guard current <= maxRegularSector, current < fat.count,
                  !visited.contains(current) else {
                throw ParseError.corrupt("CFB \(what) 的 FAT 链异常（扇区 \(current)）")
            }
            visited.insert(current)
            result += try sector(bytes, current, sectorSize)
            current = fat[current]
        }
        return result
    }
}

// MARK: - SummaryInformation（[MS-OLEPS] 属性集）

private enum SummaryInformation {
    /// FMTID_SummaryInformation {F29F85E0-4FF9-1068-AB91-08002B27B3D9}
    /// 在流中的字节序（GUID 前三段小端）。
    private static let fmtid: [UInt8] = [
        0xE0, 0x85, 0x9F, 0xF2, 0xF9, 0x4F, 0x68, 0x10,
        0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9,
    ]

    /// 元数据是可选的：任何结构不一致都返回 nil，上层用文件名兜底，
    /// 不因摘要流损坏而整本书打不开。
    static func parse(_ bytes: [UInt8]) -> (title: String?, author: String)? {
        // 属性集流头：byteOrder u16 @0（0xFFFE）、version u16 @2、
        // systemIdentifier u32 @4、CLSID 16 @8、numPropertySets u32 @24，
        // 其后每集 FMTID 16 字节 + offset u32（自流首计）。
        guard bytes.count >= 28, ByteReader.u16le(bytes, 0) == 0xFFFE else { return nil }
        let setCount = ByteReader.u32le(bytes, 24)
        guard setCount >= 1, setCount <= 2,
              28 + setCount * 20 <= bytes.count else { return nil }
        var sectionOffset: Int?
        for i in 0..<setCount {
            let base = 28 + i * 20
            if Array(bytes[base..<(base + 16)]) == fmtid {
                sectionOffset = ByteReader.u32le(bytes, base + 16)
            }
        }
        guard let section = sectionOffset,
              section >= 0, section + 8 <= bytes.count else { return nil }

        // 属性集：size u32、numProperties u32，其后每项 id u32 + offset u32
        // （offset 自属性集首计）；值 = type u16 + 填充 u16 + 数据。
        let sectionSize = ByteReader.u32le(bytes, section)
        let propertyCount = ByteReader.u32le(bytes, section + 4)
        guard sectionSize >= 8, sectionSize <= bytes.count - section,
              propertyCount <= 64,
              8 + propertyCount * 8 <= sectionSize else { return nil }

        var offsets: [Int: Int] = [:]
        for i in 0..<propertyCount {
            let base = section + 8 + i * 8
            offsets[ByteReader.u32le(bytes, base)] = ByteReader.u32le(bytes, base + 4)
        }

        // 属性 1 = 代码页（VT_I2），决定 VT_LPSTR 的解码；缺失按 1252。
        var codepage = 1252
        if let relative = offsets[1], let value = valueBytes(bytes, section, sectionSize, relative),
           value.count >= 6, ByteReader.u16le(value, 0) == 2 {
            codepage = Int(Int16(bitPattern: UInt16(ByteReader.u16le(value, 4))))
        }

        func stringProperty(_ id: Int) -> String? {
            guard let relative = offsets[id],
                  let value = valueBytes(bytes, section, sectionSize, relative),
                  value.count >= 8 else { return nil }
            let type = ByteReader.u16le(value, 0)
            let length = ByteReader.u32le(value, 4)
            switch type {
            case 30: // VT_LPSTR：length 为字节数（含结尾 NUL），按代码页解
                guard length >= 1, length <= value.count - 8 else { return nil }
                let raw = Array(value[8..<(8 + length)]).prefix { $0 != 0 }
                let text: String
                if codepage == 1200 {
                    text = String(data: Data(raw), encoding: .utf16LittleEndian) ?? ""
                } else {
                    text = RTFParser.decodeBytes(Array(raw), codepage: codepage)
                }
                return cleaned(text)
            case 31: // VT_LPWSTR：length 为字符数（含结尾 NUL），UTF-16LE
                guard length >= 1, length * 2 <= value.count - 8 else { return nil }
                let raw = Data(value[8..<(8 + length * 2)])
                return cleaned(String(data: raw, encoding: .utf16LittleEndian) ?? "")
            default:
                return nil
            }
        }

        // PIDSI_TITLE=2、PIDSI_AUTHOR=4。
        return (title: stringProperty(2), author: stringProperty(4) ?? "")
    }

    private static func valueBytes(_ bytes: [UInt8], _ section: Int,
                                   _ sectionSize: Int, _ relative: Int) -> [UInt8]? {
        guard relative >= 0, relative < sectionSize else { return nil }
        return Array(bytes[(section + relative)..<(section + sectionSize)])
    }

    private static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(
            in: CharacterSet(charactersIn: "\0 \t\r\n"))
        return trimmed.isEmpty ? nil : trimmed
    }
}
