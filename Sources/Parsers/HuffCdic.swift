import Foundation

/// HUFF/CDIC 解码（MOBI compression 17480）：短语字典上的规范 Huffman 码。
///
/// 算法来源（2026-12-19 查公开规格后独立实现，未抄任何实现代码）：
/// - fileformats.org《MOBI File Format — Text records and compression》HUFF/CDIC 节：
///   HUFF 记录两张表、CDIC 记录布局、解码四步（32 位窗口、表1 查首字节、
///   非终止时用表2 mincode 递增码长、短语号 = (maxcode − code) >> (32 − 码长)、
///   剩余位数不足下一码长时停，尾部为填充）。
/// - 同站《Record 0 headers》：huffmanRecordOffset/Count 在记录 0 偏移 112/116。
/// - calibre 派生的公开实现（EBook::Ishmael MobiHuff）交叉核对了细节：
///   dict1 项 len=v&0x1F、term=v&0x80、max=v>>8，展开 maxcode=((max+1)<<(32−len))−1；
///   len==0 或 len≤8 且 term 未置位为损坏；dict2 为 32 对 (min,max)，
///   mincode[i]=min<<(32−i)、maxcode[i]=((max+1)<<(32−i))−1；
///   CDIC 每条 n=min(2^bits, 总短语数−已载入)，偏移相对记录偏移 16，
///   短语头 u16：bit15=字面、bits0-14=长度；非字面短语的字节本身是 Huffman
///   码流，首次使用时递归解码并缓存；终止条件与上同（剩余位 < 码长则停，
///   不输出填充位解出的短语）。
///
/// 防御上限（表与字典都来自文件本身，防损坏/恶意文件撑爆内存）：
/// 短语总数、字典总字节、单短语展开长度、嵌套深度、单记录输出均设上限，
/// 超限抛 ParseError.corrupt 带原因。
final class HuffCdicDecoder {

    private struct Dict1Entry {
        var length: Int      // 1...31
        var terminal: Bool   // 首字节即可定码
        var maxCode: UInt64  // 已展开到 32 位空间
    }

    private struct Phrase {
        var bytes: [UInt8]
        var literal: Bool
    }

    private static let maxPhrases = 1 << 20
    private static let maxDictionaryBytes = 16 << 20
    private static let maxPhraseBytes = 64 << 10
    private static let maxDepth = 32
    private static let maxRecordOutput = 1 << 20

    private let dict1: [Dict1Entry]          // 256 项，按码流下个字节索引
    private let minCode: [UInt64]            // 下标为码长 0...32（0 不用）
    private let maxCode: [UInt64]
    private var phrases: [Phrase] = []
    private var decodedCache: [Int: [UInt8]] = [:]
    private var decodingInProgress: Set<Int> = []

