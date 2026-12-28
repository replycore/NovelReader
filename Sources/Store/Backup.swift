import Foundation
import ZIPFoundation

// MARK: - 数据备份导出/导入（第十波 D-48）
//
// 单个 .nrbackup 文件（ZIP 容器）：backup.json 清单 + Books/<id>/
// 原书/章节缓存/图片页/内嵌图 + Fonts/ + ReaderAssets/。
// 明确不含：Azure 密钥（Keychain）、.nrs/.itts 导入引擎配置
// （headers 可能带 authorization token）——导出清单里 tts 设置
// 强制切回 Azure 且清 nrsConfigID，导入后需自行重填密钥/重导配置。
// 导入合并：同 ID 书以备份为准（元数据/进度/文件/书签/笔记覆盖），
// 备份里没有的本机书保留；设置以备份为准整体恢复。

struct BackupManifest: Codable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var books: [Book] = []
    var resolver: ReaderSettingsResolver?
    var presets: [ReaderPreset] = []
    var shelf: ShelfSettings?
    var customFonts: [CustomFont] = []
    /// 已脱敏：engine=.azure、nrsConfigID=nil（见 sanitizedTTS）
    var tts: TTSSettings = TTSSettings()
    var rules: [FilterRule] = []
    var appearance: AppearanceMode?
    /// 方向锁定（D-88，旧备份无此字段为 nil 保持本机值）
    var orientation: OrientationLock?
    var bookmarks: [Bookmark] = []
    var notes: [HighlightNote] = []
    /// 第十二波 D-50：分组/每日目标（旧备份无此字段为 nil，
    /// 导入时保持本机值）；自定义封面在 Books/<id>/ 内随目录走
    var groups: [BookGroup]?
    var dailyGoalMinutes: Int?
    var dailyLogs: [DailyReadingLog]?
    /// 达成提示日期（审计 M3）：随备份走，恢复当天不重复弹
    var goalCelebratedDayKey: String?
    /// 听书历史（第十三波 D-52，旧备份无此字段为 nil，
    /// 导入时保持本机值并按合并后书架过滤）
    var listeningHistory: [ListeningHistoryEntry]?

    private enum CodingKeys: String, CodingKey {
        case version, exportedAt, books, resolver, presets, shelf
        case customFonts, tts, rules, appearance, orientation, bookmarks, notes
        case groups, dailyGoalMinutes, dailyLogs, goalCelebratedDayKey
        case listeningHistory
    }
    init(books: [Book] = [], resolver: ReaderSettingsResolver? = nil,
         presets: [ReaderPreset] = [], shelf: ShelfSettings? = nil,
         customFonts: [CustomFont] = [], tts: TTSSettings = TTSSettings(),
         rules: [FilterRule] = [], appearance: AppearanceMode? = nil,
         orientation: OrientationLock? = nil,
         bookmarks: [Bookmark] = [], notes: [HighlightNote] = [],
         groups: [BookGroup]? = nil, dailyGoalMinutes: Int? = nil,
         dailyLogs: [DailyReadingLog]? = nil,
         goalCelebratedDayKey: String? = nil,
         listeningHistory: [ListeningHistoryEntry]? = nil) {
        self.books = books; self.resolver = resolver
        self.presets = presets; self.shelf = shelf
        self.customFonts = customFonts; self.tts = tts
        self.rules = rules; self.appearance = appearance
        self.orientation = orientation
        self.bookmarks = bookmarks; self.notes = notes
        self.groups = groups; self.dailyGoalMinutes = dailyGoalMinutes
        self.dailyLogs = dailyLogs
        self.goalCelebratedDayKey = goalCelebratedDayKey
        self.listeningHistory = listeningHistory
    }
    // 容错解码（审计 M9）：缺字段回默认，旧备份不整包失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.decodeTolerant(Int.self, forKey: .version) ?? 1
        exportedAt = c.decodeTolerant(Date.self, forKey: .exportedAt) ?? Date()
        books = c.decodeTolerant([Book].self, forKey: .books) ?? []
        resolver = c.decodeTolerant(ReaderSettingsResolver.self, forKey: .resolver)
        presets = c.decodeTolerant([ReaderPreset].self, forKey: .presets) ?? []
        shelf = c.decodeTolerant(ShelfSettings.self, forKey: .shelf)
        customFonts = c.decodeTolerant([CustomFont].self, forKey: .customFonts) ?? []
        tts = c.decodeTolerant(TTSSettings.self, forKey: .tts) ?? TTSSettings()
        rules = c.decodeTolerant([FilterRule].self, forKey: .rules) ?? []
        appearance = c.decodeTolerant(AppearanceMode.self, forKey: .appearance)
        orientation = c.decodeTolerant(
            OrientationLock.self, forKey: .orientation)
        bookmarks = c.decodeTolerant([Bookmark].self, forKey: .bookmarks) ?? []
        notes = c.decodeTolerant([HighlightNote].self, forKey: .notes) ?? []
        groups = c.decodeTolerant([BookGroup].self, forKey: .groups)
        dailyGoalMinutes = c.decodeTolerant(Int.self, forKey: .dailyGoalMinutes)
        dailyLogs = c.decodeTolerant([DailyReadingLog].self, forKey: .dailyLogs)
        goalCelebratedDayKey = c.decodeTolerant(
            String.self, forKey: .goalCelebratedDayKey)
        listeningHistory = c.decodeTolerant(
            [ListeningHistoryEntry].self, forKey: .listeningHistory)
    }
}

