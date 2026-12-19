import Foundation

/// 书库与设置持久化（D-08）：JSON 元数据 + Documents/Books/<id>/ 原书与章节缓存。
@MainActor
final class LibraryStore: ObservableObject {
    @Published var books: [Book] = []
    @Published var readerSettings = ReaderSettings() { didSet { saveSettings() } }
    @Published var ttsSettings = TTSSettings() { didSet { saveSettings() } }
    @Published var filterRules: [FilterRule] = FilterRule.defaults { didSet { saveSettings() } }

    private let fm = FileManager.default
    private var documentsDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var booksDir: URL { documentsDir.appendingPathComponent("Books", isDirectory: true) }
    private var libraryFile: URL { documentsDir.appendingPathComponent("library.json") }
    private var settingsFile: URL { documentsDir.appendingPathComponent("settings.json") }

    private struct SettingsBundle: Codable {
        var reader: ReaderSettings
        var tts: TTSSettings
        var rules: [FilterRule]
    }

    init() {
        try? fm.createDirectory(at: booksDir, withIntermediateDirectories: true)
        loadLibrary()
        loadSettings()
    }

    func bookDir(_ book: Book) -> URL {
        booksDir.appendingPathComponent(book.id.uuidString, isDirectory: true)
    }

    // MARK: 导入

    /// 导入入口：ZIP 容器内含多本书时逐本导入（D-15），其余单本。
    /// 返回实际入架的书；内含书逐本失败时已成功的保留，错误汇总抛出。
    @discardableResult
    func importBooks(from sourceURL: URL) throws -> [Book] {
        let ext = sourceURL.pathExtension.lowercased()
        if ext == "zip", let inner = try ZIPContainerParser.bookEntries(url: sourceURL),
           !inner.isEmpty {
            var imported: [Book] = []
            var errors: [String] = []
            for entry in inner {
                let temp = fm.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathComponent(entry.name)
                do {
                    try fm.createDirectory(at: temp.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try entry.data.write(to: temp)
                    imported.append(try importBook(from: temp))
                } catch {
                    errors.append("\(entry.name)：\(error.localizedDescription)")
                }
                try? fm.removeItem(at: temp.deletingLastPathComponent())
            }
            if imported.isEmpty, let first = errors.first {
                throw ParseError.corrupt("ZIP 内书籍均导入失败：\(first)")
            }
            if !errors.isEmpty {
                throw ParseError.corrupt("已导入 \(imported.count) 本，失败：\(errors.joined(separator: "；"))")
            }
            return imported
        }
        return [try importBook(from: sourceURL)]
    }

    /// 导入一本书：拷贝原文件→解析→缓存章节 JSON。失败抛 ParseError，UI 明确提示。
    @discardableResult
    func importBook(from sourceURL: URL) throws -> Book {
        let ext = sourceURL.pathExtension.lowercased()
        guard BookFormat.allImportable.contains(ext) else { throw ParseError.unknownFormat(ext) }

        let id = UUID()
        let dir = booksDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileName = "original.\(ext)"
        let dest = dir.appendingPathComponent(fileName)
        do {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: sourceURL, to: dest)
            let parsed = try BookParser.parse(url: dest, workDir: dir)
            let cache = try JSONEncoder().encode(parsed.chapters)
            try cache.write(to: dir.appendingPathComponent("chapters.json"))
            var book = Book(id: id, title: parsed.title, author: parsed.author,
                            format: ext, fileName: fileName,
                            totalChapters: parsed.chapters.count)
            book.coverSeed = abs(parsed.title.hashValue) % 6
            books.insert(book, at: 0)
            saveLibrary()
            return book
        } catch {
            try? fm.removeItem(at: dir) // 导入失败不留残目录
            throw error
        }
    }

    func delete(_ book: Book) {
        books.removeAll { $0.id == book.id }
        try? fm.removeItem(at: bookDir(book))
        saveLibrary()
    }

    // MARK: 章节与进度

    func chapters(for book: Book) -> [Chapter] {
        let cache = bookDir(book).appendingPathComponent("chapters.json")
        if let data = try? Data(contentsOf: cache),
           let chapters = try? JSONDecoder().decode([Chapter].self, from: data) {
            return chapters
        }
        // 缓存丢失时从原文件重解析
        let original = bookDir(book).appendingPathComponent(book.fileName)
        if let parsed = try? BookParser.parse(url: original, workDir: bookDir(book)) {
            if let data = try? JSONEncoder().encode(parsed.chapters) {
                try? data.write(to: cache)
            }
            return parsed.chapters
        }
        return []
    }

    func updateProgress(bookID: UUID, chapter: Int) {
        guard let i = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[i].currentChapter = chapter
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
    var readingCount: Int { books.filter { $0.progress > 0 && $0.progress < 1 }.count }

    // MARK: 持久化

    private func loadLibrary() {
        guard let data = try? Data(contentsOf: libraryFile),
              let decoded = try? JSONDecoder().decode([Book].self, from: data) else { return }
        books = decoded
    }

    private func saveLibrary() {
        if let data = try? JSONEncoder().encode(books) {
            try? data.write(to: libraryFile, options: .atomic)
        }
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsFile),
              let bundle = try? JSONDecoder().decode(SettingsBundle.self, from: data) else { return }
        readerSettings = bundle.reader
        ttsSettings = bundle.tts
        filterRules = bundle.rules
    }

    private func saveSettings() {
        let bundle = SettingsBundle(reader: readerSettings, tts: ttsSettings, rules: filterRules)
        if let data = try? JSONEncoder().encode(bundle) {
            try? data.write(to: settingsFile, options: .atomic)
        }
    }
}
