import CommonCrypto
import Compression
import Foundation

/// .itts 听书配置容器兼容（D-44）。
/// srv 样本 261017.itts 实测结构：WinZip AES 加密 ZIP
/// （method 99），内含单个 configs.json。固定口令未知
/// （常见候选均不对，可能是爱阅记固定口令或导出者自设），
/// 不猜不破解：加密包弹口令输入，用户输对才解，口令只在
/// 内存里用一次，不落盘不进日志。
/// WinZip AES 规格：salt + 2 字节口令校验 + AES-CTR 密文
/// + 10 字节 HMAC-SHA1；PBKDF2-HMAC-SHA1 1000 轮派生
/// 加密/MAC/校验密钥；CTR 计数器小端、从 1 起、nonce 全零。
/// 强度 1/2/3 = AES-128/192/256。传统 ZipCrypto 不支持，
/// 明确报错（D-44 二选一选报错）。

enum ITTSArchiveError: LocalizedError, Equatable {
    case notZip
    case passwordRequired
    case wrongPassword
    case unsupportedEncryption(String)
    case unsupportedCompression(Int)
    case noJSONEntry
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .notZip:
            return "文件不是 zip 容器（.itts 应为 zip 包 configs.json）"
        case .passwordRequired:
            return "此 .itts 已加密，需要输入口令"
        case .wrongPassword:
            return "口令不对，解不开此 .itts，请核对后重试"
        case .unsupportedEncryption(let detail):
            return "不支持的加密方式：\(detail)"
        case .unsupportedCompression(let method):
            return "不支持的压缩方式（method \(method)）"
        case .noJSONEntry:
            return "包内没有 configs.json 或其他 .json 配置"
        case .corrupt(let detail):
            return "文件损坏：\(detail)"
        }
    }
}