    /// huff 为 HUFF 记录，cdics 为其后的 CDIC 记录（顺序即短语编号顺序）。
    init(huff: [UInt8], cdics: [[UInt8]]) throws {
        // HUFF 头：'HUFF' + headerLength(24) + 表1偏移 + 表2偏移（均大端 u32）
        guard huff.count >= 16,
              Array(huff[0..<4]) == Array("HUFF".utf8) else {
            throw ParseError.corrupt("HUFF/CDIC：HUFF 记录签名不对或过短")
        }
        guard MOBIParser.be32(huff, 4) == 24 else {
            throw ParseError.corrupt("HUFF/CDIC：HUFF 头长度不是 24")
        }
        let table1Offset = Int(MOBIParser.be32(huff, 8))
        let table2Offset = Int(MOBIParser.be32(huff, 12))
        guard table1Offset >= 0, table1Offset + 256 * 4 <= huff.count,
              table2Offset >= 0, table2Offset + 64 * 4 <= huff.count else {
            throw ParseError.corrupt("HUFF/CDIC：HUFF 表偏移越界")
        }

        var dict1: [Dict1Entry] = []
        dict1.reserveCapacity(256)
        for i in 0..<256 {
            let v = MOBIParser.be32(huff, table1Offset + i * 4)
            let length = Int(v & 0x1F)
            let terminal = v & 0x80 != 0
            guard length != 0 else {
                throw ParseError.corrupt("HUFF/CDIC：dict1 第 \(i) 项码长为 0")
            }
            guard length > 8 || terminal else {
                throw ParseError.corrupt("HUFF/CDIC：dict1 第 \(i) 项码长 ≤8 但终止位未置")
            }
            let maxStored = UInt64(v >> 8)
            let expanded = ((maxStored + 1) << (32 - length)) - 1
            dict1.append(Dict1Entry(length: length, terminal: terminal, maxCode: expanded))
        }
        self.dict1 = dict1

        // 表2：32 对 (min, max)，下标即码长 1...32
        var minCode = [UInt64](repeating: 0, count: 33)
        var maxCode = [UInt64](repeating: 0, count: 33)
        for length in 1...32 {
            let base = table2Offset + (length - 1) * 8
            let minStored = UInt64(MOBIParser.be32(huff, base))
            let maxStored = UInt64(MOBIParser.be32(huff, base + 4))
            minCode[length] = minStored << (32 - length)
            maxCode[length] = ((maxStored + 1) << (32 - length)) - 1
        }
        self.minCode = minCode
        self.maxCode = maxCode

        guard !cdics.isEmpty else {
            throw ParseError.corrupt("HUFF/CDIC：没有 CDIC 记录")
        }
        var dictionaryBytes = 0
        for cdic in cdics {
            dictionaryBytes += try loadCDIC(cdic)
            guard dictionaryBytes <= Self.maxDictionaryBytes else {
                throw ParseError.corrupt("HUFF/CDIC：字典总字节超上限")
            }
        }
        guard !phrases.isEmpty else {
            throw ParseError.corrupt("HUFF/CDIC：字典为空")
        }
    }

    /// 载入一条 CDIC 记录，返回其短语字节总数。
    private func loadCDIC(_ cdic: [UInt8]) throws -> Int {
        // CDIC 头：'CDIC' + headerLength(16) + 短语总数 + bits（每条至多 2^bits 个）
        guard cdic.count >= 16,
              Array(cdic[0..<4]) == Array("CDIC".utf8) else {
            throw ParseError.corrupt("HUFF/CDIC：CDIC 记录签名不对或过短")
        }
        guard MOBIParser.be32(cdic, 4) == 16 else {
            throw ParseError.corrupt("HUFF/CDIC：CDIC 头长度不是 16")
        }
        let phraseCount = Int(MOBIParser.be32(cdic, 8))
        let bits = Int(MOBIParser.be32(cdic, 12))
        guard phraseCount > 0, phraseCount <= Self.maxPhrases else {
            throw ParseError.corrupt("HUFF/CDIC：CDIC 短语总数 \(phraseCount) 不合理")
        }
        guard bits >= 0, bits <= 20 else {
            throw ParseError.corrupt("HUFF/CDIC：CDIC bits=\(bits) 不合理")
        }
        let remaining = phraseCount - phrases.count
        guard remaining > 0 else {
            throw ParseError.corrupt("HUFF/CDIC：CDIC 记录多于短语总数所需")
        }
        let n = min(1 << bits, remaining)
        guard 16 + n * 2 <= cdic.count else {
            throw ParseError.corrupt("HUFF/CDIC：CDIC 偏移表越界")
        }
        var totalBytes = 0
        for i in 0..<n {
            let offset = Int(MOBIParser.be16(cdic, 16 + i * 2))
            let pos = 16 + offset
            guard pos + 2 <= cdic.count else {
                throw ParseError.corrupt("HUFF/CDIC：CDIC 短语偏移越界")
            }
            let header = MOBIParser.be16(cdic, pos)
            let length = Int(header & 0x7FFF)
            let literal = header & 0x8000 != 0
            guard pos + 2 + length <= cdic.count else {
                throw ParseError.corrupt("HUFF/CDIC：CDIC 短语数据越界")
            }
            phrases.append(Phrase(bytes: Array(cdic[(pos + 2)..<(pos + 2 + length)]),
                                  literal: literal))
            totalBytes += length + 64 // 每短语计固定开销，防空短语表撑爆
        }
        return totalBytes
    }

