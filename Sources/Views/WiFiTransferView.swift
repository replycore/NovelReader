import CoreImage.CIFilterBuiltins
import SwiftUI

/// WiFi 传书页（第十二波 D-50）：服务默认关，手动开启后同局域网
/// 浏览器打开地址（或扫二维码）上传，离开页面自动关。
struct WiFiTransferView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var server = WiFiTransferServer()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("WiFi 传书服务", isOn: Binding(
                        get: { server.isRunning || server.isStarting },
                        set: { $0 ? server.start() : server.stop() }))
                    Text("开启后，同一 WiFi 下的电脑/手机浏览器打开下面地址即可上传书籍，并管理书架（下载原书、改书名/作者、删除）。服务无鉴权，局域网内任何设备都能操作，仅限可信局域网使用；离开本页自动关闭。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if server.isRunning || server.isStarting {
                    Section("传书地址") {
                        if let address = server.address {
                            Text(address)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                            if let qr = Self.qrImage(for: address) {
                                HStack {
                                    Spacer()
                                    Image(uiImage: qr)
                                        .interpolation(.none)
                                        .resizable()
                                        .frame(width: 180, height: 180)
                                    Spacer()
                                }
                            }
                            Text("浏览器输入地址或扫码打开传书页：可多选上传，下方书架可下载/改名/删除。")
                                .font(.caption2).foregroundStyle(.secondary)
                        } else {
                            Text("取不到局域网地址，请确认已连接 WiFi 后重开服务。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let error = server.lastError {
                    Section {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                if !server.uploadedMessages.isEmpty {
                    Section("本次上传结果") {
                        ForEach(Array(server.uploadedMessages.enumerated()),
                                id: \.offset) { _, message in
                            Text(message).font(.caption)
                        }
                    }
                }
            }
            .denseSettingsForm()
            .navigationTitle("WiFi 传书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                server.onUpload = { [store] filename, data in
                    await Self.importUploaded(
                        filename: filename, data: data, store: store)
                }
                // 书架管理（D-86）：全部按书架 UUID 查书，
                // 文件路径只由 bookDir + 净化基名拼，不吃
                // 浏览器传来的任何路径
                server.onListBooks = { [store] in
                    store.books.map { book in
                        WiFiBookEntry(
                            id: book.id, title: book.title,
                            author: book.author, format: book.format,
                            sizeBytes: Self.fileSize(
                                store: store, book: book,
                                name: book.fileName),
                            currentChapter: book.currentChapter,
                            totalChapters: book.totalChapters,
                            progress: book.progress,
                            hasCover: book.customCoverFileName != nil)
                    }
                }
                server.onDownload = { [store] id in
                    guard let book = store.books.first(
                        where: { $0.id == id }),
                          let data = Self.fileData(
                            store: store, book: book,
                            name: book.fileName) else { return nil }
                    return (WiFiHTTP.downloadFilename(
                        title: book.title, format: book.format), data)
                }
                server.onCover = { [store] id in
                    guard let book = store.books.first(
                        where: { $0.id == id }),
                          let name = book.customCoverFileName
                    else { return nil }
                    return Self.fileData(store: store, book: book,
                                         name: name)
                }
                server.onDelete = { [store] id in
                    guard let book = store.books.first(
                        where: { $0.id == id }) else {
                        return "书籍不存在，可能已被删除。"
                    }
                    store.deleteBooks(ids: [id])
                    return "已删除《\(book.title)》。"
                }
                server.onEdit = { [store] id, title, author in
                    guard let book = store.books.first(
                        where: { $0.id == id }) else {
                        return "书籍不存在，可能已被删除。"
                    }
                    // 分组保持不变，只改书名/作者（D-58 校验）
                    let saved = store.updateBookInfo(
                        bookID: id, title: title, author: author,
                        groupID: book.groupID)
                    if saved {
                        let name = title.trimmingCharacters(
                            in: .whitespaces)
                        return "已保存《\(name)》。"
                    }
                    return "保存失败：书名不能为空。"
                }
            }
            .onDisappear { server.stop() }
        }
    }

    /// 上传文件落临时目录走异步导入管线（容器多书同路，
    /// 解析在后台不卡 UI，第十五波 D-54）。
    @MainActor
    private static func importUploaded(filename: String, data: Data,
                                       store: LibraryStore) async -> String {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wifi-" + UUID().uuidString,
                                    isDirectory: true)
        let temp = tempDir.appendingPathComponent(filename)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        do {
            try FileManager.default.createDirectory(
                at: tempDir, withIntermediateDirectories: true)
            try data.write(to: temp)
        } catch {
            return "\(filename)：导入失败，\(error.localizedDescription)"
        }
        let before = store.books.count
        let errors = await store.importBooksAsync(from: [temp]) { _ in }
        let imported = store.books.count - before
        if imported > 0, errors.isEmpty {
            return "\(filename)：已入架 \(imported) 本"
        }
        if imported > 0 {
            return "\(filename)：已入架 \(imported) 本，部分失败："
                + errors.joined(separator: "；")
        }
        return "\(filename)：导入失败，"
            + (errors.first ?? "未知原因")
    }

    private static func fileURL(store: LibraryStore, book: Book,
                                name: String) -> URL? {
        guard let safe = LibraryStore.safeBasename(name) else {
            return nil
        }
        return store.bookDir(book).appendingPathComponent(safe)
    }

    private static func fileSize(store: LibraryStore, book: Book,
                                 name: String) -> Int64 {
        guard let url = fileURL(store: store, book: book, name: name),
              let size = try? FileManager.default.attributesOfItem(
                atPath: url.path)[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    private static func fileData(store: LibraryStore, book: Book,
                                 name: String) -> Data? {
        guard let url = fileURL(store: store, book: book, name: name)
        else { return nil }
        return try? Data(contentsOf: url)
    }

    /// CoreImage 生成二维码（地址文本）。
    static func qrImage(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(
            by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled,
                                                  from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
