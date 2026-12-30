import CoreText
import ImageIO
import Foundation
import UIKit
import ZIPFoundation

/// 书库与设置持久化（D-08）：JSON 元数据 + Documents/Books/<id>/ 原书与章节缓存。
@MainActor
final class LibraryStore: ObservableObject {
    /// WiFi 传书服务常驻（D-101）：归 store 所有，
    /// 首页启用后离开传书页不关，可继续操作其它，
    /// 手动关/杀进程才止；回调注入见 WiFiTransferView
    let wifiServer = WiFiTransferServer()
    var wifiServerConfigured = false
    @Published var books: [Book] = []
    /// 全局 + 每本书独立阅读设置（第六波 D-26）
    @Published var settingsResolver = ReaderSettingsResolver() { didSet { saveSettings() } }
    @Published var readerPresets: [ReaderPreset] = [] { didSet { saveSettings() } }
    @Published var shelfSettings = ShelfSettings() { didSet { saveSettings() } }
    @Published var customFonts: [CustomFont] = [] { didSet { saveSettings() } }
    @Published var ttsSettings = TTSSettings() { didSet { saveSettings() } }
    @Published var filterRules: [FilterRule] = FilterRule.defaults { didSet { saveSettings() } }
    /// 正文替换规则（D-72）：阅读+朗读生效，与关键词过滤区分
    @Published var replacementRules: [TextReplacementRule] = [] {
        didSet { saveSettings() }
    }
    /// 多音字读音校正规则（D-72）：只作用于合成发音
    @Published var pronunciationRules: [PronunciationRule] = [] {
        didSet { saveSettings() }
    }
    /// 按段跳过合成规则（D-73 内容过滤器）：整段不朗读
    @Published var paragraphSkipRules: [ParagraphSkipRule] = [] {
        didSet { saveSettings() }
    }
    /// App 外观三档（D-41），默认跟随系统
    @Published var appearanceMode: AppearanceMode = .system { didSet { saveSettings() } }
    /// 屏幕方向锁定三档（D-88），默认跟随系统；改档
    /// 当场应用并镜像 UserDefaults 供 delegate 查询
    @Published var orientationLock: OrientationLock = .system {
        didSet {
            saveSettings()
            OrientationLockApplier.apply(orientationLock)
        }
    }
    /// 爱阅记 .nrs 导入的听书配置（D-43）；本体单独存 Application
    /// Support 并排除备份——headers 里可能带 authorization token，
    /// 不进 Documents/settings.json
    @Published var nrsConfigs: [NRSConfig] = [] { didSet { saveNRSConfigs() } }
    /// 书签（第九波 D-46）：按书隔离，随 settings.json 持久化
    @Published var bookmarks: [Bookmark] = [] { didSet { saveSettings() } }
    /// 划线笔记（第十波 D-48）：按书隔离，随 settings.json 持久化
    @Published var notes: [HighlightNote] = [] { didSet { saveSettings() } }
    /// 书架分组（第十二波 D-50），随 settings.json 持久化
    @Published var groups: [BookGroup] = [] { didSet { saveSettings() } }
    /// 每日阅读目标分钟数（第十二波 D-50），默认 30
    @Published var dailyGoalMinutes: Int = DailyGoalLogic.defaultGoalMinutes {
        didSet { saveSettings() }
    }
    /// 每日阅读记录（与每书 readingSeconds 同源双写，保留 90 天）
    @Published var dailyLogs: [DailyReadingLog] = [] { didSet { saveSettings() } }
    /// 已提示达成目标的日期键，同一天只提示一次
    @Published var goalCelebratedDayKey: String? = nil {
        didSet { saveSettings() }
    }
    /// 听书历史（第十三波 D-52）：最近朗读书+章+句，
    /// 同书一条、至多 20 条，随 settings.json 持久化
    @Published var listeningHistory: [ListeningHistoryEntry] = [] {
        didSet { if !suppressHistorySave { saveSettings() } }
    }
    /// 听书历史落盘节流（D-54 合并、D-136 改前沿）：
    /// 旧实现每记一句就取消重排 5 秒尾随任务，停播
    /// 后进程挂起/被杀，尾随那笔永不落盘。改前沿
    /// 节流：距上次落盘 ≥2 秒立即写，间隔内才尾随
    /// 合并；暂停/停止/进后台 flushListeningHistory
    /// 强制刷。删/清历史不抑制、立即落盘。
    private var suppressHistorySave = false
    private var historySaveTask: Task<Void, Never>?
    private var lastHistorySaveAt: Date?
    private var historyDirty = false
    /// 启动时数据文件损坏隔离提示（审计 H3），首页弹窗一次
    @Published var loadWarning: String?
    /// 章节修正状态缓存（D-132）：章节加载时顺带判定
    /// 有效/失效，目录页据此显恢复入口，不重复解码
    /// 原始章。删书/备份恢复时清。
    private var chapterOverrideStates:
        [UUID: ChapterOverrideState] = [:]

    func cachedChapterOverrideState(
        bookID: UUID) -> ChapterOverrideState? {
        chapterOverrideStates[bookID]
    }

    /// 当前选中的 .nrs 配置（engine=.nrs 时）；选中 ID 失效返回 nil
    var selectedNRSConfig: NRSConfig? {
        guard ttsSettings.engine == .nrs, let id = ttsSettings.nrsConfigID else { return nil }
        return nrsConfigs.first { $0.id == id }
    }

    /// 全局阅读设置（兼容旧引用）
    var readerSettings: ReaderSettings {
        get { settingsResolver.global }
        set { settingsResolver.global = newValue }
    }
    func effectiveSettings(bookID: UUID?) -> ReaderSettings {
        settingsResolver.effective(bookID: bookID)
    }
    func setSettings(_ settings: ReaderSettings, bookID: UUID?) {
        settingsResolver.set(settings, bookID: bookID)
    }

    private let fm = FileManager.default
    private var documentsDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var booksDir: URL { documentsDir.appendingPathComponent("Books", isDirectory: true) }
    private var libraryFile: URL { documentsDir.appendingPathComponent("library.json") }
    private var settingsFile: URL { documentsDir.appendingPathComponent("settings.json") }

    /// 设置包：全部字段可选，旧版 settings.json（只有 reader/tts/rules）可解码
    private struct SettingsBundle: Codable {
        var reader: ReaderSettings?
        var resolver: ReaderSettingsResolver?
        var presets: [ReaderPreset]?
        var shelf: ShelfSettings?
        var customFonts: [CustomFont]?
        var tts: TTSSettings?
        var rules: [FilterRule]?
        var appearance: AppearanceMode?
        var orientation: OrientationLock?
        var bookmarks: [Bookmark]?
        var notes: [HighlightNote]?
        var groups: [BookGroup]?
        var dailyGoalMinutes: Int?
        var dailyLogs: [DailyReadingLog]?
        var goalCelebratedDayKey: String?
        var listeningHistory: [ListeningHistoryEntry]?
        var replacementRules: [TextReplacementRule]?
        var pronunciationRules: [PronunciationRule]?
        var paragraphSkipRules: [ParagraphSkipRule]?