    /// 解码一条文本记录（已剥 trailing entries）。失败抛 ParseError.corrupt。
    func decode(_ data: [UInt8]) throws -> [UInt8] {
        try decode(data, depth: 0)
    }

    private func decode(_ data: [UInt8], depth: Int) throws -> [UInt8] {
        guard depth <= Self.maxDepth else {
            throw ParseError.corrupt("HUFF/CDIC：短语嵌套超过 \(Self.maxDepth) 层")
        }
        // 64 位大端窗口：code 为窗口中接下来的 32 位，n 为窗口内已消费位数余量
        // （与 calibre 同款推进方式：n 降到 ≤0 时窗口前移 4 字节、n += 32）。
        let padded = data + [UInt8](repeating: 0, count: 8)
        func window(_ pos: Int) -> UInt64 {
            var value: UInt64 = 0
            for i in 0..<8 { value = value << 8 | UInt64(padded[pos + i]) }
            return value
        }
        var pos = 0
        var x = window(0)
        var n = 32
        var bitsLeft = data.count * 8
        var out: [UInt8] = []
        while true {
            if n <= 0 {
                pos += 4
                x = window(pos)
                n += 32
            }
            let code = UInt32(truncatingIfNeeded: x >> n)
            let entry = dict1[Int(code >> 24)]
            var length = entry.length
            var maxCode = entry.maxCode
            if !entry.terminal {
                while length < 32, UInt64(code) < minCode[length] {
                    length += 1
                }
                guard UInt64(code) >= minCode[length] else {
                    throw ParseError.corrupt("HUFF/CDIC：码流出现无对应码长的编码")
                }
                maxCode = self.maxCode[length]
            }
            // 剩余位数不足下一码长：尾部是填充，停（不输出填充解出的短语）
            if length > bitsLeft { break }
            bitsLeft -= length
            n -= length
            guard maxCode >= UInt64(code) else {
                throw ParseError.corrupt("HUFF/CDIC：码值大于该码长的 maxcode")
            }
            let index = Int((maxCode - UInt64(code)) >> (32 - length))
            guard index < phrases.count else {
                throw ParseError.corrupt("HUFF/CDIC：短语号 \(index) 超出字典（共 \(phrases.count)）")
            }
            out += try phraseBytes(index, depth: depth)
            guard out.count <= Self.maxRecordOutput else {
                throw ParseError.corrupt("HUFF/CDIC：单记录解码输出超上限")
            }
        }
        return out
    }

    /// 取短语明文字节：字面直接用；非字面递归解码其码流并缓存。
    private func phraseBytes(_ index: Int, depth: Int) throws -> [UInt8] {
        if let cached = decodedCache[index] { return cached }
        let phrase = phrases[index]
        if phrase.literal {
            decodedCache[index] = phrase.bytes
            return phrase.bytes
        }
        guard !decodingInProgress.contains(index) else {
            throw ParseError.corrupt("HUFF/CDIC：短语 \(index) 直接或间接引用自身")
        }
        decodingInProgress.insert(index)
        defer { decodingInProgress.remove(index) }
        let decoded = try decode(phrase.bytes, depth: depth + 1)
        guard decoded.count <= Self.maxPhraseBytes else {
            throw ParseError.corrupt("HUFF/CDIC：短语 \(index) 展开超上限")
        }
        decodedCache[index] = decoded
        return decoded
    }
}
