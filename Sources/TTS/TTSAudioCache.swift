import CryptoKit
import Foundation

/// 已合成音频持久缓存（第六波追加，D-32）。
/// 目录选 Application Support/TTSAudio 自管并排除备份：Caches 会被
/// 系统随时清掉，兑现不了「保留 N 天」；Documents 会进用户文件与备份。
/// 缓存键只含真正进单句音频的字段（第十三波 D-52 收窄，见
/// synthesisFingerprint）；保留天数与容量上限并列回收，
/// 超限按最后访问最久未用淘汰。
enum TTSAudioCache {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("TTSAudio", isDirectory: true)
    }

    // MARK: - 纯函数（单测覆盖）

    /// 单句音频指纹（第十三波 D-52 缓存键收窄）：只含真正
    /// 改变单句音频字节的字段，与 SSMLBuilder.buildSentence
    /// 的实际输出逐项对齐——
    /// Azure：区域（部署可能不同，无法证明跨区音频一致，保留）、
    /// 音色、语速/音调（SSML 按整数百分比取整，键同口径）、
    /// 合法情感风格+强度（非法风格不注入 SSML，键里也不算）、
    /// 有效 silence（Manual 取韵律缩放值、Hybrid/Native 省略、
    /// 自然听书关取逗号/分号/max(句间,省略号)，直接复用
    /// ProsodyController 的判定防两处漂移）。段落/标题停顿、
    /// 韵律段落/对话/章节停顿是播放器句间静音，不进音频，
    /// 不进键；韵律风格/强度只经 silence 值间接进键，切句
    /// 差异已由文本本身区分。
    /// .nrs：合成只吃配置+文本，Azure 的音色/语速/停顿等
    /// 一律不进键；配置指纹本身已收窄（见 NRSConfig）。
    static func synthesisFingerprint(settings: TTSSettings,
                                     engineFingerprint: String) -> String {
        switch settings.engine {
        case .nrs, .offline:
            return engineFingerprint
        case .azure:
            let silence: String
            if let values = ProsodyController.ssmlSilenceValues(
                settings: settings.prosody) {
                silence = values.sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            } else if ProsodyController.omitsSSMLSilence(
                settings: settings.prosody) {
                silence = "none"
            } else {
                let p = settings.pauses
                silence = "comma=\(p.comma),semicolon=\(p.semicolon),"
                    + "sentence=\(max(p.sentence, p.ellipsis))"
            }
            let style = SSMLBuilder.validStyle(settings.azureStyle)
            let stylePart = style.map {
                $0 + ":" + String(
                    format: "%.2f",
                    min(max(settings.azureStyleDegree, 0.01), 2))
            } ?? ""
            return [engineFingerprint, settings.effectiveVoice,
                    String(Int(settings.rate.rounded())),
                    String(Int(settings.pitch.rounded())),
                    String(Int(settings.volume.rounded())),
                    silence, stylePart].joined(separator: "|")
        }
    }

    static func key(text: String, settings: TTSSettings,
                    engineFingerprint: String = "azure") -> String {
        let raw = synthesisFingerprint(
            settings: settings, engineFingerprint: engineFingerprint)
            + "\u{1}" + text
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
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
        // 过期不命中不续命（审计 M5）：超期文件删除后按未缓存合成
        let modified = (try? url.resourceValues(
            forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let modified, isExpired(lastAccess: modified, now: now, days: days) {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now],
                                               ofItemAtPath: url.path)
        return data
    }

    /// 合成成功后落盘；days<=0 不保留，不写盘。
    /// 写后立即按容量上限淘汰（maxMB<=0 不限），保证磁盘
    /// 占用不越上限；单文件本身超上限时最终也会被淘汰
    /// （内存里那份照常播放，只是不落盘保留）。
    static func store(data: Data, key: String, days: Int,
                      maxMB: Int = 0) {
        guard days > 0, !data.isEmpty else { return }
        ensureDirectory()
        try? data.write(to: fileURL(key: key), options: .atomic)
        enforceCapacity(maxMB: maxMB)
    }

    // MARK: - 容量上限（第十三波 D-52，与保留天数并列）

    struct CacheFileInfo: Equatable {
        var name: String
        var bytes: Int64
        var lastAccess: Date
    }

    /// LRU 淘汰规划（纯函数）：总量超上限时按最后访问
    /// 最旧优先淘汰（同刻按文件名定序，结果确定），
    /// 直到总量 <= 上限；maxBytes<=0 不限，返回空。
    static func evictionVictims(files: [CacheFileInfo],
                                maxBytes: Int64) -> [String] {
        guard maxBytes > 0 else { return [] }
        var total = files.reduce(Int64(0)) { $0 + max($1.bytes, 0) }
        guard total > maxBytes else { return [] }
        var victims: [String] = []
        for file in files.sorted(by: {
            ($0.lastAccess, $0.name) < ($1.lastAccess, $1.name)
        }) {
            if total <= maxBytes { break }
            victims.append(file.name)
            total -= max(file.bytes, 0)
        }
        return victims
    }

    /// 按容量上限淘汰最久未用文件，返回删除数。
    @discardableResult
    static func enforceCapacity(maxMB: Int) -> Int {
        guard maxMB > 0 else { return 0 }
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey,
                                         .contentModificationDateKey])
        else { return 0 }
        let infos = files.filter { $0.pathExtension == "mp3" }.map { file in
            CacheFileInfo(
                name: file.lastPathComponent,
                bytes: Int64((try? file.resourceValues(
                    forKeys: [.fileSizeKey]))?.fileSize ?? 0),
                lastAccess: (try? file.resourceValues(
                    forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast)
        }
        let victims = evictionVictims(
            files: infos, maxBytes: Int64(maxMB) * 1_000_000)
        for name in victims {
            try? fm.removeItem(
                at: directory.appendingPathComponent(name))
        }
        return victims.count
    }

    // MARK: - 清理与统计

    /// 清掉超过保留天数未访问的缓存（days<=0 清全部），
    /// 再按容量上限 LRU 淘汰。返回删除数。
    @discardableResult
    static func prune(days: Int, maxMB: Int = 0,
                      now: Date = Date()) -> Int {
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
        return removed + enforceCapacity(maxMB: maxMB)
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
