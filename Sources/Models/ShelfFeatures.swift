import Foundation

// MARK: - 第十二波：书架分组 / 每日阅读目标（D-50）

/// 书架自定义分组：书以 Book.groupID 归属（nil=未分组），
/// 分组本体随 settings.json 持久化，删分组不删书（书回未分组）。
struct BookGroup: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
}

enum BookGroupLogic {
    /// 分组名规范化：去首尾空白、截 20 字；空名返回 nil。
    static func normalizedName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return String(name.prefix(20))
    }

    /// 重名判定（大小写不敏感），excluding 为改名时排除自身。
    static func isDuplicate(name: String, in groups: [BookGroup],
                            excluding: UUID? = nil) -> Bool {
        groups.contains {
            $0.id != excluding
                && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// 某分组下的书（groupID=nil 取未分组）；分组已删的书
    /// groupID 悬空时按未分组处理，不丢书。
    static func books(in groupID: UUID?, from books: [Book],
                      groups: [BookGroup]) -> [Book] {
        let validIDs = Set(groups.map(\.id))
        return books.filter { book in
            if let groupID { return book.groupID == groupID }
            return book.groupID == nil || !validIDs.contains(book.groupID!)
        }
    }
}

/// 每日阅读记录：按本地自然日累计秒数，与每书 readingSeconds
/// 同源（addReadingSeconds 双写），保留最近 90 天。
struct DailyReadingLog: Codable, Equatable {
    /// 本地日期键 yyyy-MM-dd
    var dayKey: String
    var seconds: Double = 0
}

enum DailyGoalLogic {
    static let defaultGoalMinutes = 30
    static let goalRange = 5...240
    static let keepDays = 90

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func seconds(on dayKey: String, in logs: [DailyReadingLog]) -> Double {
        logs.first { $0.dayKey == dayKey }?.seconds ?? 0
    }

    /// 累加并裁剪过期记录（按 dayKey 字符串序，yyyy-MM-dd 可直接比）。
    static func adding(seconds: Double, to logs: [DailyReadingLog],
                       at date: Date,
                       calendar: Calendar = .current) -> [DailyReadingLog] {
        guard seconds > 0 else { return logs }
        var result = logs
        let key = dayKey(for: date, calendar: calendar)
        if let i = result.firstIndex(where: { $0.dayKey == key }) {
            result[i].seconds += seconds
        } else {
            result.append(DailyReadingLog(dayKey: key, seconds: seconds))
        }
        let cutoff = calendar.date(byAdding: .day, value: -(keepDays - 1),
                                   to: date) ?? date
        let cutoffKey = dayKey(for: cutoff, calendar: calendar)
        return result.filter { $0.dayKey >= cutoffKey }
            .sorted { $0.dayKey < $1.dayKey }
    }

    /// 今日进度 0...1（目标 <=0 视为未设目标，进度 0）。
    static func progress(todaySeconds: Double, goalMinutes: Int) -> Double {
        guard goalMinutes > 0 else { return 0 }
        return min(max(todaySeconds / Double(goalMinutes * 60), 0), 1)
    }

    static func isAchieved(todaySeconds: Double, goalMinutes: Int) -> Bool {
        goalMinutes > 0 && todaySeconds >= Double(goalMinutes * 60)
    }

    static func clampedGoal(_ minutes: Int) -> Int {
        min(max(minutes, goalRange.lowerBound), goalRange.upperBound)
    }
}

extension BookGroup {
    private enum CodingKeys: String, CodingKey { case id, name, createdAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeTolerant(UUID.self, forKey: .id) ?? UUID()
        name = c.decodeTolerant(String.self, forKey: .name) ?? "分组"
        createdAt = c.decodeTolerant(Date.self, forKey: .createdAt) ?? Date()
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

extension DailyReadingLog {
    private enum CodingKeys: String, CodingKey { case dayKey, seconds }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dayKey = c.decodeTolerant(String.self, forKey: .dayKey) ?? ""
        seconds = max(c.decodeTolerant(Double.self, forKey: .seconds) ?? 0, 0)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(dayKey, forKey: .dayKey)
        try c.encode(seconds, forKey: .seconds)
    }
}

// MARK: - 第十三波：书架批量多选 / 封面尺寸（D-52）

/// 书架多选纯逻辑：点选切换、全选当前筛选视图、筛选变化
/// 时把不可见的已选剔除（防批量删掉看不见的书）。
enum ShelfSelectionLogic {
    static func toggling(_ bookID: UUID,
                         in selected: Set<UUID>) -> Set<UUID> {
        var result = selected
        if result.contains(bookID) { result.remove(bookID) }
        else { result.insert(bookID) }
        return result
    }

    /// 只保留当前可见（筛选后）书的选中态。
    static func pruning(_ selected: Set<UUID>,
                        visibleBookIDs: [UUID]) -> Set<UUID> {
        selected.intersection(Set(visibleBookIDs))
    }

    static func isAllVisibleSelected(selected: Set<UUID>,
                                     visibleBookIDs: [UUID]) -> Bool {
        !visibleBookIDs.isEmpty
            && Set(visibleBookIDs).isSubset(of: selected)
    }
}

/// 封面存图尺寸（第十三波 D-52）：自定义封面落盘前按
/// 最长边上限等比缩小（书架最大封面 124pt，600px 在
/// 3x 屏仍清晰），不放大原图；旧大图读时同样限尺寸解码。
enum CoverImageSizing {
    static let maxDimension: CGFloat = 600
    /// 阅读背景图全屏显示，上限放宽到 1600
    static let backgroundMaxDimension: CGFloat = 1600

    static func targetSize(original: CGSize,
                           maxDimension: CGFloat = maxDimension) -> CGSize {
        let longest = max(original.width, original.height)
        guard longest > maxDimension, longest > 0 else { return original }
        let scale = maxDimension / longest
        return CGSize(width: (original.width * scale).rounded(),
                      height: (original.height * scale).rounded())
    }
}

// MARK: - 第十五波：书架排序（D-54）

/// 书架排序纯逻辑：分组分节/筛选/多选都以此排序后的
/// 列表为底（HomeView.searchFormatBooks），各视图一致。
/// 并列时统一以最近添加、再书名定序，结果确定不跳动。
/// 字数未知（totalCharacters=0，旧书未打开回填）两档
/// 都排最后，不把未知冒充最少/最多。
enum ShelfSortLogic {
    static func sorted(_ books: [Book], by sort: ShelfSort) -> [Book] {
        books.sorted { a, b in
            switch sort {
            case .recent:
                let ra = a.lastReadAt, rb = b.lastReadAt
                if ra != rb {
                    guard let ra else { return false }
                    guard let rb else { return true }
                    return ra > rb
                }
            case .title:
                let order = a.title.localizedStandardCompare(b.title)
                if order != .orderedSame {
                    return order == .orderedAscending
                }
            case .recentAdded:
                break // 主键即下方 addedAt 倒序
            case .charactersDesc, .charactersAsc:
                let ca = a.totalCharacters, cb = b.totalCharacters
                if (ca > 0) != (cb > 0) { return ca > 0 }
                if ca != cb, ca > 0 {
                    return sort == .charactersDesc ? ca > cb : ca < cb
                }
            }
            if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            return a.title.localizedStandardCompare(b.title)
                == .orderedAscending
        }
    }
}

// MARK: - 书籍信息编辑（D-58）

/// 书名/作者规范化：去首尾空白；书名空返回 nil（拒绝保存），
/// 作者可空。导入确认与已导入编辑共用，store 层同口径兜底。
enum BookInfoEditLogic {
    static func normalizedTitle(_ raw: String) -> String? {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    static func normalizedAuthor(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把编辑结果写进待入架的书（导入确认）；书名空返回 nil。
    static func applying(title rawTitle: String, author rawAuthor: String,
                         groupID: UUID?, to book: Book) -> Book? {
        guard let title = normalizedTitle(rawTitle) else { return nil }
        var edited = book
        edited.title = title
        edited.author = normalizedAuthor(rawAuthor)
        edited.groupID = groupID
        return edited
    }
}
