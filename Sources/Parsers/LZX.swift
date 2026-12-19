import Foundation

// MARK: - LZX 解码器（实验性，未经真实 CHM 样本验证）
//
// 规格来源（2026-12-19 核实）：
// - Microsoft [MS-PATCH]《LZX DELTA Compression and Decompression》：
//   主树元素数 = 256 + 8×位置槽数、长度树 249 元素、pretree 20 元素×4 位、
//   pretree 符号 0-16 为长度增量 (prev-code) mod 17、17 = 4+getbits(4) 个零、
//   18 = 20+getbits(5) 个零、19 = 4+getbits(1) 个相同新长度；
//   对齐偏移树 8 元素×3 位；位置槽基准/extra bits 表；R0/R1/R2 重复偏移；
//   块类型 1=verbatim、2=aligned offset、3=uncompressed，块头 3 位类型+24 位长度。
//   https://download.microsoft.com/download/5/D/D/5DD33FDF-91F5-496D-9884-0A0B0EE698BB/[MS-PATCH].pdf
// - libmspack lzxd.c（cabextract 的 LZX 实现）：常规 LZX 窗口 2^15…2^21、
//   帧 32768 字节、位置槽数表 [30,32,34,36,38,42,50]（窗口位 15…21）、
//   extra_bits 公式、主元素 = 256+(槽<<3|长度头)、长度头 7 时读长度树、
//   匹配长度 = 头+2、偏移 = position_base[槽]-2+extra、E8 帧级恢复公式、
//   未压缩块对齐后 12 字节 R0/R1/R2。注意其文件头注释指出微软 CAB LZX
//   文档有多处与实现不符（如对齐树在主/长度树之前），本实现按实现走。
// - chmlib lzx.c（CHM 专用，长期实际使用）：CHM 流没有 CAB 的 Intel 头位，
//   intel_filesize 固定 12000000；按 32KB 帧解码、ResetTable 给每帧压缩偏移。
//   与 libmspack/ClamAV 按 CAB 方式读 Intel 头位的做法冲突——本实现 CHM
//   路径按 chmlib，CAB 头位模式仅作 .streamHeader 保留。真实样本验证前
//   此分歧是首要风险，故整体标注「实验性」，解出后另做合理性校验兜底。
// - CHM ControlData/ResetTable 结构：ClamAV chmunpack.c 与 Apache Tika
//   ChmLzxcControlData/ChmLzxcResetTable（字段偏移见 ParsersWave2 CHMParser）。
//
// 未实现/未验证：LZX DELTA 的超长匹配（257 后额外长度）与 reference data
// 不实现（CHM 不用）；aligned offset 块已按规格实现但无测试向量；
// 长度树 footer（长度头=7）已实现但无测试向量；无真实 CHM/CAB 样本验证。

enum LZXDecoder {
    /// Intel E8 译码参数来源：CHM 固定值（chmlib）或流头位（CAB/libmspack）
    enum IntelMode {
        case chmFixed          // 无头位，filesize = 12000000
        case streamHeader      // 每复位间隔读 1 位，置位再读 16+16 位 filesize
    }

    static let frameSize = 32768
    static let lengthTreeCount = 249
    static let pretreeCount = 20
    static let chmIntelFileSize = 12000000

    /// 窗口位 15…21 对应的位置槽数（libmspack position_slots 表前 7 项；
    /// MS-PATCH 表中 128KB=34、256KB=36、512KB=38、1MB=42、2MB=50 与此一致，
    /// 32KB=30、64KB=32 为常规 LZX 段）
    static func positionSlotCount(windowBits: Int) -> Int? {
        let table = [30, 32, 34, 36, 38, 42, 50]
        guard (15...21).contains(windowBits) else { return nil }
        return table[windowBits - 15]
    }

    /// 位置槽 extra bits：槽<4 为 0；4≤槽<36 为 槽/2-1；槽≥36 为 17
    /// （libmspack lzxd.c 注释公式；与 MS-PATCH 位置槽表逐项一致）
    static func extraBits(slot: Int) -> Int {
        if slot < 4 { return 0 }
        if slot >= 36 { return 17 }
        return slot / 2 - 1
    }