enum ITTSArchive {
    static func isZip(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4B, 0x03, 0x04])
            || data.starts(with: [0x50, 0x4B, 0x05, 0x06]) // 空包
    }

    /// 取包内配置 JSON：优先 configs.json，其次任一 .json。
    /// 加密包 password 为 nil/空抛 passwordRequired，错抛 wrongPassword。
    static func extractConfigJSON(data: Data, password: String?) throws -> Data {
        let bytes = [UInt8](data)
        let entries = try centralDirectory(bytes)
        let files = entries.filter { !$0.name.hasSuffix("/") }
        guard let entry = files.first(where: {
                  ($0.name as NSString).lastPathComponent == "configs.json"
              }) ?? files.first(where: { $0.name.lowercased().hasSuffix(".json") })
        else { throw ITTSArchiveError.noJSONEntry }
        let raw = try entryData(bytes, entry: entry)
        let compressed: Data
        if entry.flags & 0x1 != 0 { // 加密位
            guard entry.method == 99 else {
                throw ITTSArchiveError.unsupportedEncryption(
                    "传统 ZipCrypto（method \(entry.method)），只支持 WinZip AES")
            }
            guard let password, !password.isEmpty else {
                throw ITTSArchiveError.passwordRequired
            }
            compressed = try winZipAESDecrypt(raw, entry: entry, password: password)
        } else {
            compressed = raw
        }
        switch entry.actualMethod {
        case 0:
            return compressed
        case 8:
            return try inflateRaw(compressed, expectedSize: entry.uncompressedSize)
        default:
            throw ITTSArchiveError.unsupportedCompression(entry.actualMethod)
        }
    }

    // MARK: - ZIP 中央目录

    struct Entry {
        var name: String
        var flags: UInt16
        var method: UInt16
        /// AES 包的真实压缩方式（extra field 里）；非 AES 同 method
        var actualMethod: Int
        var aesStrength: Int?
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    private static func centralDirectory(_ bytes: [UInt8]) throws -> [Entry] {
        // EOCD 在尾部 22..(22+65535) 字节内，签名 PK\x05\x06
        guard bytes.count >= 22 else { throw ITTSArchiveError.notZip }
        var eocd: Int?
        let floor = max(0, bytes.count - 22 - 0xFFFF)
        var i = bytes.count - 22
        while i >= floor {
            if u32(bytes, i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard let eocd else { throw ITTSArchiveError.notZip }
        let count = Int(u16(bytes, eocd + 10))
        var offset = Int(u32(bytes, eocd + 16))
        var entries: [Entry] = []
        for _ in 0..<count {
            guard offset + 46 <= bytes.count,
                  u32(bytes, offset) == 0x0201_4B50 else {
                throw ITTSArchiveError.corrupt("中央目录条目截断")
            }
            let flags = u16(bytes, offset + 8)
            let method = u16(bytes, offset + 10)
            let compressedSize = Int(u32(bytes, offset + 20))
            let uncompressedSize = Int(u32(bytes, offset + 24))
            let nameLen = Int(u16(bytes, offset + 28))
            let extraLen = Int(u16(bytes, offset + 30))
            let commentLen = Int(u16(bytes, offset + 32))
            let localOffset = Int(u32(bytes, offset + 42))
            let nameStart = offset + 46
            guard nameStart + nameLen + extraLen + commentLen <= bytes.count else {
                throw ITTSArchiveError.corrupt("中央目录条目越界")
            }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)],
                              as: UTF8.self)
            let extra = Array(bytes[(nameStart + nameLen)..<(nameStart + nameLen + extraLen)])
            var actualMethod = Int(method)
            var strength: Int?
            if method == 99, let aes = aesExtraField(extra) {
                strength = aes.strength
                actualMethod = aes.actualMethod
            }
            entries.append(Entry(name: name, flags: flags, method: method,
                                 actualMethod: actualMethod, aesStrength: strength,
                                 compressedSize: compressedSize,
                                 uncompressedSize: uncompressedSize,
                                 localHeaderOffset: localOffset))
            offset = nameStart + nameLen + extraLen + commentLen
        }
        return entries
    }

    /// AES extra field（0x9901）：version(2) vendor"AE"(2) strength(1) actualMethod(2)
    private static func aesExtraField(_ extra: [UInt8])
        -> (strength: Int, actualMethod: Int)? {
        var i = 0
        while i + 4 <= extra.count {
            let id = u16(extra, i)
            let size = Int(u16(extra, i + 2))
            if id == 0x9901, size >= 7, i + 4 + size <= extra.count {
                return (Int(extra[i + 8]), Int(u16(extra, i + 9)))
            }
            i += 4 + size
        }
        return nil
    }

    private static func entryData(_ bytes: [UInt8], entry: Entry) throws -> Data {
        let offset = entry.localHeaderOffset
        guard offset + 30 <= bytes.count, u32(bytes, offset) == 0x0403_4B50 else {
            throw ITTSArchiveError.corrupt("本地文件头损坏（\(entry.name)）")
        }
        let nameLen = Int(u16(bytes, offset + 26))
        let extraLen = Int(u16(bytes, offset + 28))
        let start = offset + 30 + nameLen + extraLen
        guard start + entry.compressedSize <= bytes.count else {
            throw ITTSArchiveError.corrupt("条目数据截断（\(entry.name)）")
        }
        return Data(bytes[start..<(start + entry.compressedSize)])
    }

    // MARK: - WinZip AES 解密

    private static func winZipAESDecrypt(_ raw: Data, entry: Entry,
                                         password: String) throws -> Data {
        guard let strength = entry.aesStrength, (1...3).contains(strength) else {
            throw ITTSArchiveError.corrupt("AES extra field 缺失或强度不合法")
        }
        let saltLen = [8, 12, 16][strength - 1]
        let keyLen = [16, 24, 32][strength - 1]
        // salt + 校验 2 + 密文 + HMAC 10
        guard raw.count >= saltLen + 2 + 10 else {
            throw ITTSArchiveError.corrupt("加密条目过短")
        }
        let salt = raw.prefix(saltLen)
        let verify = raw[saltLen..<(saltLen + 2)]
        let cipher = raw[(saltLen + 2)..<(raw.count - 10)]
        let authCode = raw.suffix(10)

        let derived = pbkdf2SHA1(password: Array(password.utf8), salt: Array(salt),
                                 iterations: 1000, keyLength: 2 * keyLen + 2)
        guard derived.count == 2 * keyLen + 2 else {
            throw ITTSArchiveError.corrupt("密钥派生失败")
        }
        guard Data(derived.suffix(2)) == verify else {
            throw ITTSArchiveError.wrongPassword
        }
        let encKey = Array(derived.prefix(keyLen))
        let macKey = Array(derived[keyLen..<(2 * keyLen)])
        guard hmacSHA1(key: macKey, data: cipher).prefix(10) == authCode else {
            throw ITTSArchiveError.corrupt("HMAC 校验不过，文件已损坏")
        }
        return aesCTR(cipher: cipher, key: encKey)
    }

    private static func pbkdf2SHA1(password: [UInt8], salt: [UInt8],
                                   iterations: Int, keyLength: Int) -> [UInt8] {
        var derived = [UInt8](repeating: 0, count: keyLength)
        let passwordChars = password.map { CChar(bitPattern: $0) }
        let status = passwordChars.withUnsafeBufferPointer { pwd in
            salt.withUnsafeBufferPointer { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwd.baseAddress, password.count,
                    saltPtr.baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    UInt32(iterations),
                    &derived, keyLength)
            }
        }
        return status == kCCSuccess ? derived : []
    }

    private static func hmacSHA1(key: [UInt8], data: Data) -> Data {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1),
                   key, key.count,
                   raw.baseAddress, data.count,
                   &mac)
        }
        return Data(mac)
    }

    /// AES-CTR：计数器 16 字节小端、从 1 起逐块递增，
    /// 计数器块 AES-ECB 加密得密钥流与密文异或。
    private static func aesCTR(cipher: Data, key: [UInt8]) -> Data {
        let blockCount = (cipher.count + 15) / 16
        var counters = Data(count: blockCount * 16)
        for block in 0..<blockCount {
            var value = UInt64(block + 1)
            for byteIndex in 0..<8 {
                counters[block * 16 + byteIndex] = UInt8(value & 0xFF)
                value >>= 8
            }
        }
        var keystream = Data(count: counters.count)
        var moved = 0
        let status = counters.withUnsafeBytes { src in
            keystream.withUnsafeMutableBytes { dst in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        key, key.count, nil,
                        src.baseAddress, counters.count,
                        dst.baseAddress, counters.count,
                        &moved)
            }
        }
        guard status == kCCSuccess, moved == counters.count else { return Data() }
        var plain = Data(count: cipher.count)
        for i in 0..<cipher.count {
            plain[i] = cipher[cipher.startIndex + i] ^ keystream[i]
        }
        return plain
    }

    // MARK: - deflate

    private static func inflateRaw(_ data: Data, expectedSize: Int) throws -> Data {
        var capacity = max(expectedSize, data.count * 4, 65536)
        for _ in 0..<6 {
            var destination = Data(count: capacity)
            let written = destination.withUnsafeMutableBytes { dst -> Int in
                data.withUnsafeBytes { src -> Int in
                    guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                    else { return 0 }
                    return compression_decode_buffer(dstBase, capacity,
                                                     srcBase, data.count,
                                                     nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0, written < capacity {
                let result = destination.prefix(written)
                if expectedSize > 0, result.count != expectedSize {
                    throw ITTSArchiveError.corrupt(
                        "解压大小 \(result.count) 与目录记录 \(expectedSize) 不符")
                }
                return result
            }
            if written == 0 {
                throw ITTSArchiveError.corrupt("deflate 解压失败")
            }
            capacity *= 2
        }
        throw ITTSArchiveError.corrupt("deflate 解压失败（输出过大）")
    }

    // MARK: - 小端读数

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}