        init(reader: ReaderSettings?, resolver: ReaderSettingsResolver?,
             presets: [ReaderPreset]?, shelf: ShelfSettings?,
             customFonts: [CustomFont]?, tts: TTSSettings?,
             rules: [FilterRule]?, appearance: AppearanceMode?,
             orientation: OrientationLock? = nil,
             bookmarks: [Bookmark]?, notes: [HighlightNote]?,
             groups: [BookGroup]?, dailyGoalMinutes: Int?,
             dailyLogs: [DailyReadingLog]?,
             goalCelebratedDayKey: String?,
             listeningHistory: [ListeningHistoryEntry]? = nil,
             replacementRules: [TextReplacementRule]? = nil,
             pronunciationRules: [PronunciationRule]? = nil,
             paragraphSkipRules: [ParagraphSkipRule]? = nil) {
            self.reader = reader; self.resolver = resolver
            self.presets = presets; self.shelf = shelf
            self.customFonts = customFonts; self.tts = tts
            self.rules = rules; self.appearance = appearance
            self.orientation = orientation
            self.bookmarks = bookmarks; self.notes = notes
            self.groups = groups; self.dailyGoalMinutes = dailyGoalMinutes
            self.dailyLogs = dailyLogs
            self.goalCelebratedDayKey = goalCelebratedDayKey
            self.listeningHistory = listeningHistory
            self.replacementRules = replacementRules
            self.pronunciationRules = pronunciationRules
            self.paragraphSkipRules = paragraphSkipRules
        }
        // 容错解码（审计 H3）：单字段坏只丢该字段，不整包回默认
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            reader = c.decodeTolerant(ReaderSettings.self, forKey: .reader)
            resolver = c.decodeTolerant(ReaderSettingsResolver.self, forKey: .resolver)
            presets = c.decodeTolerant([ReaderPreset].self, forKey: .presets)
            shelf = c.decodeTolerant(ShelfSettings.self, forKey: .shelf)
            customFonts = c.decodeTolerant([CustomFont].self, forKey: .customFonts)
            tts = c.decodeTolerant(TTSSettings.self, forKey: .tts)
            rules = c.decodeTolerant([FilterRule].self, forKey: .rules)
            appearance = c.decodeTolerant(AppearanceMode.self, forKey: .appearance)
            orientation = c.decodeTolerant(
                OrientationLock.self, forKey: .orientation)
            bookmarks = c.decodeTolerant([Bookmark].self, forKey: .bookmarks)
            notes = c.decodeTolerant([HighlightNote].self, forKey: .notes)
            groups = c.decodeTolerant([BookGroup].self, forKey: .groups)
            dailyGoalMinutes = c.decodeTolerant(Int.self, forKey: .dailyGoalMinutes)
            dailyLogs = c.decodeTolerant([DailyReadingLog].self, forKey: .dailyLogs)
            goalCelebratedDayKey = c.decodeTolerant(
                String.self, forKey: .goalCelebratedDayKey)
            listeningHistory = c.decodeTolerant(
                [ListeningHistoryEntry].self, forKey: .listeningHistory)
            replacementRules = c.decodeTolerant(
                [TextReplacementRule].self, forKey: .replacementRules)
            pronunciationRules = c.decodeTolerant(
                [PronunciationRule].self, forKey: .pronunciationRules)
            paragraphSkipRules = c.decodeTolerant(
                [ParagraphSkipRule].self, forKey: .paragraphSkipRules)
        }
        private enum CodingKeys: String, CodingKey {
            case reader, resolver, presets, shelf, customFonts, tts
            case rules, appearance, orientation, bookmarks, notes, groups
            case dailyGoalMinutes, dailyLogs, goalCelebratedDayKey
            case listeningHistory, replacementRules, pronunciationRules
            case paragraphSkipRules
        }
    }

    var fontsDir: URL { documentsDir.appendingPathComponent("Fonts", isDirectory: true) }
    var assetsDir: URL { documentsDir.appendingPathComponent("ReaderAssets", isDirectory: true) }

    init() {
        try? fm.createDirectory(at: booksDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        loadLibrary()
        cleanupOrphanBookDirs()
        loadSettings()
        loadNRSConfigs()
        // 启动清理过期已播音频缓存（保留天数见 TTS 设置，D-32）
        TTSAudioCache.prune(days: ttsSettings.audioCacheDays,
                            maxMB: ttsSettings.audioCacheMaxMB)
        registerCustomFonts()
        // 可下载内置字体启动预激活（D-87）：全局/每书/
        // 预设引用的宋楷圆面在首帧前发起 CoreText match，
        // 打开书时已激活，不再首帧回退系统字体闪变；
        // 已可用面 ensureDownloaded 直接返回零开销。
        for name in FontFirstFramePolicy.referencedDownloadNames(
            settingsList: [settingsResolver.global]
                + Array(settingsResolver.perBook.values)
                + readerPresets.map(\.settings)) {
            FontDownloadManager.shared.ensureDownloaded(
                postScriptName: name)
        }
    }

    /// 清单/缓存来源文件名单组件校验（审计 B H-2）：拒路径
    /// 分隔符/.. /隐藏文件，非法返回 nil 调用方跳过删除/读取。
    nonisolated static func safeBasename(_ name: String) -> String? {
        let base = (name as NSString).lastPathComponent
        guard base == name, !base.isEmpty, !base.hasPrefix("."),
              !base.contains("/"), !base.contains("\\") else { return nil }
        return base
    }

    func bookDir(_ book: Book) -> URL {
        booksDir.appendingPathComponent(book.id.uuidString, isDirectory: true)
    }

    /// 启动清孤儿书目录（审计 D-61）：导入确认队列未处理完
    /// 就被杀进程时，解析残目录不在书架里永久占空间。
    /// 只删 UUID 命名且不在书架的目录，非 UUID 目录不动。
    /// 纯判定抽静态函数可单测。
    nonisolated static func orphanBookDirNames(
        dirNames: [String], libraryIDs: Set<UUID>) -> [String] {
        dirNames.filter { name in
            guard let id = UUID(uuidString: name) else { return false }
            return !libraryIDs.contains(id)
        }
    }

    private func cleanupOrphanBookDirs() {
        let names = (try? fm.contentsOfDirectory(
            atPath: booksDir.path)) ?? []
        for name in Self.orphanBookDirNames(
            dirNames: names,
            libraryIDs: Set(books.map(\.id))) {
            try? fm.removeItem(
                at: booksDir.appendingPathComponent(name))
        }
    }

    /// 书库占用：Books 目录递归文件大小（原书+章节缓存+页面图，D-39 设置页展示）
    func libraryDiskBytes() -> Int64 {
        Self.directoryBytes(at: booksDir)
    }

    /// D-148：扫盘纯函数非隔离，设置页后台算不卡主线程；
    /// booksDirectory 只暴露 URL 供后台任务捕获
    var booksDirectory: URL { booksDir }

    nonisolated static func directoryBytes(at dir: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return 0 }
        var bytes: Int64 = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                bytes += Int64(values?.fileSize ?? 0)
            }
        }
        return bytes
    }

    // MARK: 导入

    /// 导入结果：入架的书 + 部分失败汇总（容器内逐本失败时
    /// 已成功的保留，失败原因汇总，不整包回滚）
    struct ImportOutcome {
        var books: [Book] = []
        var failureMessage: String?
    }

    /// 后台准备导入（第十四波 D-53 大书性能）：拷贝+解析+
    /// 章节缓存落盘全在调用方线程（async 入口放 detached），
    /// 不碰 @Published 状态；入架由 commitImported 在主线程做。
    /// 失败抛错且不留残目录；容器部分失败返回已备好的书+
    /// 失败汇总。booksDir 由主线程传入（Documents/Books）。
    nonisolated static func prepareImportBooks(
        from sourceURL: URL, booksDir: URL) throws -> ImportOutcome {
        let fm = FileManager.default
        let ext = sourceURL.pathExtension.lowercased()
        let containerBooks: [ZIPContainerParser.InnerBook]?
        if ext == "zip" {
            containerBooks = try ZIPContainerParser.bookEntries(url: sourceURL)
        } else if ext == "rar" || ext == "cbr" {
            // RAR 包内书与 ZIP 同路逐本导入（D-47 UnRAR 解压）；
            // 无书籍条目时落到单本漫画解析
            containerBooks = try RARParser.bookEntries(url: sourceURL)
        } else {
            containerBooks = nil
        }
        if let inner = containerBooks, !inner.isEmpty {
            var prepared: [Book] = []
            var errors: [String] = []
            for entry in inner {
                // 条目名防御（D-54 审计）：解析器已取基名，
                // 这里再过 safeBasename，非法名不落盘不穿越
                guard let safeName = safeBasename(entry.name) else {
                    errors.append("\(entry.name)：文件名不合法")
                    continue
                }
                let temp = fm.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathComponent(safeName)
                do {
                    try fm.createDirectory(
                        at: temp.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    try entry.data.write(to: temp)
                    prepared.append(try prepareImportBook(
                        from: temp, booksDir: booksDir))
                } catch {
                    errors.append(
                        "\(entry.name)：\(error.localizedDescription)")
                }
                try? fm.removeItem(at: temp.deletingLastPathComponent())
            }
            if prepared.isEmpty, let first = errors.first {
                throw ParseError.corrupt("容器内书籍均导入失败：\(first)")
            }
            return ImportOutcome(
                books: prepared,
                failureMessage: errors.isEmpty ? nil
                    : "已导入 \(prepared.count) 本，失败："
                        + errors.joined(separator: "；"))
        }
        return ImportOutcome(books: [try prepareImportBook(
            from: sourceURL, booksDir: booksDir)])
    }

    /// 准备一本书：拷贝原文件→解析→缓存章节 JSON。
    /// 失败抛 ParseError 并清残目录（UI 明确提示）。
    nonisolated static func prepareImportBook(
        from sourceURL: URL, booksDir: URL) throws -> Book {
        let fm = FileManager.default
        let ext = sourceURL.pathExtension.lowercased()
        guard BookFormat.allImportable.contains(ext) else {
            throw ParseError.unknownFormat(ext)
        }
        let id = UUID()
        let dir = booksDir.appendingPathComponent(
            id.uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileName = "original.\(ext)"
        let dest = dir.appendingPathComponent(fileName)
        do {
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: sourceURL, to: dest)
            // 书名回落源文件名（去扩展名，D-57）：dest 已改名
            // original.<ext>，不传源名则无元数据格式书名全是
            // "original"（TXT/RTF/漫画/DJVU 必现，其余无元数据时现）
            let parsed = try BookParser.parse(
                url: dest, workDir: dir,
                fallbackTitle: sourceURL.deletingPathExtension()
                    .lastPathComponent)
            let cache = try JSONEncoder().encode(parsed.chapters)
            try cache.write(to: dir.appendingPathComponent("chapters.json"))
            var book = Book(
                id: id, title: parsed.title, author: parsed.author,
                format: ext, fileName: fileName,
                totalChapters: parsed.chapters.count,
                totalCharacters: parsed.chapters.reduce(0) {
                    $0 + $1.paragraphs.reduce(0) { $0 + $1.count }
                })
            book.coverSeed = abs(parsed.title.hashValue) % 6
            return book
        } catch {
            try? fm.removeItem(at: dir) // 导入失败不留残目录
            throw error
        }
    }

    /// 主线程入架：新书插书架头并落盘一次
    private func commitImported(_ prepared: [Book]) {
        guard !prepared.isEmpty else { return }
        books.insert(contentsOf: prepared.reversed(), at: 0)
        saveLibrary()
    }

    /// 导入确认入架（D-58）：解析已备好、用户在编辑页确认后
    /// 才入架；编辑后的书名/作者/分组已写进 book，封面图
    /// 先校验可读再入架，避免入架后才报封面失败。
    func commitPrepared(_ book: Book, coverData: Data? = nil) throws {
        // 封面先写盘再入架（审计 D-61）：旧顺序入架后写封面
        // 失败抛错，调用方 catch discardPrepared 会删掉已入架
        // 书的目录，书架留一本打不开的书。
        var prepared = book
        if let coverData {
            guard let jpeg = Self.downscaledJPEG(
                data: coverData,
                maxDimension: CoverImageSizing.maxDimension)
            else { throw AssetError.imageUnreadable }
            let fileName = "custom-cover.jpg"
            try jpeg.write(
                to: bookDir(book).appendingPathComponent(fileName),
                options: .atomic)
            prepared.customCoverFileName = fileName
            coverImageCache.removeValue(forKey: book.id)
        }
        commitImported([prepared])
    }

    /// 放弃待确认导入（跳过/取消全部，D-58）：清解析残目录，
    /// 不入架。已入架的书不在此列，不受影响。
    func discardPrepared(_ prepared: [Book]) {
        for book in prepared
        where !books.contains(where: { $0.id == book.id }) {
            // 已入架的书绝不删目录（审计 D-61 防御）
            try? fm.removeItem(at: bookDir(book))
        }
    }

    /// 导入入口（同步，WiFi 传书等已在后台/小文件路径用）：
    /// ZIP/RAR 容器内含多本书时逐本导入（D-15/D-47），其余单本。
    /// 部分失败时已入架保留、汇总错误抛出（旧语义不变）。
    @discardableResult
    func importBooks(from sourceURL: URL) throws -> [Book] {
        let outcome = try Self.prepareImportBooks(
            from: sourceURL, booksDir: booksDir)
        commitImported(outcome.books)
        if let failure = outcome.failureMessage {
            throw ParseError.corrupt(failure)
        }
        return outcome.books
    }

    /// 导入一本书（同步兼容入口）
    @discardableResult
    func importBook(from sourceURL: URL) throws -> Book {
        let book = try Self.prepareImportBook(
            from: sourceURL, booksDir: booksDir)
        commitImported([book])
        return book
    }

    /// 异步批量解析待确认（D-58 导入确认步）：逐文件后台
    /// 拷贝/解析，备好的书不入架，交调用方弹编辑页确认后
    /// commitPrepared 入架、跳过/取消 discardPrepared 清残。
    /// progress 主线程回调阶段文案；安全作用域由调用方在
    /// await 期间持有。取消：已备好的全部放弃清残（尚未
    /// 入架，无「已入架保留」问题），后续文件不再解析；
    /// 单文件解析内无取消点，不假装能中断解析本身。
    struct PreparedImport {
        var books: [Book] = []
        var errors: [String] = []
    }

    func prepareBooksAsync(
        from urls: [URL],
        progress: @escaping @MainActor (String) -> Void
    ) async -> PreparedImport {
        var result = PreparedImport()
        let dir = booksDir
        for (index, url) in urls.enumerated() {
            if Task.isCancelled {
                discardPrepared(result.books)
                result.books = []
                result.errors.append("已取消导入")
                break
            }
            let size = (try? url.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let sizeText = size > 0
                ? "（" + ByteCountFormatter.string(
                    fromByteCount: Int64(size), countStyle: .file) + "）"
                : ""
            progress("正在导入 \(index + 1)/\(urls.count)："
                + "\(url.lastPathComponent)\(sizeText)，解析中…")
            do {
                let outcome = try await Task.detached(
                    priority: .userInitiated) {
                    try Self.prepareImportBooks(from: url, booksDir: dir)
                }.value
                if Task.isCancelled {
                    discardPrepared(result.books + outcome.books)
                    result.books = []
                    result.errors.append("已取消导入")
                    break
                }
                result.books.append(contentsOf: outcome.books)
                if let failure = outcome.failureMessage {
                    result.errors.append(
                        "\(url.lastPathComponent)：\(failure)")
                }
            } catch {
                result.errors.append(
                    "\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return result
    }

    /// 异步批量导入直接入架（WiFi 传书用，浏览器端无编辑
    /// 确认步）：解析备好即入架，返回逐文件错误汇总。
    func importBooksAsync(
        from urls: [URL],
        progress: @escaping @MainActor (String) -> Void
    ) async -> [String] {
        let prepared = await prepareBooksAsync(
            from: urls, progress: progress)
        commitImported(prepared.books)
        return prepared.errors
    }

    func delete(_ book: Book) {
        deleteBooks(ids: [book.id])
    }

    /// 批量删除（第十三波 D-52 书架多选）：书签/笔记/听书
    /// 历史/每书设置/封面缓存/书目录连带清理，只落盘一次。
    func deleteBooks(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let targets = books.filter { ids.contains($0.id) }
        books.removeAll { ids.contains($0.id) }
        bookmarks.removeAll { ids.contains($0.bookID) }
        notes.removeAll { ids.contains($0.bookID) }
        listeningHistory = ListeningHistoryLogic.removing(
            bookIDs: ids, from: listeningHistory)
        // 本书作用域的替换/读音规则随书删，全文规则保留
        replacementRules.removeAll {
            $0.scope == .book && $0.bookID.map(ids.contains) == true }
        pronunciationRules.removeAll {
            $0.scope == .book && $0.bookID.map(ids.contains) == true }
        paragraphSkipRules.removeAll {
            $0.scope == .book && $0.bookID.map(ids.contains) == true }
        // 整章预下载连带删除（D-131）：释放钉住音频，
        // 不留无书孤儿记录占盘
        ChapterDownloadManager.shared.deleteBooks(ids: ids)
        for id in ids { chapterOverrideStates[id] = nil }
        for book in targets {
            settingsResolver.perBook.removeValue(
                forKey: book.id.uuidString)
            settingsResolver.perBookEnabled.remove(book.id.uuidString)
            coverImageCache.removeValue(forKey: book.id)
            try? fm.removeItem(at: bookDir(book))
        }
        saveLibrary()
    }

    /// 批量移入分组（第十三波 D-52）：groupID=nil 回未分组，
    /// 只落盘一次；不存在的 ID 忽略。
    func moveBooks(ids: Set<UUID>, toGroup groupID: UUID?) {
        // 目标分组已被删（菜单打开期间）则整批不动，
        // 不留悬空 groupID（D-54 审计）
        guard !ids.isEmpty,
              groupID == nil || groups.contains(where: { $0.id == groupID })
        else { return }
        for i in books.indices where ids.contains(books[i].id) {
            books[i].groupID = groupID
        }
        saveLibrary()
    }

    // MARK: 听书历史（第十三波 D-52）

    /// 记录最近朗读位置：同书去重保留最新、至多 20 条。
    /// ReaderView 在句下标变化时调用（试听不记，见调用方）。
    func recordListening(book: Book, chapterIndex: Int,
                         chapterTitle: String, sentenceIndex: Int,
                         sentenceExcerpt: String,
                         paragraphIndex: Int? = nil) {
        guard let current = books.first(where: { $0.id == book.id }),
              chapterIndex >= 0, sentenceIndex >= 0,
              chapterIndex < max(current.totalChapters, 1)
        else { return }
        suppressHistorySave = true
        listeningHistory = ListeningHistoryLogic.upsert(
            ListeningHistoryEntry(
                bookID: book.id, bookTitle: book.title,
                chapterIndex: chapterIndex, chapterTitle: chapterTitle,
                sentenceIndex: sentenceIndex,
                paragraphIndex: paragraphIndex,
                sentenceExcerpt: String(sentenceExcerpt.prefix(40)),
                updatedAt: Date()),
            into: listeningHistory)
        suppressHistorySave = false
        historyDirty = true
        if ListeningPositionPolicy.shouldSaveNow(
            lastSaveAt: lastHistorySaveAt, now: Date()) {
            flushListeningHistory()
        } else if historySaveTask == nil {
            historySaveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                self?.historySaveTask = nil
                self?.flushListeningHistory()
            }
        }
    }

    /// 强制刷听书历史落盘（D-136）：暂停/停止/失败/
    /// 进后台调用，停播后被杀也不丢当前位置。
    func flushListeningHistory() {
        historySaveTask?.cancel()
        historySaveTask = nil
        guard historyDirty else { return }
        historyDirty = false
        lastHistorySaveAt = Date()
        saveSettings()
    }

    func removeListeningHistory(bookID: UUID) {
        listeningHistory = ListeningHistoryLogic.removing(
            bookIDs: [bookID], from: listeningHistory)
    }

    func clearListeningHistory() {
        listeningHistory = []
    }

    /// 历史对应的现存书（删书已连带清，这里再兜底过滤）
    func book(forHistory entry: ListeningHistoryEntry) -> Book? {
        books.first { $0.id == entry.bookID }
    }

    // MARK: 章节与进度

    /// 后台加载章节（第十四波 D-53）：大书 chapters.json
    /// 解码/重解析不占主线程，阅读页先出「正在打开」。
    /// 返回已套章节修正（D-132）的章节，修正状态入缓存。
    func chaptersAsync(for book: Book) async -> [Chapter] {
        let dir = bookDir(book)
        let loaded = await Task.detached(priority: .userInitiated) {
            Self.loadChaptersWithState(book: book, bookDir: dir)
        }.value
        chapterOverrideStates[book.id] = loaded.state
        return loaded.chapters
    }

    /// 原始解析章节（自动分章）：chapters.json 缓存，
    /// 丢失时从原文件重解析回填。修正层不改它。
    nonisolated static func loadBaseChapters(
        book: Book, bookDir: URL) -> [Chapter] {
        let cache = bookDir.appendingPathComponent("chapters.json")
        if let data = try? Data(contentsOf: cache),
           let chapters = try? JSONDecoder().decode(
               [Chapter].self, from: data) {
            return chapters
        }
        guard let safeName = safeBasename(book.fileName) else { return [] }
        let original = bookDir.appendingPathComponent(safeName)
        if let parsed = try? BookParser.parse(
            url: original, workDir: bookDir,
            fallbackTitle: book.title) {
            if let data = try? JSONEncoder().encode(parsed.chapters) {
                try? data.write(to: cache)
            }
            return parsed.chapters
        }
        return []
    }

    /// 读修正文件并校验：无文件 / 有效 / 已失效
    /// （与原始章对不上，含文件损坏）三态。
    nonisolated static func chapterOverrideState(
        bookDir: URL, base: [Chapter]) -> ChapterOverrideState {
        let file = bookDir.appendingPathComponent(
            ChapterOverride.fileName)
        guard FileManager.default.fileExists(
            atPath: file.path) else { return .none }
        guard let data = try? Data(contentsOf: file),
              let override = try? JSONDecoder().decode(
                  ChapterOverride.self, from: data),
              override.isValid(for: base)
        else {
            return ChapterOverrideState(
                override: nil, hasFile: true)
        }
        return ChapterOverrideState(
            override: override, hasFile: true)
    }

    /// 章节加载统一入口：原始章 + 有效修正套用；
    /// 修正失效回自动分章（状态里明示，目录页提示）。
    /// 阅读/搜索/听书/下载全走修正后章节，下标一致。
    nonisolated static func loadChaptersWithState(
        book: Book, bookDir: URL)
        -> (chapters: [Chapter], state: ChapterOverrideState) {
        let base = loadBaseChapters(book: book, bookDir: bookDir)
        let state = chapterOverrideState(
            bookDir: bookDir, base: base)
        if let override = state.override,
           let corrected = override.applying(to: base) {
            return (corrected, state)
        }
        return (base, state)
    }

    nonisolated static func loadChapters(book: Book,
                                         bookDir: URL) -> [Chapter] {
        loadChaptersWithState(book: book, bookDir: bookDir).chapters
    }

    func chapters(for book: Book) -> [Chapter] {
        let loaded = Self.loadChaptersWithState(
            book: book, bookDir: bookDir(book))
        chapterOverrideStates[book.id] = loaded.state
        return loaded.chapters
    }

    // MARK: 章节目录人工修正（D-132）

    enum ChapterEditError: LocalizedError {
        case bookNotFound
        case noChapters
        case invalid(String)
        case downloadsActive
        case writeFailed(String)
        var errorDescription: String? {
            switch self {
            case .bookNotFound: return "这本书已不在书架"
            case .noChapters: return "章节尚未加载完成"
            case .invalid(let message): return message
            case .downloadsActive:
                return "本书有章节正在下载/排队，先在目录取消下载再拆分/合并/恢复"
            case .writeFailed(let message):
                return "修正保存失败：\(message)"
            }
        }
    }

    struct ChapterEditOutcome {
        var chapters: [Chapter]
        /// 当前阅读位置映射后的章/段/切块（跟随修正）
        var chapterIndex: Int
        var paragraphIndex: Int
        var paragraphChunk: Int
        var state: ChapterOverrideState
        /// 操作前修正快照（撤销用；nil=操作前无修正）
        var previousOverride: ChapterOverride?
    }

    /// 章数对账：修正失效回自动分章、备份覆盖等使
    /// 实际章数与 Book.totalChapters 不符时修正之，
    /// 当前章夹取、进度按新总数重算。
    func reconcileChapterCount(bookID: UUID, count: Int) {
        guard count > 0,
              let i = books.firstIndex(where: { $0.id == bookID }),
              books[i].totalChapters != count else { return }
        books[i].totalChapters = count
        books[i].currentChapter = min(
            max(books[i].currentChapter, 0), count - 1)
        books[i].progress = Double(books[i].currentChapter + 1)
            / Double(count)
        saveLibrary()
    }

    /// 执行一次目录修正：写/删修正文件（原始缓存不动），
    /// 并按原始段身份重映射全部章节下标引用——
    /// 阅读进度（传入的当前活位置）、书签、笔记、
    /// 听书历史（章/段精确，波及章句下标回章首）、
    /// 下载记录（内容未变章移下标+改名，波及章删
    /// 记录需重下）。任一步校验失败整操作不落盘。
    func applyChapterEdit(
        bookID: UUID, operation: ChapterEditOperation,
        currentChapter: Int, currentParagraph: Int,
        currentChunk: Int = 0) throws -> ChapterEditOutcome {
        guard let bookIndex = books.firstIndex(
            where: { $0.id == bookID }) else {
            throw ChapterEditError.bookNotFound
        }
        let book = books[bookIndex]
        let dir = bookDir(book)
        let base = Self.loadBaseChapters(book: book, bookDir: dir)
        guard !base.isEmpty else {
            throw ChapterEditError.noChapters
        }
        let state = Self.chapterOverrideState(
            bookDir: dir, base: base)
        let identity = ChapterOverride.identity(base: base)
        let oldEffective = state.override ?? identity
        guard let oldChapters = oldEffective.applying(to: base)
        else { throw ChapterEditError.noChapters }

        if operation.isStructural,
           ChapterDownloadManager.shared.records.values.contains(
               where: { $0.bookID == bookID
                   && ($0.state == .queued
                       || $0.state == .downloading) }) {
            throw ChapterEditError.downloadsActive
        }

        // 计算新修正（nil=无修正/自动分章）
        var newOverride: ChapterOverride?
        switch operation {
        case .rename(let index, let title):
            guard oldChapters.indices.contains(index) else {
                throw ChapterEditError.invalid("章节不存在")
            }
            guard !title.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
            else {
                throw ChapterEditError.invalid("章节名不能为空")
            }
            newOverride = oldEffective.renamed(
                chapter: index, title: title)
        case .mergeWithNext(let index):
            guard oldChapters.indices.contains(index) else {
                throw ChapterEditError.invalid("章节不存在")
            }
            guard oldChapters.indices.contains(index + 1) else {
                throw ChapterEditError.invalid(
                    "已是最后一章，没有下一章可合并")
            }
            guard oldChapters[index].imageNames.isEmpty,
                  oldChapters[index + 1].imageNames.isEmpty
            else {
                throw ChapterEditError.invalid(
                    "图片章不支持合并（页面图无法拼章），可改名")
            }
            newOverride = oldEffective.mergedWithNext(
                chapter: index)
        case .split(let index, let atParagraph, let newTitle):
            guard oldChapters.indices.contains(index) else {
                throw ChapterEditError.invalid("章节不存在")
            }
            guard oldChapters[index].imageNames.isEmpty else {
                throw ChapterEditError.invalid(
                    "图片章不支持拆分（页面图无法分章），可改名")
            }
            guard atParagraph >= 1,
                  atParagraph
                    < oldChapters[index].paragraphs.count
            else {
                throw ChapterEditError.invalid(
                    "拆分位置须在本章中间段落之前，两半都不能为空")
            }
            newOverride = oldEffective.split(
                chapter: index, atParagraph: atParagraph,
                newTitle: newTitle)
        case .restoreOriginal:
            guard state.hasFile else {
                throw ChapterEditError.invalid(
                    "当前已是自动分章，无修正可恢复")
            }
            newOverride = nil
        case .replace(let snapshot):
            if let snapshot, !snapshot.isValid(for: base) {
                throw ChapterEditError.invalid(
                    "撤销快照与当前原书对不上，已取消撤销")
            }
            newOverride = snapshot
        }
        guard operation == .restoreOriginal
                || operation == .replace(nil)
                || newOverride != nil
        else {
            throw ChapterEditError.invalid("修正操作不合法")
        }
        // 修正恰好回到原始形态（改回原名/拆后并回等）：
        // 删文件回自动分章，不留等价修正冒充人工修正
        if let candidate = newOverride,
           candidate.entries == identity.entries {
            newOverride = nil
        }
        let newEffective = newOverride ?? identity
        guard let newChapters = newEffective.applying(to: base)
        else {
            throw ChapterEditError.invalid("修正与原书对不上")
        }

        // 先落盘修正文件，失败整操作中止、引用不动
        let file = dir.appendingPathComponent(
            ChapterOverride.fileName)
        do {
            if let newOverride {
                try JSONEncoder().encode(newOverride)
                    .write(to: file, options: .atomic)
            } else if fm.fileExists(atPath: file.path) {
                try fm.removeItem(at: file)
            }
        } catch {
            throw ChapterEditError.writeFailed(
                error.localizedDescription)
        }

        // 当前阅读位置跟随（段身份不变，切块保留）
        let mappedCurrent = ChapterOverride.remap(
            chapter: min(max(currentChapter, 0),
                         oldChapters.count - 1),
            paragraph: currentParagraph,
            from: oldEffective, to: newEffective)
            ?? (chapter: 0, paragraph: 0)

        // 书元数据：总章数/进度章/段按新形态
        books[bookIndex].totalChapters = newChapters.count
        books[bookIndex].currentChapter = mappedCurrent.chapter
        books[bookIndex].currentParagraph = mappedCurrent.paragraph
        books[bookIndex].currentParagraphChunk
            = max(currentChunk, 0)
        books[bookIndex].progress
            = Double(mappedCurrent.chapter + 1)
                / Double(max(newChapters.count, 1))
        saveLibrary()

        // 书签/笔记：整表本地改后一次赋值（didSet 只存一次）
        var newBookmarks = bookmarks
        var bookmarksChanged = false
        for i in newBookmarks.indices
        where newBookmarks[i].bookID == bookID {
            if let mapped = ChapterOverride.remap(
                chapter: newBookmarks[i].chapterIndex,
                paragraph: newBookmarks[i].paragraphIndex,
                from: oldEffective, to: newEffective) {
                newBookmarks[i].chapterIndex = mapped.chapter
                newBookmarks[i].paragraphIndex = mapped.paragraph
                newBookmarks[i].chapterTitle
                    = newChapters[mapped.chapter].title
                bookmarksChanged = true
            }
        }
        if bookmarksChanged { bookmarks = newBookmarks }
        var newNotes = notes
        var notesChanged = false
        for i in newNotes.indices
        where newNotes[i].bookID == bookID {
            if let mapped = ChapterOverride.remap(
                chapter: newNotes[i].chapterIndex,
                paragraph: newNotes[i].paragraphIndex,
                from: oldEffective, to: newEffective) {
                newNotes[i].chapterIndex = mapped.chapter
                newNotes[i].paragraphIndex = mapped.paragraph
                newNotes[i].chapterTitle
                    = newChapters[mapped.chapter].title
                notesChanged = true
            }
        }
        if notesChanged { notes = newNotes }

        // 听书历史：章/段精确跟随；波及章句序已变，
        // 句下标回章首、摘录清掉不冒充原句（界面明示）
        var newHistory = listeningHistory
        var historyChanged = false
        for i in newHistory.indices
        where newHistory[i].bookID == bookID {
            let oldChapter = newHistory[i].chapterIndex
            if let mapped = ChapterOverride.remap(
                chapter: oldChapter,
                paragraph: newHistory[i].paragraphIndex ?? 0,
                from: oldEffective, to: newEffective) {
                newHistory[i].chapterIndex = mapped.chapter
                newHistory[i].chapterTitle
                    = newChapters[mapped.chapter].title
                if newHistory[i].paragraphIndex != nil {
                    newHistory[i].paragraphIndex = mapped.paragraph
                }
                if !ChapterOverride.listeningSentenceKept(
                    oldChapter: oldChapter,
                    newChapter: mapped.chapter,
                    from: oldEffective, to: newEffective) {
                    newHistory[i].sentenceIndex = 0
                    newHistory[i].sentenceExcerpt = ""
                }
                historyChanged = true
            }
        }
        if historyChanged { listeningHistory = newHistory }

        // 下载记录：内容未变章移下标/更新章名，
        // 波及章删记录释放钉住（重下才算已下载）
        ChapterDownloadManager.shared.remapChapters(
            bookID: bookID,
            mapping: ChapterOverride.downloadMapping(
                from: oldEffective, to: newEffective),
            titles: Dictionary(
                uniqueKeysWithValues: newChapters.map {
                    ($0.index, $0.title)
                }))

        let newState = ChapterOverrideState(
            override: newOverride,
            hasFile: newOverride != nil)
        chapterOverrideStates[bookID] = newState
        return ChapterEditOutcome(
            chapters: newChapters,
            chapterIndex: mappedCurrent.chapter,
            paragraphIndex: mappedCurrent.paragraph,
            paragraphChunk: max(currentChunk, 0),
            state: newState,
            previousOverride: state.override)
    }

    /// 阅读位置落盘（D-96）：章+段+切块一起记，
    /// 打开书籍定位到上次读到的位置
    func updateProgress(bookID: UUID, chapter: Int,
                        paragraph: Int = 0, chunk: Int = 0) {
        guard let i = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[i].currentChapter = chapter
        books[i].currentParagraph = max(paragraph, 0)
        books[i].currentParagraphChunk = max(chunk, 0)
        books[i].lastReadAt = Date()
        let total = max(books[i].totalChapters, 1)
        books[i].progress = Double(chapter + 1) / Double(total)
        saveLibrary()
    }

    var continueReading: Book? {
        books.filter { $0.lastReadAt != nil && $0.progress < 1 }
            .max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
            ?? books.first
    }

    var totalChapterCount: Int { books.reduce(0) { $0 + $1.totalChapters } }
    /// 阅读统计汇总（第九波 D-46，首页/设置真实数）
    var totalReadingSeconds: Double { books.reduce(0) { $0 + $1.readingSeconds } }
    var totalReadCharacters: Int { books.reduce(0) { $0 + $1.readCharacters } }
    var totalBookCharacters: Int { books.reduce(0) { $0 + $1.totalCharacters } }
    var mostRecentlyRead: Book? {
        books.filter { $0.lastReadAt != nil }
            .max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
    }

    // MARK: 书签与阅读统计（第九波 D-46）

    func bookmarks(for bookID: UUID) -> [Bookmark] {
        bookmarks.filter { $0.bookID == bookID }
            .sorted { ($0.chapterIndex, $0.paragraphIndex, $0.createdAt)
                < ($1.chapterIndex, $1.paragraphIndex, $1.createdAt) }
    }

    func hasBookmark(bookID: UUID, chapterIndex: Int, paragraphIndex: Int) -> Bool {
        bookmarks.contains { $0.bookID == bookID
            && $0.chapterIndex == chapterIndex
            && $0.paragraphIndex == paragraphIndex }
    }

    /// 同章同段已有则删（顶栏书签按钮切换语义），否则新增。
    /// 返回操作后是否存在书签。
    @discardableResult
    func toggleBookmark(bookID: UUID, chapter: Chapter, paragraphIndex: Int) -> Bool {
        if hasBookmark(bookID: bookID, chapterIndex: chapter.index,
                       paragraphIndex: paragraphIndex) {
            bookmarks.removeAll { $0.bookID == bookID
                && $0.chapterIndex == chapter.index
                && $0.paragraphIndex == paragraphIndex }
            return false
        }
        bookmarks.append(Bookmark.make(bookID: bookID, chapter: chapter,
                                       paragraphIndex: paragraphIndex))
        return true
    }

    func deleteBookmark(id: UUID) {
        bookmarks.removeAll { $0.id == id }
    }

    /// 阅读时长增量落盘（ReaderView 防挂机累计后批量调用）。
    func addReadingSeconds(bookID: UUID, seconds: Double) {
        guard seconds > 0, let i = books.firstIndex(where: { $0.id == bookID })
        else { return }
        books[i].readingSeconds += seconds
        books[i].lastReadAt = Date()
        // 每日目标联动：同一增量记入今日记录（D-50）
        dailyLogs = DailyGoalLogic.adding(seconds: seconds, to: dailyLogs,
                                          at: Date())
        saveLibrary()
    }

    // MARK: 书架分组 / 封面 / 每日目标（第十二波 D-50）

    enum GroupError: LocalizedError {
        case emptyName, duplicateName
        var errorDescription: String? {
            switch self {
            case .emptyName: return "分组名不能为空"
            case .duplicateName: return "已有同名分组"
            }
        }
    }

    @discardableResult
    func createGroup(name rawName: String) throws -> BookGroup {
        guard let name = BookGroupLogic.normalizedName(rawName) else {
            throw GroupError.emptyName
        }
        guard !BookGroupLogic.isDuplicate(name: name, in: groups) else {
            throw GroupError.duplicateName
        }
        let group = BookGroup(name: name)
        groups.append(group)
        return group
    }

    /// 编辑书籍信息（D-58，合并 D-57 长按改书名）：书名
    /// 去空白后非空才保存，作者可空，分组须存在或未分组；
    /// 任一不合法整笔拒绝不落盘。封面走 set/removeCustomCover。
    @discardableResult
    func updateBookInfo(bookID: UUID, title rawTitle: String,
                        author rawAuthor: String,
                        groupID: UUID?) -> Bool {
        guard let title = BookInfoEditLogic.normalizedTitle(rawTitle),
              groupID == nil
                || groups.contains(where: { $0.id == groupID }),
              let i = books.firstIndex(where: { $0.id == bookID })
        else { return false }
        books[i].title = title
        books[i].author = BookInfoEditLogic.normalizedAuthor(rawAuthor)
        books[i].groupID = groupID
        saveLibrary()
        return true
    }

    func renameGroup(id: UUID, name rawName: String) throws {
        guard let name = BookGroupLogic.normalizedName(rawName) else {
            throw GroupError.emptyName
        }
        guard !BookGroupLogic.isDuplicate(name: name, in: groups,
                                          excluding: id) else {
            throw GroupError.duplicateName
        }
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].name = name
    }

    /// 删分组不删书：组内书回未分组。
    func deleteGroup(id: UUID) {
        groups.removeAll { $0.id == id }
        for i in books.indices where books[i].groupID == id {
            books[i].groupID = nil
        }
        saveLibrary()
    }

    func moveBook(bookID: UUID, toGroup groupID: UUID?) {
        guard groupID == nil
                || groups.contains(where: { $0.id == groupID }),
              let i = books.firstIndex(where: { $0.id == bookID })
        else { return }
        books[i].groupID = groupID
        saveLibrary()
    }

    func bookCount(inGroup groupID: UUID?) -> Int {
        BookGroupLogic.books(in: groupID, from: books, groups: groups).count
    }

    /// 图片按最长边上限等比缩小后转 JPEG（第十三波 D-52）：
    /// 原图直存会让一张手机照片封面占数 MB、内存缓存抱
    /// 全尺寸图；已在上限内不放大、不重采样。
    nonisolated static func downscaledJPEG(data: Data,
                               maxDimension: CGFloat) -> Data? {
        // ImageIO 限尺寸解码（第十五波 D-54 审计：旧实现
        // 先 UIImage(data:) 全尺寸解码再缩小，大照片
        // 内存峰值仍在，限尺寸只省了落盘体积）
        guard let source = CGImageSourceCreateWithData(
            data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
            .jpegData(compressionQuality: 0.85)
    }

    /// 限尺寸解码图片文件（旧备份/旧版本存的大图读时不
    /// 全尺寸进内存）：ImageIO 缩略图路径，最长边封顶。
    nonisolated static func downsampledImage(at url: URL,
                                 maxDimension: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// 自定义封面落盘 Books/<id>/custom-cover.jpg（随书目录
    /// 备份/删除），落盘前限尺寸（D-52）。
    func setCustomCover(bookID: UUID, imageData: Data) throws {
        guard let i = books.firstIndex(where: { $0.id == bookID }) else { return }
        guard let jpeg = Self.downscaledJPEG(
            data: imageData,
            maxDimension: CoverImageSizing.maxDimension) else {
            throw AssetError.imageUnreadable
        }
        let fileName = "custom-cover.jpg"
        try jpeg.write(to: bookDir(books[i]).appendingPathComponent(fileName),
                       options: .atomic)
        books[i].customCoverFileName = fileName
        coverImageCache.removeValue(forKey: bookID)
        saveLibrary()
    }

    func removeCustomCover(bookID: UUID) {
        guard let i = books.firstIndex(where: { $0.id == bookID }),
              let fileName = books[i].customCoverFileName else { return }
        if let safe = Self.safeBasename(fileName) {
            try? fm.removeItem(
                at: bookDir(books[i]).appendingPathComponent(safe))
        }
        books[i].customCoverFileName = nil
        coverImageCache.removeValue(forKey: bookID)
        saveLibrary()
    }

    private var coverImageCache: [UUID: UIImage] = [:]

    /// 自定义封面图（带内存缓存，换封面/恢复默认时失效）。
    func customCoverImage(for book: Book) -> UIImage? {
        guard let fileName = book.customCoverFileName else { return nil }
        if let cached = coverImageCache[book.id] { return cached }
        guard let safe = Self.safeBasename(fileName) else { return nil }
        let url = bookDir(book).appendingPathComponent(safe)
        // 限尺寸解码：旧版本/备份恢复的大封面不全尺寸进内存
        guard let image = Self.downsampledImage(
            at: url, maxDimension: CoverImageSizing.maxDimension)
        else { return nil }
        coverImageCache[book.id] = image
        return image
    }

    var todayReadingSeconds: Double {
        DailyGoalLogic.seconds(
            on: DailyGoalLogic.dayKey(for: Date()), in: dailyLogs)
    }
    var dailyGoalProgress: Double {
        DailyGoalLogic.progress(todaySeconds: todayReadingSeconds,
                                goalMinutes: dailyGoalMinutes)
    }
    var dailyGoalAchieved: Bool {
        DailyGoalLogic.isAchieved(todaySeconds: todayReadingSeconds,
                                  goalMinutes: dailyGoalMinutes)
    }

    /// 字数进度回填：旧书 totalCharacters=0 时打开补齐，
    /// readCharacters 只增不减（回翻不倒扣已读）。
    func updateCharacterStats(bookID: UUID, total: Int, read: Int) {
        guard let i = books.firstIndex(where: { $0.id == bookID }) else { return }
        var changed = false
        if total > 0, books[i].totalCharacters != total {
            books[i].totalCharacters = total; changed = true
        }
        let capped = total > 0 ? min(read, total) : read
        if capped > books[i].readCharacters {
            books[i].readCharacters = capped; changed = true
        }
        if changed { saveLibrary() }
    }
    var readingCount: Int { books.filter { $0.progress > 0 && $0.progress < 1 }.count }

    // MARK: 持久化

    /// 解码失败隔离原文件（审计 H3）：改名保留不被后续保存覆盖，
    /// 并提示用户；返回隔离后的文件名。
    private func quarantineCorruptFile(_ file: URL) -> String {
        let stamp = Int(Date().timeIntervalSince1970)
        let quarantined = file.appendingPathExtension("corrupt-\(stamp)")
        try? fm.moveItem(at: file, to: quarantined)
        return quarantined.lastPathComponent
    }

    private func loadLibrary() {
        guard let data = try? Data(contentsOf: libraryFile) else { return }
        guard let decoded = try? JSONDecoder().decode(
            [Book].self, from: data) else {
            let name = quarantineCorruptFile(libraryFile)
            loadWarning = "书架数据损坏，已隔离保留为 \(name)，本次以空书架启动。原书文件仍在沙盒 Books 目录。"
            return
        }
        books = decoded
    }

    private func saveLibrary() {
        if let data = try? JSONEncoder().encode(books) {
            try? data.write(to: libraryFile, options: .atomic)
        }
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsFile) else { return }
        guard let bundle = try? JSONDecoder().decode(
            SettingsBundle.self, from: data) else {
            let name = quarantineCorruptFile(settingsFile)
            loadWarning = (loadWarning.map { $0 + "\n" } ?? "")
                + "设置数据损坏，已隔离保留为 \(name)，本次以默认设置启动。"
            return
        }
        if let resolver = bundle.resolver {
            settingsResolver = resolver
        } else if let reader = bundle.reader {
            settingsResolver.global = reader // 旧版迁移：全局设置原样保留
        }
        readerPresets = bundle.presets ?? []
        shelfSettings = bundle.shelf ?? ShelfSettings()
        customFonts = bundle.customFonts ?? []
        ttsSettings = bundle.tts ?? TTSSettings()
        filterRules = bundle.rules ?? FilterRule.defaults
        appearanceMode = bundle.appearance ?? .system
        orientationLock = bundle.orientation ?? .system
        bookmarks = bundle.bookmarks ?? []
        notes = bundle.notes ?? []
        groups = bundle.groups ?? []
        dailyGoalMinutes = DailyGoalLogic.clampedGoal(
            bundle.dailyGoalMinutes ?? DailyGoalLogic.defaultGoalMinutes)
        dailyLogs = bundle.dailyLogs ?? []
        goalCelebratedDayKey = bundle.goalCelebratedDayKey
        // 旧 settings.json 无听书历史字段：取空，不丢其它设置
        listeningHistory = ListeningHistoryLogic.pruning(
            bundle.listeningHistory ?? [],
            keepingBookIDs: Set(books.map(\.id)))
        replacementRules = bundle.replacementRules ?? []
        pronunciationRules = bundle.pronunciationRules ?? []
        paragraphSkipRules = bundle.paragraphSkipRules ?? []
    }

    private func saveSettings() {
        let bundle = SettingsBundle(reader: settingsResolver.global,
                                    resolver: settingsResolver,
                                    presets: readerPresets,
                                    shelf: shelfSettings,
                                    customFonts: customFonts,
                                    tts: ttsSettings, rules: filterRules,
                                    appearance: appearanceMode,
                                    orientation: orientationLock,
                                    bookmarks: bookmarks, notes: notes,
                                    groups: groups,
                                    dailyGoalMinutes: dailyGoalMinutes,
                                    dailyLogs: dailyLogs,
                                    goalCelebratedDayKey: goalCelebratedDayKey,
                                    listeningHistory: listeningHistory,
                                    replacementRules: replacementRules,
                                    pronunciationRules: pronunciationRules,
                                    paragraphSkipRules: paragraphSkipRules)
        if let data = try? JSONEncoder().encode(bundle) {
            try? data.write(to: settingsFile, options: .atomic)
        }
    }

    // MARK: 爱阅记 .nrs 听书配置（D-43）

    private var nrsConfigsFile: URL {
        let base = fm.urls(for: .applicationSupportDirectory,
                           in: .userDomainMask).first ?? documentsDir
        return base.appendingPathComponent("NRSConfigs.json")
    }

    private func loadNRSConfigs() {
        guard let data = try? Data(contentsOf: nrsConfigsFile),
              let configs = try? JSONDecoder().decode([NRSConfig].self, from: data)
        else { return }
        nrsConfigs = configs
    }

    private func saveNRSConfigs() {
        let dir = nrsConfigsFile.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var dirURL = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dirURL.setResourceValues(values)
        if let data = try? JSONEncoder().encode(nrsConfigs) {
            try? data.write(to: nrsConfigsFile, options: .atomic)
        }
    }

    /// 导入 .nrs/.json/.itts：zip 容器（.itts）先取包内
    /// configs.json（加密包需口令，D-44），再按 JxdAdvCustomTTS
    /// 解析；同 ID 覆盖、新增追加。导入不自动切换引擎，
    /// 由用户在列表里选中（防误触换引擎）。口令只透传解密，
    /// 不落盘。
    @discardableResult
    func importNRSConfigs(data: Data, sourceFileName: String?,
                          password: String? = nil) throws -> [NRSConfig] {
        let jsonData = ITTSArchive.isZip(data)
            ? try ITTSArchive.extractConfigJSON(data: data, password: password)
            : data
        let imported = try NRSConfigParser.parse(data: jsonData,
                                                 sourceFileName: sourceFileName)
        var merged = nrsConfigs
        for config in imported {
            if let i = merged.firstIndex(where: { $0.id == config.id }) {
                merged[i] = config
            } else {
                merged.append(config)
            }
        }
        nrsConfigs = merged
        return imported
    }

    /// UI 编辑器保存（D-63）：同 ID 覆盖、新增追加；
    /// 新建不自动切换引擎（与导入同口径，用户点选）
    func upsertNRSConfig(_ config: NRSConfig) {
        if let i = nrsConfigs.firstIndex(where: { $0.id == config.id }) {
            nrsConfigs[i] = config
        } else {
            nrsConfigs.append(config)
        }
    }

    /// 删除配置；删的是当前选中则引擎切回 Azure，不留悬空选择
    func deleteNRSConfig(id: String) {
        nrsConfigs.removeAll { $0.id == id }
        ttsSettings.nrsVoiceByConfigID.removeValue(forKey: id)
        if ttsSettings.nrsConfigID == id {
            ttsSettings.nrsConfigID = nil
            if ttsSettings.engine == .nrs { ttsSettings.engine = .azure }
        }
    }


    // MARK: 划线笔记（第十波 D-48）

    func notes(for bookID: UUID) -> [HighlightNote] {
        notes.filter { $0.bookID == bookID }
            .sorted { ($0.chapterIndex, $0.paragraphIndex, $0.createdAt)
                < ($1.chapterIndex, $1.paragraphIndex, $1.createdAt) }
    }

    func note(bookID: UUID, chapterIndex: Int,
              paragraphIndex: Int) -> HighlightNote? {
        notes.first { $0.isSamePosition(bookID: bookID,
                                        chapterIndex: chapterIndex,
                                        paragraphIndex: paragraphIndex) }
    }

    /// 划线/改划线：同位置已有则更新颜色与笔记（保留 id/创建时间），
    /// 否则新增。返回落盘后的笔记。
    @discardableResult
    func upsertNote(bookID: UUID, chapter: Chapter, paragraphIndex: Int,
                    color: HighlightColor, noteText: String,
                    style: HighlightStyle? = nil,
                    selectedText: String? = nil) -> HighlightNote {
        if let index = notes.firstIndex(where: {
            $0.isSamePosition(bookID: bookID, chapterIndex: chapter.index,
                              paragraphIndex: paragraphIndex)
        }) {
            notes[index].color = color
            if let style { notes[index].style = style }
            if let selectedText { notes[index].selectedText = selectedText }
            notes[index].note = noteText
            // 纯收藏上划线：变收藏+划线，收藏标记保留（D-54）
            notes[index].hasHighlight = true
            notes[index].chapterTitle = chapter.title
            notes[index].updatedAt = Date()
            return notes[index]
        }
        let created = HighlightNote.make(bookID: bookID, chapter: chapter,
                                         paragraphIndex: paragraphIndex,
                                         color: color,
                                         style: style ?? .highlight,
                                         selectedText: selectedText,
                                         note: noteText)
        notes.append(created)
        return created
    }

    func deleteNote(id: UUID) {
        notes.removeAll { $0.id == id }
    }

    /// 只取消划线保留收藏/笔记（第十五波 D-54）：
    /// hasHighlight 置 false，记录仍在笔记列表。
    func unhighlightNote(id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id })
        else { return }
        notes[index].hasHighlight = false
        notes[index].updatedAt = Date()
    }

    /// 段落收藏切换（第十五波 D-54，长按菜单入口）：返回切换后
    /// 是否收藏。纯收藏再切换整条删除；有划线只摘
    /// 收藏标记，划线/笔记保留。按书隔离随 notes
    /// 持久化，删书连带、备份/导出同带。
    @discardableResult
    func toggleFavoriteNote(bookID: UUID, chapter: Chapter,
                            paragraphIndex: Int) -> Bool {
        let existing = note(bookID: bookID,
                            chapterIndex: chapter.index,
                            paragraphIndex: paragraphIndex)
        switch FavoriteToggleLogic.decision(existing: existing) {
        case .createFavorite:
            notes.append(HighlightNote.make(
                bookID: bookID, chapter: chapter,
                paragraphIndex: paragraphIndex,
                isFavorite: true, hasHighlight: false))
            return true
        case .markFavorite:
            guard let existing,
                  let index = notes.firstIndex(
                      where: { $0.id == existing.id })
            else { return false }
            notes[index].isFavorite = true
            notes[index].updatedAt = Date()
            return true
        case .unmarkKeepHighlight:
            guard let existing,
                  let index = notes.firstIndex(
                      where: { $0.id == existing.id })
            else { return false }
            notes[index].isFavorite = false
            notes[index].updatedAt = Date()
            return false
        case .deletePureFavorite:
            if let existing { deleteNote(id: existing.id) }
            return false
        }
    }

    // MARK: 数据备份（第十波 D-48）

    /// 导出单个备份文件数据（ZIP）：清单 + 每本书目录 + 字体/背景图。
    /// 不含 Azure 密钥与导入引擎配置（BackupLogic.sanitizedTTS）。
    func makeBackupData() throws -> Data {
        // 清单字体只带文件真存在的（D-54 审计：本地已丢
        // 文件的字体记录进备份，恢复后成悬空记录假装可用）
        let existingFonts = customFonts.filter { font in
            guard let safe = Self.safeBasename(font.fileName)
            else { return false }
            return fm.fileExists(
                atPath: fontsDir.appendingPathComponent(safe).path)
        }
        // 背景图文件已丢的引用剥掉再进清单（D-55）
        let existingAssets = Set(
            (try? fm.contentsOfDirectory(atPath: assetsDir.path)) ?? [])
        let stripped = BackupLogic.strippingMissingBackgrounds(
            resolver: settingsResolver, presets: readerPresets,
            existing: existingAssets)
        let manifest = BackupManifest(
            books: books, resolver: stripped.resolver,
            presets: stripped.presets,
            shelf: shelfSettings, customFonts: existingFonts,
            tts: BackupLogic.sanitizedTTS(ttsSettings), rules: filterRules,
            appearance: appearanceMode, orientation: orientationLock,
            bookmarks: bookmarks, notes: notes,
            groups: groups, dailyGoalMinutes: dailyGoalMinutes,
            dailyLogs: dailyLogs,
            goalCelebratedDayKey: goalCelebratedDayKey,
            listeningHistory: listeningHistory)
        let temp = fm.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".nrbackup")
        defer { try? fm.removeItem(at: temp) }
        let archive = try Archive(url: temp, accessMode: .create)
        func addEntry(path: String, data: Data) throws {
            try archive.addEntry(with: path, type: .file,
                                 uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<min(Int(position) + size, data.count))
            }
        }
        try addEntry(path: BackupLogic.manifestName,
                     data: JSONEncoder().encode(manifest))
        func addDirectory(_ dir: URL, prefix: String,
                          onlyFileNames: Set<String>? = nil) throws {
            guard let enumerator = fm.enumerator(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey])
            else { return }
            for case let file as URL in enumerator {
                guard (try? file.resourceValues(
                    forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                let relative = file.path.replacingOccurrences(
                    of: dir.path + "/", with: "")
                // 孤儿文件不进备份（D-52）：损坏隔离文件、
                // 无记录字体/背景残留（onlyFileNames 白名单）
                if relative.contains(".corrupt-") { continue }
                if let onlyFileNames,
                   !onlyFileNames.contains(file.lastPathComponent) {
                    continue
                }
                try addEntry(path: prefix + relative,
                             data: Data(contentsOf: file))
            }
        }
        for book in books {
            try addDirectory(bookDir(book),
                             prefix: "Books/\(book.id.uuidString)/")
        }
        try addDirectory(
            fontsDir, prefix: "Fonts/",
            onlyFileNames: BackupLogic.referencedFontFiles(
                customFonts: customFonts))
        try addDirectory(
            assetsDir, prefix: "ReaderAssets/",
            onlyFileNames: BackupLogic.referencedAssetFiles(
                resolver: stripped.resolver,
                presets: stripped.presets))
        return try Data(contentsOf: temp)
    }

    /// 只读解析备份清单（导入前确认提示用，不动本机数据）。
    func inspectBackup(data: Data) throws -> BackupManifest {
        let archive = try openBackupArchive(data: data)
        guard let entry = archive[BackupLogic.manifestName] else {
            throw BackupError.notBackup("缺少 backup.json 清单")
        }
        var manifestData = Data()
        _ = try archive.extract(entry) { manifestData.append($0) }
        guard let manifest = try? JSONDecoder().decode(
            BackupManifest.self, from: manifestData) else {
            throw BackupError.notBackup("backup.json 无法解析")
        }
        guard manifest.version == 1 else {
            throw BackupError.unsupportedVersion(manifest.version)
        }
        // 完整性：清单书缺原书与章节缓存则整包拒绝（审计 H4）
        let entryPaths = Set(archive.map(\.path))
        let missing = BackupLogic.missingBookFiles(
            manifest: manifest, entryPaths: entryPaths)
        guard missing.isEmpty else {
            throw BackupError.notBackup(
                "以下书缺原书与章节缓存：\(missing.joined(separator: "、"))")
        }
        return manifest
    }

    private func openBackupArchive(data: Data) throws -> Archive {
        let temp = fm.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".nrbackup")
        try data.write(to: temp)
        // Archive 持有文件句柄，临时文件在进程内保留至系统清理；
        // 导入/检查均为一次性操作，不在此删（删了句柄失效）
        do { return try Archive(url: temp, accessMode: .read) }
        catch { throw BackupError.notBackup("不是 ZIP 容器") }
    }

    /// 导入恢复合并：同 ID 书以备份为准覆盖（文件/进度/书签/笔记），
    /// 本机其它书保留；设置整体恢复为备份值（TTS 已脱敏，
    /// 引擎回 Azure）。条目路径逐条过安全检查，越界条目跳过。
    func applyBackup(data: Data) throws {
        let manifest = try inspectBackup(data: data)
        let archive = try openBackupArchive(data: data)
        let backupBookIDs = Set(manifest.books.map(\.id))
        // 先解压到 staging 临时目录，全部成功才替换进 Documents
        // （审计 H4：中途失败本机文件与元数据都不动）
        let staging = fm.temporaryDirectory
            .appendingPathComponent("backup-staging-" + UUID().uuidString,
                                    isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        var stagedPaths: [String] = []
        // 条目数/总解压量上限 + Books 条目绑定清单（审计 B M-5）
        let fileEntries = archive.filter { $0.type == .file }
        guard fileEntries.count <= 20_000 else {
            throw BackupError.notBackup("条目过多（\(fileEntries.count)）")
        }
        let totalBytes = fileEntries.reduce(Int64(0)) {
            $0 + Int64($1.uncompressedSize)
        }
        guard totalBytes <= 2_000_000_000 else {
            throw BackupError.notBackup("解压总量过大")
        }
        for entry in fileEntries {
            guard BackupLogic.isSafeEntryPath(entry.path),
                  entry.path != BackupLogic.manifestName else { continue }
            if entry.path.hasPrefix("Books/") {
                let parts = entry.path.components(separatedBy: "/")
                guard parts.count >= 2,
                      let bookID = UUID(uuidString: parts[1]),
                      backupBookIDs.contains(bookID) else { continue }
            }
            let destination = staging.appendingPathComponent(entry.path)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            _ = try archive.extract(entry, to: destination)
            stagedPaths.append(entry.path)
        }
        for path in stagedPaths {
            let source = staging.appendingPathComponent(path)
            let destination = documentsDir.appendingPathComponent(path)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: source, to: destination)
        }
        // 书架合并：同 ID 覆盖、新书追加、本机独有保留
        let overwrittenIDs = backupBookIDs.intersection(
            Set(books.map(\.id)))
        var merged = books
        for book in manifest.books {
            if let index = merged.firstIndex(where: { $0.id == book.id }) {
                merged[index] = book
            } else {
                merged.append(book)
            }
        }
        books = merged
        // 书签/笔记：备份内书的以备份为准，其余本机保留
        let mergedBookIDs = Set(merged.map(\.id))
        bookmarks = (bookmarks.filter { !backupBookIDs.contains($0.bookID) }
            + manifest.bookmarks).filter { mergedBookIDs.contains($0.bookID) }
        notes = (notes.filter { !backupBookIDs.contains($0.bookID) }
            + manifest.notes).filter { mergedBookIDs.contains($0.bookID) }
        if var resolver = manifest.resolver {
            // 孤儿每书设置不恢复（审计 M3）
            resolver.perBook = resolver.perBook.filter {
                UUID(uuidString: $0.key).map(mergedBookIDs.contains) ?? false
            }
            resolver.perBookEnabled = resolver.perBookEnabled.filter {
                UUID(uuidString: $0).map(mergedBookIDs.contains) ?? false
            }
            settingsResolver = resolver
        }
        readerPresets = manifest.presets
        if let shelf = manifest.shelf { shelfSettings = shelf }
        customFonts = manifest.customFonts
        ttsSettings = BackupLogic.sanitizedTTS(manifest.tts)
        filterRules = manifest.rules
        if let appearance = manifest.appearance { appearanceMode = appearance }
        if let orientation = manifest.orientation {
            orientationLock = orientation
        }
        // 分组/每日目标随备份恢复（旧备份无此字段保持本机值，D-50）；
        // 自定义封面文件在 Books/<id>/ 内已随目录恢复
        if let restoredGroups = manifest.groups { groups = restoredGroups }
        if let goal = manifest.dailyGoalMinutes {
            dailyGoalMinutes = DailyGoalLogic.clampedGoal(goal)
        }
        if let logs = manifest.dailyLogs { dailyLogs = logs }
        if let celebrated = manifest.goalCelebratedDayKey {
            goalCelebratedDayKey = celebrated
        }
        // 听书历史随备份恢复（D-52）：旧备份无字段保持本机，
        // 两路都按合并后书架过滤删书残留
        if let restoredHistory = manifest.listeningHistory {
            listeningHistory = ListeningHistoryLogic.pruning(
                restoredHistory, keepingBookIDs: mergedBookIDs)
        } else {
            listeningHistory = ListeningHistoryLogic.pruning(
                listeningHistory, keepingBookIDs: mergedBookIDs)
        }
        pruneBackupOrphans(manifest: manifest,
                           stagedPaths: stagedPaths,
                           overwrittenIDs: overwrittenIDs)
        coverImageCache.removeAll()
        // 备份覆盖后修正文件可能已换/已清（D-132），
        // 状态缓存作废，下次加载章节时重判
        chapterOverrideStates.removeAll()
        registerCustomFonts()
        saveLibrary()
        saveSettings()
    }

    /// 导入后清孤儿文件（第十三波 D-52）：覆盖书目录里
    /// 备份没带、恢复后也不再引用的旧文件（如已恢复默认
    /// 封面的 custom-cover.jpg）删除；原书/章节缓存/现封面
    /// 永远保留。字体/背景同理，但旧备份缺字段无法区分
    /// 「本来就没有」与「字段不存在」时保守不删。
    private func pruneBackupOrphans(manifest: BackupManifest,
                                    stagedPaths: [String],
                                    overwrittenIDs: Set<UUID>) {
        let staged = Set(stagedPaths)
        func relativeFiles(under dir: URL) -> Set<String> {
            guard let enumerator = fm.enumerator(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey])
            else { return [] }
            var result: Set<String> = []
            for case let file as URL in enumerator {
                guard (try? file.resourceValues(
                    forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                result.insert(file.path.replacingOccurrences(
                    of: dir.path + "/", with: ""))
            }
            return result
        }
        for book in books where overwrittenIDs.contains(book.id) {
            let prefix = "Books/\(book.id.uuidString)/"
            let stagedForBook = Set(staged
                .filter { $0.hasPrefix(prefix) }
                .map { String($0.dropFirst(prefix.count)) })
            var referenced: Set<String> = ["chapters.json"]
            if let safe = Self.safeBasename(book.fileName) {
                referenced.insert(safe)
            }
            if let cover = book.customCoverFileName,
               let safe = Self.safeBasename(cover) {
                referenced.insert(safe)
            }
            // 只裁书目录顶层文件（D-54 审计高危）：旧实现
            // 连 images//pages/ 子目录文件一并判孤儿删除，
            // 备份没带图片时恢复会删掉本机仍被 chapters.json
            // 引用的内嵌图/页面图，与 D-52「整目录保留」
            // 声明矛盾。子目录文件一律保留。
            let topLevelExisting = Set(relativeFiles(
                under: bookDir(book)).filter { !$0.contains("/") })
            for orphan in BackupLogic.orphanFiles(
                existing: topLevelExisting,
                staged: stagedForBook, referenced: referenced) {
                try? fm.removeItem(
                    at: bookDir(book).appendingPathComponent(orphan))
            }
        }
        let stagedFonts = Set(staged
            .filter { $0.hasPrefix("Fonts/") }
            .map { String($0.dropFirst("Fonts/".count)) })
        if !manifest.customFonts.isEmpty || !stagedFonts.isEmpty {
            for orphan in BackupLogic.orphanFiles(
                existing: relativeFiles(under: fontsDir),
                staged: stagedFonts,
                referenced: BackupLogic.referencedFontFiles(
                    customFonts: customFonts)) {
                if let safe = Self.safeBasename(orphan) {
                    try? fm.removeItem(
                        at: fontsDir.appendingPathComponent(safe))
                }
            }
        }
        if manifest.resolver != nil {
            let stagedAssets = Set(staged
                .filter { $0.hasPrefix("ReaderAssets/") }
                .map { String($0.dropFirst("ReaderAssets/".count)) })
            for orphan in BackupLogic.orphanFiles(
                existing: relativeFiles(under: assetsDir),
                staged: stagedAssets,
                referenced: BackupLogic.referencedAssetFiles(
                    resolver: settingsResolver,
                    presets: readerPresets)) {
                if let safe = Self.safeBasename(orphan) {
                    try? fm.removeItem(
                        at: assetsDir.appendingPathComponent(safe))
                }
            }
        }
    }

    // MARK: 自定义字体与背景图（第六波）

    enum AssetError: LocalizedError {
        case fontRegisterFailed(String), fontUnreadable, imageUnreadable
        var errorDescription: String? {
            switch self {
            case .fontRegisterFailed(let name): return "字体注册失败：\(name)，文件可能损坏或不受支持"
            case .fontUnreadable: return "读不到字体信息，请换一个 ttf/otf 文件"
            case .imageUnreadable: return "读不到这张图片，请换一张"
            }
        }
    }

    /// 启动时注册沙盒里已导入的字体（注册是进程级，重启需重注册）
    func registerCustomFonts() {
        for font in customFonts {
            guard let safe = Self.safeBasename(font.fileName) else { continue }
            let url = fontsDir.appendingPathComponent(safe)
            var error: Unmanaged<CFError>?
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        }
    }

    /// 导入 ttf/otf：拷贝沙盒 → 取 PostScript 名 → 注册；失败明确抛错
    @discardableResult
    func importFont(from sourceURL: URL) throws -> CustomFont {
        let ext = sourceURL.pathExtension.lowercased()
        let fileName = UUID().uuidString + "." + ext
        let dest = fontsDir.appendingPathComponent(fileName)
        try fm.copyItem(at: sourceURL, to: dest)
        do {
            guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(dest as CFURL)
                    as? [CTFontDescriptor], let first = descriptors.first,
                  let psName = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String
            else { throw AssetError.fontUnreadable }
            let display = CTFontDescriptorCopyAttribute(first, kCTFontDisplayNameAttribute) as? String
                ?? sourceURL.deletingPathExtension().lastPathComponent
            var error: Unmanaged<CFError>?
            guard CTFontManagerRegisterFontsForURL(dest as CFURL, .process, &error) else {
                throw AssetError.fontRegisterFailed(display)
            }
            let font = CustomFont(fileName: fileName, postScriptName: psName, displayName: display)
            customFonts.removeAll { $0.postScriptName == psName }
            customFonts.append(font)
            return font
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
    }

    func deleteFont(_ font: CustomFont) {
        customFonts.removeAll { $0.postScriptName == font.postScriptName }
        // 引用计数（审计 M8）：预设/每书设置仍引用则保留文件，
        // 仅从字体列表移除；无引用才删文件
        let referenced = ([settingsResolver.global]
            + Array(settingsResolver.perBook.values)
            + readerPresets.map(\.settings))
            .contains { $0.customFontName == font.postScriptName }
        if !referenced {
            if let safe = Self.safeBasename(font.fileName) {
                try? fm.removeItem(at: fontsDir.appendingPathComponent(safe))
            }
        }
        // 已注册字体进程内无法注销，重启后不再注册；设置里引用它的书回退内置字体
    }

    /// 保存背景图到沙盒，返回文件名（限尺寸同封面口径，
    /// 全屏显示上限 1600，第十三波 D-52 同类问题一并修）
    func saveBackgroundImage(data: Data) throws -> String {
        guard UIImage(data: data) != nil else { throw AssetError.imageUnreadable }
        let fileName = UUID().uuidString + ".jpg"
        let stored = Self.downscaledJPEG(
            data: data,
            maxDimension: CoverImageSizing.backgroundMaxDimension) ?? data
        try stored.write(to: assetsDir.appendingPathComponent(fileName), options: .atomic)
        return fileName
    }

    func backgroundImageURL(name: String) -> URL {
        assetsDir.appendingPathComponent(
            Self.safeBasename(name) ?? "invalid-background")
    }

    func deleteBackgroundImage(name: String) {
        // 引用计数（审计 M8）：其它书/预设仍引用同一背景图时保留文件
        let referenced = ([settingsResolver.global]
            + Array(settingsResolver.perBook.values)
            + readerPresets.map(\.settings))
            .contains { $0.backgroundImageName == name }
        guard !referenced, let safe = Self.safeBasename(name) else { return }
        try? fm.removeItem(at: assetsDir.appendingPathComponent(safe))
    }
}