    /// 位置槽基准：base[0]=0，base[i]=base[i-1]+(1<<extraBits(i-1))
    /// （libmspack 公式；如 base[30]=32768、base[4]=4、base[3]=3）
    static func positionBase(slot: Int) -> Int {
        var base = 0
        var i = 0
        while i < slot {
            base += 1 << extraBits(slot: i)
            i += 1
        }
        return base
    }

    /// 解压整段 LZX 流。
    /// - frameOffsets: 每 32KB 帧在压缩流中的起始偏移（CHM ResetTable）；
    ///   为 nil 时帧间按 16 位边界对齐顺序读（CAB 式，未验证）。
    /// - resetIntervalFrames: 每多少帧复位一次状态（R0/R1/R2=1、树长清零、
    ///   Intel 状态清零）；CHM 由 ControlData 的 reset interval 换算。
    static func decompress(compressed: [UInt8], windowBits: Int,
                           resetIntervalFrames: Int, uncompressedLength: Int,
                           frameOffsets: [Int]? = nil,
                           intelMode: IntelMode = .chmFixed) throws -> [UInt8] {
        guard let slots = positionSlotCount(windowBits: windowBits) else {
            throw ParseError.unsupportedFeature(
                "LZX 窗口位 \(windowBits) 不支持（仅 15…21，即 32KB…2MB）")
        }
        guard resetIntervalFrames >= 1 else {
            throw ParseError.corrupt("LZX reset interval 异常：\(resetIntervalFrames) 帧")
        }
        guard uncompressedLength >= 0, uncompressedLength <= 512 * 1024 * 1024 else {
            throw ParseError.unsupportedFeature(
                "LZX 解压后长度 \(uncompressedLength) 超出上限（512MB）")
        }
        let frameCount = (uncompressedLength + frameSize - 1) / frameSize
        if let frameOffsets {
            guard frameOffsets.count == frameCount else {
                throw ParseError.corrupt(
                    "LZX ResetTable 帧数 \(frameOffsets.count) 与解压长度所需帧数 \(frameCount) 不一致")
            }
            var previous = -1
            for offset in frameOffsets {
                guard offset >= previous, offset >= 0, offset <= compressed.count else {
                    throw ParseError.corrupt("LZX ResetTable 帧偏移异常：\(offset)")
                }
                previous = offset
            }
        }
        let engine = LZXEngine(compressed: compressed, windowBits: windowBits,
                            slotCount: slots, resetIntervalFrames: resetIntervalFrames,
                            intelMode: intelMode)
        return try engine.run(uncompressedLength: uncompressedLength,
                              frameOffsets: frameOffsets)
    }
}

// MARK: - 位流（小端 16 位字，字内高位先行）

private struct LZXBitReader {
    let bytes: [UInt8]
    private(set) var bitPos = 0
    private var paddedBits = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func seek(byteOffset: Int) {
        bitPos = byteOffset * 8
    }

    /// 对齐到下一个 16 位字边界
    mutating func align16() {
        bitPos = (bitPos + 15) / 16 * 16
    }

    mutating func readBits(_ count: Int) throws -> Int {
        var result = 0
        var remaining = count
        while remaining > 0 {
            let wordIndex = bitPos / 16
            let bitInWord = bitPos % 16
            let take = min(remaining, 16 - bitInWord)
            let byteIndex = wordIndex * 2
            var word = 0
            if byteIndex < bytes.count {
                word = Int(bytes[byteIndex])
                if byteIndex + 1 < bytes.count {
                    word |= Int(bytes[byteIndex + 1]) << 8
                }
            } else {
                // 帧尾允许少量补零位（对齐填充），超量视为截断
                paddedBits += take
                if paddedBits > 32 {
                    throw ParseError.corrupt("LZX 位流截断（读至压缩数据之外）")
                }
            }
            let shift = 16 - bitInWord - take
            result = (result << take) | ((word >> shift) & ((1 << take) - 1))
            bitPos += take
            remaining -= take
        }
        return result
    }

