import Foundation

/// 调试日志（D-143）：听书全链面包屑，开发者模式
/// 可开关、可导出。默认关，开关持久化（复现问题
/// 常跨重启，关掉重启就测不到）；开启后逐行落盘
/// Application Support/DebugLogs，杀进程不丢。
/// 只记判别状态：句下标/缓存集合/失败分类/重试
/// 轮次/降级恢复判定/提醒触发/播放推进/中断，
/// 不记正文、书名、密钥、导入配置内容与请求头。
/// 文件封顶轮转，防长期开启涨爆沙盒。
enum DebugLog {
    static let enabledKey = "debugLogEnabled"
    /// 日志文件上限（字节）：超限保留尾部一半
    static let maxFileBytes = 5 * 1024 * 1024
    static let keepTailBytes = 2 * 1024 * 1024

    private static let lock = NSLock()
    private static var sequence = 0
    private static var writesSinceSizeCheck = 0
    private static var cachedEnabled: Bool?

    static var directory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(
            "DebugLogs", isDirectory: true)
    }

    static var fileURL: URL {
        directory.appendingPathComponent(
            "novelreader-debug.log")
    }

    static var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        if let cachedEnabled { return cachedEnabled }
        let value = UserDefaults.standard
            .bool(forKey: enabledKey)
        cachedEnabled = value
        return value
    }

    static func setEnabled(_ enabled: Bool) {
        if enabled {
            lock.lock()
            cachedEnabled = true
            lock.unlock()
            UserDefaults.standard.set(true, forKey: enabledKey)
            log("debug", "enabled", appVersionDetail)
        } else {
            // 先写关日志再关，导出能看到记录边界
            log("debug", "disabled")
            lock.lock()
            cachedEnabled = false
            lock.unlock()
            UserDefaults.standard.set(false, forKey: enabledKey)
        }
    }

    static var appVersionDetail: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"]
            as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "app=\(version)(\(build)) "
            + "ios=\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// 记一条面包屑。detail 用 autoclosure：关日志
    /// 时不拼字符串、不格式化集合，播放热路径零成本。
    static func log(_ category: String, _ event: String,
                    _ detail: @autoclosure () -> String = "") {
        guard isEnabled else { return }
        let text = detail()
        lock.lock()
        defer { lock.unlock() }
        sequence += 1
        let line = formatLine(
            date: Date(), sequence: sequence,
            category: category, event: event, detail: text)
        append(line + "\n")
    }

    static func formatLine(date: Date, sequence: Int,
                           category: String, event: String,
                           detail: String) -> String {
        let stamp = timestampFormatter.string(from: date)
        let clean = sanitize(detail)
        return clean.isEmpty
            ? "\(stamp) #\(sequence) [\(category)] \(event)"
            : "\(stamp) #\(sequence) [\(category)] "
                + "\(event) \(clean)"
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ"
        return formatter
    }()

    /// 单行化并限长：失败文案可能带换行/超长响应，
    /// 不能把一行面包屑撑成多行或整段响应体
    static func sanitize(_ text: String,
                         limit: Int = 400) -> String {
        let flattened = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        guard flattened.count > limit else { return flattened }
        return String(flattened.prefix(limit)) + "…"
    }

    /// 下标集合压成区间串（14-20,22,25-27），
    /// 缓存/失败/合成中集合一眼看洞在哪
    static func ranges(_ indices: some Collection<Int>) -> String {
        let sorted = Set(indices).sorted()
        guard !sorted.isEmpty else { return "-" }
        var parts: [String] = []
        var start = sorted[0]
        var previous = sorted[0]
        for index in sorted.dropFirst() {
            if index == previous + 1 {
                previous = index
            } else {
                parts.append(start == previous
                    ? "\(start)" : "\(start)-\(previous)")
                start = index
                previous = index
            }
        }
        parts.append(start == previous
            ? "\(start)" : "\(start)-\(previous)")
        return parts.joined(separator: ",")
    }

    /// 键/指纹只留前缀相关联，不落完整键
    static func shortKey(_ key: String?) -> String {
        guard let key, !key.isEmpty else { return "-" }
        return String(key.prefix(8))
    }

    // MARK: - 文件

    private static func append(_ text: String) {
        let manager = FileManager.default
        try? manager.createDirectory(
            at: directory, withIntermediateDirectories: true)
        if !manager.fileExists(atPath: fileURL.path) {
            _ = manager.createFile(atPath: fileURL.path,
                               contents: nil)
        }
        guard let handle = try? FileHandle(
            forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
        writesSinceSizeCheck += 1
        if writesSinceSizeCheck >= 200 {
            writesSinceSizeCheck = 0
            rotateIfNeeded()
        }
    }

    /// 超上限保留尾部（最近的面包屑最有用），
    /// 截断点对齐到行首并留轮转标记
    private static func rotateIfNeeded() {
        guard let data = try? Data(contentsOf: fileURL),
              data.count > maxFileBytes else { return }
        var tail = data.suffix(keepTailBytes)
        if let newline = tail.firstIndex(of: 0x0A) {
            tail = tail[tail.index(after: newline)...]
        }
        let marker = Data(
            "--- log rotated, earlier lines dropped ---\n".utf8)
        try? (marker + tail).write(to: fileURL, options: .atomic)
    }

    static var fileSize: Int64 {
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: fileURL.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static var lineCount: Int {
        guard let data = try? Data(contentsOf: fileURL)
        else { return 0 }
        return data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
        sequence = 0
    }

    /// 导出文件：带时间戳名的副本放临时目录，
    /// 头部写版本与导出时刻，正文即日志原文
    static func exportFileURL(now: Date = Date()) -> URL? {
        let body = (try? String(
            contentsOf: fileURL, encoding: .utf8)) ?? ""
        let nameFormatter = DateFormatter()
        nameFormatter.locale = Locale(identifier: "en_US_POSIX")
        nameFormatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "novelreader-debug-"
            + nameFormatter.string(from: now) + ".log"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        let header = "NovelReader debug log\n"
            + appVersionDetail + "\n"
            + "exported="
            + timestampFormatter.string(from: now) + "\n"
            + "lines=\(lineCount) bytes=\(fileSize)\n"
            + "---\n"
        do {
            try (header + body).write(
                to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