enum BackupError: LocalizedError {
    case notBackup(String)
    case unsupportedVersion(Int)
    var errorDescription: String? {
        switch self {
        case .notBackup(let detail):
            return "不是有效的备份文件：\(detail)"
        case .unsupportedVersion(let version):
            return "备份版本 \(version) 暂不支持（本应用支持版本 1）"
        }
    }
}

enum BackupLogic {
    static let manifestName = "backup.json"
    static let fileExtension = "nrbackup"

    /// 导出脱敏：引擎切回 Azure 并清导入配置选择，密钥本就不在
    /// TTSSettings 内（Keychain），导入配置本体永不进备份。
    static func sanitizedTTS(_ settings: TTSSettings) -> TTSSettings {
        var copy = settings
        copy.engine = .azure
        copy.nrsConfigID = nil
        copy.nrsVoiceByConfigID = [:]
        if !TTSSettings.regions.contains(copy.region) {
            copy.region = TTSSettings().region
        }
        return copy
    }

    /// 合并计划：备份书中哪些覆盖本机同 ID 书、哪些是新增。
    static func mergePlan(existingIDs: Set<UUID>, backup: [Book])
        -> (overwrite: [Book], added: [Book]) {
        var overwrite: [Book] = []
        var added: [Book] = []
        for book in backup {
            if existingIDs.contains(book.id) { overwrite.append(book) }
            else { added.append(book) }
        }
        return (overwrite, added)
    }

    /// 条目路径安全：拒绝绝对路径与 .. 穿越，只允许
    /// backup.json / Books/<uuid>/... / Fonts/... / ReaderAssets/...
    static func isSafeEntryPath(_ path: String) -> Bool {
        guard !path.hasPrefix("/"), !path.contains("\\") else { return false }
        let parts = path.components(separatedBy: "/")
            .filter { !$0.isEmpty && $0 != "." }
        guard !parts.contains(".."), let first = parts.first else { return false }
        switch first {
        case manifestName:
            return parts.count == 1
        case "Books":
            return parts.count >= 3 && UUID(uuidString: parts[1]) != nil
        case "Fonts", "ReaderAssets":
            return parts.count == 2
        default:
            return false
        }
    }

    /// 完整性校验（审计 H4）：清单每本书在包内须有原书或
    /// 章节缓存至少其一，返回缺文件的书名清单。
    static func missingBookFiles(manifest: BackupManifest,
                                 entryPaths: Set<String>) -> [String] {
        manifest.books.compactMap { book in
            let prefix = "Books/\(book.id.uuidString)/"
            let hasOriginal = entryPaths.contains(prefix + book.fileName)
            let hasChapters = entryPaths.contains(prefix + "chapters.json")
            return (hasOriginal || hasChapters) ? nil : book.title
        }
    }