    /// 对齐后读原始字节（未压缩块的 R0/R1/R2 与数据）
    mutating func readRawBytes(_ count: Int) throws -> [UInt8] {
        align16()
        let start = bitPos / 8
        guard start >= 0, start + count <= bytes.count else {
            throw ParseError.corrupt("LZX 未压缩块数据截断")
        }
        bitPos = (start + count) * 8
        return Array(bytes[start..<(start + count)])
    }

    /// 未压缩块数据续读：已在字节边界时不重复对齐
    mutating func readRawBytesAligned(_ count: Int) throws -> [UInt8] {
        let start = bitPos / 8
        guard bitPos % 8 == 0, start >= 0, start + count <= bytes.count else {
            throw ParseError.corrupt("LZX 未压缩块数据截断")
        }
        bitPos = (start + count) * 8
        return Array(bytes[start..<(start + count)])
    }
}

// MARK: - 规范 Huffman 码（长度数组 → 码表，算术解码）

private struct LZXCanonicalCode {
    /// 每长度的码数（下标 0 不用），最长 16
    let counts: [Int]
    /// 按 (长度, 符号) 排序的符号表
    let symbols: [Int]
    var isEmpty: Bool { symbols.isEmpty }

    init(lengths: [Int], treeName: String) throws {
        var counts = [Int](repeating: 0, count: 17)
        for length in lengths {
            guard (0...16).contains(length) else {
                throw ParseError.corrupt("LZX \(treeName) 码长异常：\(length)")
            }
            if length > 0 { counts[length] += 1 }
        }
        // Kraft 和校验：过订阅必为损坏；不完全码容忍（解到空洞时报错），
        // 空树容忍（长度树在无匹配块中可为空，libmspack 亦然）
        var kraft = 0
        for length in 1...16 where counts[length] > 0 {
            kraft += counts[length] << (16 - length)
        }
        guard kraft <= 1 << 16 else {
            throw ParseError.corrupt("LZX \(treeName) Huffman 码过订阅")
        }
        var symbols: [Int] = []
        symbols.reserveCapacity(lengths.count)
        for length in 1...16 {
            for (symbol, symbolLength) in lengths.enumerated() where symbolLength == length {
                symbols.append(symbol)
            }
        }
        self.counts = counts
        self.symbols = symbols
    }

    func decode(_ reader: inout LZXBitReader, treeName: String) throws -> Int {
        guard !isEmpty else {
            throw ParseError.corrupt("LZX \(treeName) 为空却被使用")
        }
        var code = 0
        var first = 0
        var index = 0
        for length in 1...16 {
            code = (code << 1) | (try reader.readBits(1))
            let count = counts[length]
            if code - first < count {
                return symbols[index + code - first]
            }
            index += count
            first = (first + count) << 1
        }
        throw ParseError.corrupt("LZX \(treeName) Huffman 码无效（位流损坏或不兼容）")
    }
}

// MARK: - 解码引擎

private final class LZXEngine {
    private let windowSize: Int
    private let mainCount: Int
    private let resetIntervalFrames: Int
    private let intelMode: LZXDecoder.IntelMode
    private var reader: LZXBitReader

    private var window: [UInt8]
    private var windowPos = 0
    private var output: [UInt8] = []
    private var outputSinceReset = 0
    private var framesSinceReset = 0

    private var mainLens: [Int]
    private var lengthLens: [Int]
    private var mainTree: LZXCanonicalCode?
    private var lengthTree: LZXCanonicalCode?
    private var alignedTree: LZXCanonicalCode?

    private var blockType = 0
    private var blockLength = 0
    private var blockRemaining = 0
    private var r0 = 1
    private var r1 = 1
    private var r2 = 1
    private var intelStarted = false
    private var intelFileSize = 0

