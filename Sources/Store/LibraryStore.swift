import CoreText
import Foundation
import UIKit

/// 书库与设置持久化（D-08）：JSON 元数据 + Documents/Books/<id>/ 原书与章节缓存。
@MainActor
final class LibraryStore: ObservableObject {
    @Published var books: [Book] = []
    /// 全局 + 每本书独立阅读设置（第六波 D-26）
    @Published var settingsResolver = ReaderSettingsResolver() { didSet { saveSettings() } }
    @Published var readerPresets: [ReaderPreset] = [] { didSet { saveSettings() } }
    @Published var shelfSettings = ShelfSettings() { didSet { saveSettings() } }
    @Published var customFonts: [CustomFont] = [] { didSet { saveSettings() } }
    @Published var ttsSettings = TTSSettings() { didSet { saveSettings() } }
    @Published var filterRules: [FilterRule] = FilterRule.defaults { didSet { saveSettings() } }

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
        var tts: TTSSettings
        var rules: [FilterRule]
    }

    var fontsDir: URL { documentsDir.appendingPathComponent("Fonts", isDirectory: true) }
    var assetsDir: URL { documentsDir.appendingPathComponent("ReaderAssets", isDirectory: true) }

    init() {
        try? fm.createDirectory(at: booksDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        loadLibrary()
        loadSettings()
        // 启动清理过期已播音频缓存（保留天数见 TTS 设置，D-32）
        TTSAudioCache.prune(days: ttsSettings.audioCacheDays)
        registerCustomFonts()
    }

    func bookDir(_ book: Book) -> URL {
        booksDir.appendingPathComponent(book.id.uuidString, isDirectory: true)
    }

    /// 书库占用：Books 目录递归文件大小（原书+章节缓存+页面图，D-39 设置页展示）
    func libraryDiskBytes() -> Int64 {
        guard let enumerator = fm.enumerator(
            at: booksDir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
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
        if let resolver = bundle.resolver {
            settingsResolver = resolver
        } else if let reader = bundle.reader {
            settingsResolver.global = reader // 旧版迁移：全局设置原样保留
        }
        readerPresets = bundle.presets ?? []
        shelfSettings = bundle.shelf ?? ShelfSettings()
        customFonts = bundle.customFonts ?? []
        ttsSettings = bundle.tts
        filterRules = bundle.rules
    }

    private func saveSettings() {
        let bundle = SettingsBundle(reader: settingsResolver.global,
                                    resolver: settingsResolver,
                                    presets: readerPresets,
                                    shelf: shelfSettings,
                                    customFonts: customFonts,
                                    tts: ttsSettings, rules: filterRules)
        if let data = try? JSONEncoder().encode(bundle) {
            try? data.write(to: settingsFile, options: .atomic)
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
            let url = fontsDir.appendingPathComponent(font.fileName)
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
        try? fm.removeItem(at: fontsDir.appendingPathComponent(font.fileName))
        // 已注册字体进程内无法注销，重启后不再注册；设置里引用它的书回退内置字体
    }

    /// 保存背景图到沙盒，返回文件名
    func saveBackgroundImage(data: Data) throws -> String {
        guard UIImage(data: data) != nil else { throw AssetError.imageUnreadable }
        let fileName = UUID().uuidString + ".jpg"
        // 统一转 JPEG 控体积；转不了就存原数据
        let stored = UIImage(data: data)?.jpegData(compressionQuality: 0.85) ?? data
        try stored.write(to: assetsDir.appendingPathComponent(fileName), options: .atomic)
        return fileName
    }

    func backgroundImageURL(name: String) -> URL {
        assetsDir.appendingPathComponent(name)
    }

    func deleteBackgroundImage(name: String) {
        try? fm.removeItem(at: assetsDir.appendingPathComponent(name))
    }
}
