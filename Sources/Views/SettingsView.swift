import SwiftUI

/// 设置页：Azure 入口与开关、格式支持标签、数据占用与版本（D-39 紧凑化）。
struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var showTTS = false
    @State private var audioCacheStats = TTSAudioCache.stats()
    @State private var libraryBytes: Int64 = 0

    private static let importableFormats = [
        "TXT", "EPUB", "FB2", "HTML", "PDF", "CBZ", "MOBI", "AZW", "AZW3",
        "PRC", "DOC", "DOCX", "RTF", "UMD", "CBT", "ZIP",
    ]

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("外观") {
                    Picker("外观模式", selection: $store.appearanceMode) {
                        ForEach(AppearanceMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text("跟随系统：随 iOS 深色模式自动切换，阅读页自动夜间（可在 Aa 关）。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("在线听书") {
                    Button {
                        showTTS = true
                    } label: {
                        HStack {
                            Label("合成配置与关键词过滤", systemImage: "speaker.wave.2")
                            Spacer()
                            Text(store.ttsSettings.engine == .nrs
                                 ? (store.selectedNRSConfig?.name ?? "未选配置")
                                 : (Keychain.loadAzureKey() == nil ? "Azure 未填密钥" : "Azure 已填密钥"))
                                .font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.primary)
                    Toggle("后台播放", isOn: $store.ttsSettings.backgroundPlayback)
                    Text(store.ttsSettings.backgroundPlayback
                         ? "开：切后台/锁屏继续朗读。在容器（如 LiveStore）内运行时，后台能否持续取决于宿主保活，宿主被系统挂起则会暂停。"
                         : "关：切到后台自动暂停朗读，回前台在朗读页继续。")
                        .font(.caption2).foregroundStyle(.secondary)
                    Picker("睡眠定时", selection: $store.ttsSettings.sleepMinutes) {
                        Text("不定时").tag(0)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("60 分钟").tag(60)
                    }
                }
                Section("格式支持") {
                    FlowLayout(spacing: 5) {
                        ForEach(Self.importableFormats, id: \.self) { format in
                            Text(format)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.14),
                                            in: Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                    Text("部分支持：CBR/RAR 仅不压缩条目 · CHM LZX 实验性 · DJVU 的 JPEG/G4 层不支持。DRM 书无法打开，扫描版 PDF 不做 OCR，解不了会说明原因。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("数据与关于") {
                    LabeledContent("书库",
                                   value: "\(store.books.count) 本 · \(byteText(libraryBytes))")
                    HStack {
                        Text("朗读音频缓存")
                        Spacer()
                        Text("\(audioCacheStats.count) 个 · \(byteText(audioCacheStats.bytes))")
                            .foregroundStyle(.secondary)
                        Button("清除") {
                            TTSAudioCache.clearAll()
                            audioCacheStats = TTSAudioCache.stats()
                        }
                        .disabled(audioCacheStats.count == 0)
                    }
                    LabeledContent("导入字体", value: "\(store.customFonts.count) 个")
                    LabeledContent("版本", value: versionText)
                    Text("书与设置只存本机沙盒；Azure 密钥只存 Keychain。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .denseSettingsForm()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showTTS) {
                TTSView(chapter: nil, onPlayChapter: nil)
            }
            .onChange(of: store.ttsSettings.backgroundPlayback) { _, _ in
                ttsPlayer.updateSettings(store.ttsSettings, nrsConfig: store.selectedNRSConfig)
            }
            .onAppear {
                audioCacheStats = TTSAudioCache.stats()
                libraryBytes = store.libraryDiskBytes()
            }
        }
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
