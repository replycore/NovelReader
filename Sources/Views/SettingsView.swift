import SwiftUI

/// 设置页：朗读相关开关与格式支持说明。
struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showTTS = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Azure 在线合成") {
                    Button {
                        showTTS = true
                    } label: {
                        HStack {
                            Label("合成配置与关键词过滤", systemImage: "speaker.wave.2")
                            Spacer()
                            Text(Keychain.loadAzureKey() == nil ? "未填密钥" : "已填密钥")
                                .font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(.primary)
                    Toggle("后台播放", isOn: $store.ttsSettings.backgroundPlayback)
                    Picker("睡眠定时", selection: $store.ttsSettings.sleepMinutes) {
                        Text("不定时").tag(0)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("60 分钟").tag(60)
                    }
                }
                Section("格式支持") {
                    LabeledContent("可导入",
                                   value: "TXT · EPUB · FB2 · HTML · PDF · CBZ · MOBI · AZW/AZW3 · PRC · DOC/DOCX · RTF · UMD · CBT · ZIP")
                    LabeledContent("部分支持",
                                   value: "CBR/RAR（仅不压缩条目）· CHM（LZX 实验性解码，未经真实样本验证）· DJVU（文本层 TXTa/TXTz + JB2/IW44 页面图；JPEG/G4 层暂不支持）")
                    Text("带 DRM 保护的书无法打开。扫描版 PDF（图片）不做 OCR。解不了的文件会说明具体原因。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("关于") {
                    LabeledContent("版本", value: "0.6.0（第六波，本地未出包）")
                    Text("书与设置只存本机沙盒；Azure 密钥只存 Keychain。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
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
        }
    }
}
