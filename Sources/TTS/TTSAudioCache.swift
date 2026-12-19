import CryptoKit
import Foundation

/// 已合成音频持久缓存（第六波追加，D-32）。
/// 目录选 Application Support/TTSAudio 自管并排除备份：Caches 会被
/// 系统随时清掉，兑现不了「保留 N 天」；Documents 会进用户文件与备份。
/// 缓存键 = 过滤后文本 + 音色 + 语速 + 音调 + 停顿档位哈希，
/// 任一变化自然换键，旧文件靠过期清理回收。
enum TTSAudioCache {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("TTSAudio", isDirectory: true)
    }

    // MARK: - 纯函数（单测覆盖）

    /// engine 指纹进键（D-43）：Azure 与 .nrs 配置、不同配置之间
    /// 同句不串音；默认 "azure" 保持旧调用兼容
    static func key(text: String, voice: String, rate: Double, pitch: Double,
                    pauses: PauseSettings, engine: String = "azure") -> String {
        let pausePart = [pauses.comma, pauses.semicolon, pauses.sentence,
                         pauses.ellipsis, pauses.paragraph, pauses.title]
            .map(String.init).joined(separator: ",")
        let raw = [engine, text, voice,
                   String(format: "%.2f", rate),
                   String(format: "%.2f", pitch),
                   pausePart].joined(separator: "\u{1}")
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func key(text: String, settings: TTSSettings,
                    engineFingerprint: String = "azure") -> String {
        // 韵律指纹进引擎段（D-45）：Manual 的 SSML silence 改变
        // 音频本身，策略/风格/强度变化必须换键防串音
        key(text: text, voice: settings.effectiveVoice,
            rate: settings.rate, pitch: settings.pitch, pauses: settings.pauses,
            engine: engineFingerprint + "|prosody:" + settings.prosody.fingerprint)
    }

    /// 过期判定：最后访问距今超过保留天数即过期（恰好等于保留）；
    /// days <= 0 表示不保留，全部视为过期。
    static func isExpired(lastAccess: Date, now: Date, days: Int) -> Bool {
        guard days > 0 else { return true }
        return now.timeIntervalSince(lastAccess) > Double(days) * 86_400
    }

    // MARK: - 读写

    private static func fileURL(key: String) -> URL {
        directory.appendingPathComponent("\(key).mp3")
    }

    private static func ensureDirectory() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// 命中返回音频并更新最后访问时间（文件修改时间）；days<=0 不读盘。
    static func load(key: String, days: Int, now: Date = Date()) -> Data? {
        guard days > 0 else { return nil }
        let url = fileURL(key: key)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now],
                                               ofItemAtPath: url.path)
        return data
    }

    /// 合成成功后落盘；days<=0 不保留，不写盘。
    static func store(data: Data, key: String, days: Int) {
        guard days > 0, !data.isEmpty else { return }
        ensureDirectory()
        try? data.write(to: fileURL(key: key), options: .atomic)
    }

    // MARK: - 清理与统计

    /// 清掉超过保留天数未访问的缓存（days<=0 清全部）。返回删除数。
    @discardableResult
    static func prune(days: Int, now: Date = Date()) -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return 0 }
        var removed = 0
        for file in files where file.pathExtension == "mp3" {
            let modified = (try? file.resourceValues(
                forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            if isExpired(lastAccess: modified, now: now, days: days) {
                try? fm.removeItem(at: file)
                removed += 1
            }
        }
        return removed
    }

    static func clearAll() {
        prune(days: 0)
    }

    static func stats() -> (count: Int, bytes: Int64) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])
        else { return (0, 0) }
        var count = 0
        var bytes: Int64 = 0
        for file in files where file.pathExtension == "mp3" {
            count += 1
            bytes += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?
                .fileSize ?? 0)
        }
        return (count, bytes)
    }
}