    init(compressed: [UInt8], windowBits: Int, slotCount: Int,
         resetIntervalFrames: Int, intelMode: LZXDecoder.IntelMode) {
        self.windowSize = 1 << windowBits
        self.mainCount = 256 + slotCount * 8
        self.resetIntervalFrames = resetIntervalFrames
        self.intelMode = intelMode
        self.reader = LZXBitReader(bytes: compressed)
        self.window = [UInt8](repeating: 0, count: 1 << windowBits)
        self.mainLens = [Int](repeating: 0, count: 256 + slotCount * 8)
        self.lengthLens = [Int](repeating: 0, count: LZXDecoder.lengthTreeCount)
    }

    func run(uncompressedLength: Int, frameOffsets: [Int]?) throws -> [UInt8] {
        output.reserveCapacity(uncompressedLength)
        let frameCount = (uncompressedLength + LZXDecoder.frameSize - 1)
            / LZXDecoder.frameSize
        for frame in 0..<frameCount {
            let frameLength = min(LZXDecoder.frameSize,
                                  uncompressedLength - frame * LZXDecoder.frameSize)
            if let frameOffsets {
                reader.seek(byteOffset: frameOffsets[frame])
            } else if frame > 0 {
                reader.align16()
            }
            if frame % resetIntervalFrames == 0 {
                try resetState()
            }
            let frameStartOutput = output.count
            let frameStartSinceReset = outputSinceReset
            try decodeFrame(length: frameLength)
            applyE8(frameStart: frameStartOutput, frameLength: frameLength,
                    frameStartSinceReset: frameStartSinceReset)
            framesSinceReset += 1
        }
        guard output.count == uncompressedLength else {
            throw ParseError.corrupt(
                "LZX 解压长度不符：得 \(output.count)，应 \(uncompressedLength)")
        }
        return output
    }

    private func resetState() throws {
        r0 = 1; r1 = 1; r2 = 1
        blockType = 0
        blockLength = 0
        blockRemaining = 0
        mainLens = [Int](repeating: 0, count: mainCount)
        lengthLens = [Int](repeating: 0, count: LZXDecoder.lengthTreeCount)
        mainTree = nil
        lengthTree = nil
        alignedTree = nil
        windowPos = 0
        outputSinceReset = 0
        framesSinceReset = 0
        intelStarted = false
        switch intelMode {
        case .chmFixed:
            intelFileSize = LZXDecoder.chmIntelFileSize
        case .streamHeader:
            if try reader.readBits(1) == 1 {
                let high = try reader.readBits(16)
                let low = try reader.readBits(16)
                intelFileSize = (high << 16) | low
            } else {
                intelFileSize = 0
            }
        }
    }

    private func decodeFrame(length frameLength: Int) throws {
        var frameRemaining = frameLength
        while frameRemaining > 0 {
            if blockRemaining == 0 {
                try readBlockHeader()
            }
            switch blockType {
            case 1, 2:
                let produced = try decodeMatchOrLiteral(frameRemaining: frameRemaining)
                frameRemaining -= produced
            case 3:
                let count = min(blockRemaining, frameRemaining)
                let raw = try reader.readRawBytesAligned(count)
                for byte in raw { appendByte(byte) }
                blockRemaining -= count
                frameRemaining -= count
            default:
                throw ParseError.corrupt("LZX 块类型异常：\(blockType)")
            }
        }
    }

    private func readBlockHeader() throws {
        // 上一未压缩块结束后位流须回到 16 位边界（奇数长块带 1 填充字节，
        // 对齐动作等价覆盖；帧首由 ResetTable 偏移定位时亦无害）
        if blockType == 3 {
            reader.align16()
        }
        blockType = try reader.readBits(3)
        let high = try reader.readBits(16)
        let low = try reader.readBits(8)
        blockLength = (high << 8) | low
        guard blockLength > 0 else {
            throw ParseError.corrupt("LZX 块长度为 0")
        }
        blockRemaining = blockLength
        switch blockType {
        case 2:
            var alignedLens: [Int] = []
            for _ in 0..<8 { alignedLens.append(try reader.readBits(3)) }
            alignedTree = try LZXCanonicalCode(lengths: alignedLens, treeName: "对齐偏移树")
            try readVerbatimTrees()
        case 1:
            alignedTree = nil
            try readVerbatimTrees()
        case 3:
            intelStarted = true
            let stored = try reader.readRawBytes(12)
            r0 = Int(stored[0]) | Int(stored[1]) << 8 | Int(stored[2]) << 16 | Int(stored[3]) << 24
            r1 = Int(stored[4]) | Int(stored[5]) << 8 | Int(stored[6]) << 16 | Int(stored[7]) << 24
            r2 = Int(stored[8]) | Int(stored[9]) << 8 | Int(stored[10]) << 16 | Int(stored[11]) << 24
        default:
            throw ParseError.corrupt(
                "LZX 块类型 \(blockType) 无效（仅 1=verbatim、2=aligned、3=uncompressed）")
        }
    }

