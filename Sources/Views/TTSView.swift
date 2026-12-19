import SwiftUI
import UIKit

/// Azure 朗读面板：配置 / 关键词过滤 / 测试区 / 六档停顿 / SSML 预览 / 播放控制。
struct TTSView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss

    /// 当前章节（从阅读页打开时传入，用于「朗读本章」与 SSML 预览正文）
    var chapter: Chapter?
    var onPlayChapter: (() -> Void)?

    @State private var keyDraft = ""
    @State private var hasSavedKey = Keychain.loadAzureKey() != nil
    @State private var testText = "桥洞里的灯还亮着，本章完，求推荐票。淼淼站在雾里，听见远处有钟声。"
    @State private var showAddRule = false
    @State private var copied = false

    private var testResult: FilterPipeline.Result {
        FilterPipeline.apply(testText, rules: store.filterRules)
    }

    private var ssmlPreview: String {
        let paragraphs = testResult.text.isEmpty ? [] : [testResult.text]
        return SSMLBuilder.build(title: chapter?.title, paragraphs: paragraphs,
                                 settings: store.ttsSettings)
    }

    var body: some View {
        NavigationStack {
            Form {
                playbackSection
                azureSection
                filterSection
                testSection
                pauseSection
                ssmlSection
            }
            .navigationTitle("Azure 朗读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddRule) {
                AddRuleView { rule in store.filterRules.append(rule) }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - 播放

    @ViewBuilder
    private var playbackSection: some View {
        Section {
            if let chapter, !chapter.paragraphs.isEmpty, let onPlayChapter {
                HStack {
                    Button {
                        if ttsPlayer.isActive { ttsPlayer.stop() } else { onPlayChapter() }
                    } label: {
                        Label(ttsPlayer.isActive ? "停止朗读" : "朗读本章",
                              systemImage: ttsPlayer.isActive ? "stop.fill" : "play.fill")
                    }
                    Spacer()
                    if ttsPlayer.state == .playing || ttsPlayer.state == .paused {
                        Button(ttsPlayer.state == .paused ? "继续" : "暂停") {
                            if ttsPlayer.state == .paused { ttsPlayer.resume() } else { ttsPlayer.pause() }
                        }
                    }
                }
                statusText
            } else {
                Text("在阅读页打开朗读面板即可朗读本章；此处可先配好密钥、过滤与停顿。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var statusText: some View {
        switch ttsPlayer.state {
        case .synthesizing:
            Label("合成中…", systemImage: "waveform").font(.caption).foregroundStyle(.secondary)
        case .playing, .paused:
            Text("第 \(ttsPlayer.currentSentenceIndex + 1) / \(ttsPlayer.sentences.count) 句")
                .font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.red)
        case .idle:
            EmptyView()
        }
    }

    // MARK: - Azure 配置

    private var azureSection: some View {
        Section("Azure 配置") {
            HStack {
                SecureField(hasSavedKey ? "密钥已保存（输入可覆盖）" : "订阅密钥", text: $keyDraft)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("保存") {
                    Keychain.saveAzureKey(keyDraft)
                    hasSavedKey = Keychain.loadAzureKey() != nil
                    keyDraft = ""
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if hasSavedKey {
                Button("删除已存密钥", role: .destructive) {
                    Keychain.deleteAzureKey()
                    hasSavedKey = false
                }
                .font(.caption)
            }
            Picker("区域", selection: $store.ttsSettings.region) {
                ForEach(TTSSettings.regions, id: \.self) { Text($0).tag($0) }
            }
            Picker("音色", selection: $store.ttsSettings.voice) {
                ForEach(TTSSettings.voices, id: \.id) { voice in
                    Text("\(voice.name)（\(voice.id)）").tag(voice.id)
                }
            }
            sliderRow("语速", value: $store.ttsSettings.rate, range: -50...100, unit: "%")
            sliderRow("音调", value: $store.ttsSettings.pitch, range: -50...50, unit: "%")
        }
    }

    // MARK: - 关键词过滤

    private var filterSection: some View {
        Section {
            ForEach($store.filterRules) { $rule in
                HStack(spacing: 10) {
                    Toggle("", isOn: $rule.enabled).labelsHidden()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.keyword).font(.subheadline)
                        Text(ruleDescription(rule)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .onDelete { store.filterRules.remove(atOffsets: $0) }
            Button {
                showAddRule = true
            } label: {
                Label("添加规则", systemImage: "plus")
            }
        } header: {
            Text("关键词过滤（合成前）")
        } footer: {
            Text("左滑删除规则。改读 = 以指定读音文本送合成；正则规则支持 $1 引用。")
        }
    }

    private func ruleDescription(_ rule: FilterRule) -> String {
        var text = rule.action.rawValue
        if rule.action.needsReplacement { text += " → \(rule.replacement)" }
        if rule.isRegex { text += " · 正则" }
        return text
    }

    // MARK: - 测试区

    private var testSection: some View {
        Section("过滤测试") {
            TextField("输入测试文本", text: $testText, axis: .vertical)
                .lineLimit(2...4)
            VStack(alignment: .leading, spacing: 4) {
                Text("过滤后").font(.caption).foregroundStyle(.secondary)
                Text(testResult.text.isEmpty ? "（空）" : testResult.text)
            }
            if testResult.hits.isEmpty {
                Text("无规则命中").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(testResult.hits) { hit in
                    Text("命中「\(hit.keyword)」\(hit.action.rawValue) × \(hit.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 停顿

    private var pauseSection: some View {
        Section("停顿时长") {
            pauseRow("逗号 / 顿号", value: $store.ttsSettings.pauses.comma)
            pauseRow("分号 / 冒号", value: $store.ttsSettings.pauses.semicolon)
            pauseRow("句间", value: $store.ttsSettings.pauses.sentence)
            pauseRow("省略号", value: $store.ttsSettings.pauses.ellipsis)
            pauseRow("段落", value: $store.ttsSettings.pauses.paragraph)
            pauseRow("章节标题后", value: $store.ttsSettings.pauses.title)
        }
    }

    private func pauseRow(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title).frame(width: 92, alignment: .leading)
            Slider(value: Binding(
                get: { Double(value.wrappedValue) },
                set: { value.wrappedValue = Int($0) }), in: 0...3000, step: 50)
            Text("\(value.wrappedValue)ms")
                .font(.caption).monospacedDigit().frame(width: 58, alignment: .trailing)
        }
    }

    // MARK: - SSML

    private var ssmlSection: some View {
        Section {
            Text(ssmlPreview)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
            Button {
                UIPasteboard.general.string = ssmlPreview
                copied = true
            } label: {
                Label(copied ? "已复制" : "复制 SSML", systemImage: "doc.on.doc")
            }
        } header: {
            Text("SSML 预览（正文为过滤后测试文本）")
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, unit: String) -> some View {
        HStack {
            Text(title).frame(width: 52, alignment: .leading)
            Slider(value: value, in: range, step: 5)
            Text("\(Int(value.wrappedValue))\(unit)")
                .font(.caption).monospacedDigit().frame(width: 48, alignment: .trailing)
        }
    }
}

/// 新增过滤规则
struct AddRuleView: View {
    @Environment(\.dismiss) private var dismiss
    var onAdd: (FilterRule) -> Void

    @State private var keyword = ""
    @State private var action: FilterAction = .delete
    @State private var replacement = ""
    @State private var isRegex = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("关键词", text: $keyword)
                    .autocorrectionDisabled()
                Picker("动作", selection: $action) {
                    ForEach(FilterAction.allCases) { Text($0.rawValue).tag($0) }
                }
                if action.needsReplacement {
                    TextField(action == .pronounce ? "读音文本" : "替换为", text: $replacement)
                        .autocorrectionDisabled()
                }
                Toggle("正则表达式", isOn: $isRegex)
            }
            .navigationTitle("添加规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        onAdd(FilterRule(keyword: keyword, action: action,
                                         replacement: replacement, isRegex: isRegex))
                        dismiss()
                    }
                    .disabled(keyword.isEmpty
                              || (action.needsReplacement && replacement.isEmpty))
                }
            }
        }
        .presentationDetents([.medium])
    }
}