    /// 导出时真正被引用的字体文件（第十三波 D-52 备份孤儿
    /// 文件）：只带 customFonts 记录指向的文件，Fonts/ 里
    /// 无记录的残留文件不进备份（恢复后也无记录可用）。
    static func referencedFontFiles(
        customFonts: [CustomFont]) -> Set<String> {
        Set(customFonts.compactMap {
            LibraryStore.safeBasename($0.fileName)
        })
    }

    /// 导出时真正被引用的背景图：全局/每书/预设设置里
    /// 出现的 backgroundImageName，ReaderAssets/ 残留不带。
    static func referencedAssetFiles(
        resolver: ReaderSettingsResolver?,
        presets: [ReaderPreset]) -> Set<String> {
        var names: Set<String> = []
        var settingsList: [ReaderSettings] = []
        if let resolver {
            settingsList.append(resolver.global)
            settingsList.append(contentsOf: resolver.perBook.values)
        }
        settingsList.append(contentsOf: presets.map(\.settings))
        for settings in settingsList {
            if let name = settings.backgroundImageName,
               let safe = LibraryStore.safeBasename(name) {
                names.insert(safe)
            }
        }
        return names
    }

    /// 导出剥悬空背景引用（第十六波 D-55，清 D-54 记账）：
    /// 背景图文件本地已丢时，清单设置里的引用一并剥掉，
    /// 恢复后直接回主题底色，不留假装有图的悬空引用。
    /// existing 为 ReaderAssets 现存文件名集。
    static func strippingMissingBackgrounds(
        resolver: ReaderSettingsResolver?,
        presets: [ReaderPreset],
        existing: Set<String>)
        -> (resolver: ReaderSettingsResolver?,
            presets: [ReaderPreset]) {
        func strip(_ settings: ReaderSettings) -> ReaderSettings {
            var copy = settings
            if let name = copy.backgroundImageName,
               LibraryStore.safeBasename(name).map(
                   { !existing.contains($0) }) ?? true {
                copy.backgroundImageName = nil
            }
            return copy
        }
        var newResolver = resolver
        if var r = newResolver {
            r.global = strip(r.global)
            r.perBook = r.perBook.mapValues(strip)
            newResolver = r
        }
        let newPresets = presets.map { preset in
            var copy = preset
            copy.settings = strip(preset.settings)
            return copy
        }
        return (newResolver, newPresets)
    }

    /// 导入后孤儿文件判定（纯函数）：本机已有、备份没带、
    /// 且恢复后设置也不再引用的文件才删；仍被引用的
    /// （如旧备份未带设置、本机设置保留）一律保留。
    static func orphanFiles(existing: Set<String>,
                            staged: Set<String>,
                            referenced: Set<String>) -> Set<String> {
        existing.subtracting(staged).subtracting(referenced)
    }

    static func summary(manifest: BackupManifest,
                        existingIDs: Set<UUID>) -> String {
        let plan = mergePlan(existingIDs: existingIDs, backup: manifest.books)
        let date = manifest.exportedAt.formatted(
            date: .abbreviated, time: .shortened)
        return "备份于 \(date)：\(manifest.books.count) 本书"
            + "（覆盖本机同书 \(plan.overwrite.count) 本、新增 \(plan.added.count) 本）、"
            + "书签 \(manifest.bookmarks.count) 条、笔记/收藏 \(manifest.notes.count) 条。"
            + "同书以备份为准（进度/书签/笔记/章节人工修正覆盖），本机其它书保留；"
            + "书架分组与每日阅读记录以备份为准整体恢复"
            + "（本机独有书的分组归属可能回未分组）；"
            + "阅读与听书设置恢复为备份值。备份不含 Azure 密钥与"
            + "导入听书配置，导入后需自行重填/重导。"
    }
}