    private func readVerbatimTrees() throws {
        try readLengths(&mainLens, first: 0, last: 256)
        try readLengths(&mainLens, first: 256, last: mainCount)
        mainTree = try LZXCanonicalCode(lengths: mainLens, treeName: "主树")
        if mainLens[0xE8] != 0 { intelStarted = true }
        try readLengths(&lengthLens, first: 0, last: LZXDecoder.lengthTreeCount)
        lengthTree = try LZXCanonicalCode(lengths: lengthLens, treeName: "长度树")
    }

    /// pretree 解码一段树长：20 个 4 位 pretree 码长，随后增量/RLE 符号流。
    /// lens 中保存上一块的长度（增量基准），复位时已清零。
    private func readLengths(_ lens: inout [Int], first: Int, last: Int) throws {
        var pretreeLens: [Int] = []
        for _ in 0..<LZXDecoder.pretreeCount {
            pretreeLens.append(try reader.readBits(4))
        }
        let pretree = try LZXCanonicalCode(lengths: pretreeLens, treeName: "pretree")
        var x = first
        while x < last {
            let symbol = try pretree.decode(&reader, treeName: "pretree")
            switch symbol {
            case 17:
                let run = (try reader.readBits(4)) + 4
                guard x + run <= last else {
                    throw ParseError.corrupt("LZX pretree 零游程越界")
                }
                for i in x..<(x + run) { lens[i] = 0 }
                x += run
            case 18:
                let run = (try reader.readBits(5)) + 20
                guard x + run <= last else {
                    throw ParseError.corrupt("LZX pretree 零游程越界")
                }
                for i in x..<(x + run) { lens[i] = 0 }
                x += run
            case 19:
                let run = (try reader.readBits(1)) + 4
                guard x + run <= last else {
                    throw ParseError.corrupt("LZX pretree 同长游程越界")
                }
                let delta = try pretree.decode(&reader, treeName: "pretree")
                guard delta <= 16 else {
                    throw ParseError.corrupt("LZX pretree 同长增量符号异常：\(delta)")
                }
                let value = (lens[x] - delta + 17) % 17
                for i in x..<(x + run) { lens[i] = value }
                x += run
            default:
                lens[x] = (lens[x] - symbol + 17) % 17
                x += 1
            }
        }
    }

    /// 解一个字面或匹配，返回产出字节数
    private func decodeMatchOrLiteral(frameRemaining: Int) throws -> Int {
        guard let mainTree else {
            throw ParseError.corrupt("LZX 主树未建立")
        }
        let element = try mainTree.decode(&reader, treeName: "主树")
        if element < 256 {
            guard blockRemaining >= 1 else {
                throw ParseError.corrupt("LZX 字面越过块尾")
            }
            appendByte(UInt8(element))
            blockRemaining -= 1
            return 1
        }
        let matchElement = element - 256
        let lengthHeader = matchElement & 7
        let slot = matchElement >> 3
        var matchLength = lengthHeader
        if lengthHeader == 7 {
            guard let lengthTree, !lengthTree.isEmpty else {
                throw ParseError.corrupt("LZX 匹配需要长度树但长度树为空")
            }
            matchLength += try lengthTree.decode(&reader, treeName: "长度树")
        }
        matchLength += 2
        let offset = try decodeOffset(slot: slot)
        guard matchLength <= blockRemaining else {
            throw ParseError.corrupt("LZX 匹配长度越过块尾")
        }
        guard matchLength <= frameRemaining else {
            throw ParseError.corrupt("LZX 匹配越过帧尾")
        }
        guard offset >= 1, offset <= windowSize, offset <= outputSinceReset else {
            throw ParseError.corrupt(
                "LZX 匹配偏移 \(offset) 越界（窗口 \(windowSize)，复位后已产出 \(outputSinceReset)）")
        }
        for _ in 0..<matchLength {
            let source = (windowPos - offset + windowSize) % windowSize
            appendByte(window[source])
        }
        blockRemaining -= matchLength
        return matchLength
    }

