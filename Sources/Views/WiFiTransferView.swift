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
                    Text("开启后，同一 WiFi 下的电脑/手机浏览器打开下面地址即可上传书籍到书架。服务无鉴权，仅限可信局域网使用；离开本页自动关闭。")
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
                            Text("浏览器输入地址或扫码打开上传页，可多选文件。")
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