    private func decodeOffset(slot: Int) throws -> Int {
        switch slot {
        case 0:
            return r0
        case 1:
            let offset = r1
            r1 = r0; r0 = offset
            return offset
        case 2:
            let offset = r2
            r2 = r0; r0 = offset
            return offset
        default:
            let extra = LZXDecoder.extraBits(slot: slot)
            var value = 0
            if blockType == 2 {
                // aligned offset：extra>3 时高位 verbatim、低 3 位走对齐树；
                // extra==3 全走对齐树；extra 1…2 verbatim；extra==0 无附加
                if extra > 3 {
                    value = (try reader.readBits(extra - 3)) << 3
                    guard let alignedTree else {
                        throw ParseError.corrupt("LZX 对齐偏移树未建立")
                    }
                    value += try alignedTree.decode(&reader, treeName: "对齐偏移树")
                } else if extra == 3 {
                    guard let alignedTree else {
                        throw ParseError.corrupt("LZX 对齐偏移树未建立")
                    }
                    value = try alignedTree.decode(&reader, treeName: "对齐偏移树")
                } else if extra > 0 {
                    value = try reader.readBits(extra)
                }
            } else if extra > 0 {
                value = try reader.readBits(extra)
            }
            let offset = LZXDecoder.positionBase(slot: slot) - 2 + value
            r2 = r1; r1 = r0; r0 = offset
            return offset
        }
    }

    private func appendByte(_ byte: UInt8) {
        window[windowPos] = byte
        windowPos += 1
        if windowPos == windowSize { windowPos = 0 }
        output.append(byte)
        outputSinceReset += 1
    }

    /// Intel E8 恢复（帧级，只改输出副本不改窗口——后续匹配仍引用
    /// 译码前字节，与 libmspack/chmlib 一致）。公式按 libmspack：
    /// curpos 为 E8 所在位置（复位间隔内偏移），abs 在 [-curpos, filesize)
    /// 内时 rel = abs>=0 ? abs-curpos : abs+filesize；帧尾 10 字节内不扫。
    private func applyE8(frameStart: Int, frameLength: Int, frameStartSinceReset: Int) {
        guard intelStarted, intelFileSize != 0, framesSinceReset < 32768,
              frameLength > 10 else { return }
        var i = 0
        while i < frameLength - 10 {
            if output[frameStart + i] != 0xE8 {
                i += 1
                continue
            }
            let p = frameStart + i + 1
            let absRaw = UInt32(output[p]) | UInt32(output[p + 1]) << 8
                | UInt32(output[p + 2]) << 16 | UInt32(output[p + 3]) << 24
            let abs = Int64(Int32(bitPattern: absRaw))
            let curpos = Int64(frameStartSinceReset + i)
            let filesize = Int64(intelFileSize)
            if abs >= -curpos, abs < filesize {
                let rel = abs >= 0 ? abs - curpos : abs + filesize
                let relRaw = UInt32(bitPattern: Int32(truncatingIfNeeded: rel))
                output[p] = UInt8(relRaw & 0xFF)
                output[p + 1] = UInt8((relRaw >> 8) & 0xFF)
                output[p + 2] = UInt8((relRaw >> 16) & 0xFF)
                output[p + 3] = UInt8((relRaw >> 24) & 0xFF)
            }
            i += 5
        }
    }
}
