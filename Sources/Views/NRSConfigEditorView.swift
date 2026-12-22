import SwiftUI

/// 听书配置 UI 编辑器（D-63）：表单编辑自有格式字段，
/// 与手动粘贴 JSON 并列。新建/编辑同一页；保存校验逐条提示；
/// 试听用草稿配置直接合成一句验证，不必先保存。
struct NRSConfigEditorView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss

    @State private var draft: NRSConfigDraft
    @State private var showErrors = false
    @State private var previewMessage: String?
    @State private var confirmInterruptPreview = false

    private static let placeholders =
        ["{{text}}", "{{voice}}", "{{rate}}", "{{pitch}}", "{{volume}}"]

    init(config: NRSConfig?) {
        _draft = State(initialValue: config.map(NRSConfigDraft.init)
                       ?? NRSConfigDraft())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("名称", text: $draft.name)
                    TextField("分组（可空）", text: $draft.group)
                }
                voicesSection
                ForEach($draft.steps) { $step in
                    stepSection(step: $step)
                }
                Section {
                    Button {
                        draft.steps.append(NRSConfigDraft.Step())
                    } label: {
                        Label("添加请求步", systemImage: "plus.circle")
                    }
                    Button {
                        preview()
                    } label: {
                        Label("试听验证", systemImage: "play.circle")
                    }
                    if let previewMessage {
                        Text(previewMessage)
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text("占位：{{text}} 句文本、{{voice}} 选定音色、{{rate}}/{{pitch}}/{{volume}} App 语速/音调/音量。params 值旁菜单可快捷插入。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .denseSettingsForm()
            .navigationTitle(draft.id == nil ? "新建听书配置" : "编辑听书配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
            .alert("试听会打断正在朗读的内容", isPresented: $confirmInterruptPreview) {
                Button("取消", role: .cancel) {}
                Button("打断并试听", role: .destructive) { startPreview() }
            } message: {
                Text("当前朗读会被停止且不自动恢复。")
            }
            .alert("还不能保存", isPresented: $showErrors) {
                Button("好", role: .cancel) {}
            } message: {
                Text(draft.validationErrors.joined(separator: "\n"))
            }
        }
        .presentationDetents([.large])
        .onChange(of: ttsPlayer.state) { _, newState in
            guard ttsPlayer.isPreviewPlayback || previewMessage != nil
            else { return }
            switch newState {
            case .failed(let message):
                previewMessage = "试听失败：\(message)"
            case .playing:
                previewMessage = "试听播放中（合成成功）"
            default:
                break
            }
        }
    }

    private var voicesSection: some View {
        Section("音色列表") {
            // 音色 id=name，编辑中空名/重名会撞 ForEach 身份，
            // 按下标绑定
            ForEach(Array(draft.voices.enumerated()), id: \.offset) { index, _ in
                HStack {
                    TextField("音色标识", text: $draft.voices[index].name)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("展示名", text: $draft.voices[index].display)
                    Button(role: .destructive) {
                        draft.voices.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button {
                draft.voices.append(NRSVoice(name: "", display: ""))
            } label: {
                Label("添加音色", systemImage: "plus.circle")
            }
            Text("配置带音色表时听书页可切换音色，params 里用 {{voice}} 占位。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func stepSection(step: Binding<NRSConfigDraft.Step>) -> some View {
        let index = draft.steps.firstIndex { $0.id == step.wrappedValue.id } ?? 0
        Section("请求步 \(index + 1)") {
            Picker("方法", selection: step.isGET) {
                Text("GET").tag(true)
                Text("POST").tag(false)
            }
            .pickerStyle(.segmented)
            TextField("URL", text: step.url)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            kvRows(title: "params", rows: step.params,
                   placeholderInsert: true)
            kvRows(title: "headers", rows: step.headers,
                   placeholderInsert: false)
            TextField("playData（响应即音频填 ResponseData）",
                      text: step.playData)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            VStack(alignment: .leading, spacing: 4) {
                Text("原始请求体模板（可空，SSML 等；填了则 POST 体用它）")
                    .font(.caption2).foregroundStyle(.secondary)
                TextEditor(text: step.bodyTemplate)
                    .font(.caption.monospaced())
                    .frame(minHeight: 60)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                placeholderButtons { step.bodyTemplate.wrappedValue += $0 }
            }
            if draft.steps.count > 1 {
                Button(role: .destructive) {
                    draft.steps.removeAll { $0.id == step.wrappedValue.id }
                } label: {
                    Label("删除此步", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func kvRows(title: String,
                        rows: Binding<[NRSConfigDraft.KV]>,
                        placeholderInsert: Bool) -> some View {
        Text(title).font(.caption).foregroundStyle(.secondary)
        ForEach(rows) { $kv in
            HStack(spacing: 6) {
                TextField("键", text: $kv.key)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(maxWidth: 110)
                TextField("值", text: $kv.value)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if placeholderInsert {
                    Menu {
                        ForEach(Self.placeholders, id: \.self) { ph in
                            Button(ph) { kv.value += ph }
                        }
                    } label: {
                        Image(systemName: "curlybraces")
                    }
                }
                Button(role: .destructive) {
                    rows.wrappedValue.removeAll { $0.id == kv.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
            }
        }
        Button {
            rows.wrappedValue.append(NRSConfigDraft.KV())
        } label: {
            Label("添加\(title)项", systemImage: "plus.circle")
                .font(.caption)
        }
    }

    private func placeholderButtons(insert: @escaping (String) -> Void)
        -> some View {
        HStack(spacing: 6) {
            ForEach(Self.placeholders, id: \.self) { ph in
                Button(ph) { insert(ph) }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func save() {
        guard draft.validationErrors.isEmpty else {
            showErrors = true
            return
        }
        store.upsertNRSConfig(draft.build())
        dismiss()
    }

    /// 试听验证：校验过后用草稿配置合成一句（不保存）。
    /// 审计 D-64：正在朗读时试听会 stop 掉整章且清续章/
    /// 睡眠回调，先确认不静默打断。
    private func preview() {
        guard draft.validationErrors.isEmpty else {
            previewMessage = draft.validationErrors.first
            return
        }
        if ttsPlayer.isActive, !ttsPlayer.isPreviewPlayback {
            confirmInterruptPreview = true
            return
        }
        startPreview()
    }

    private func startPreview() {
        previewMessage = "试听合成中…"
        var settings = store.ttsSettings
        settings.engine = .nrs
        ttsPlayer.play(sentences: ["你好，这是听书配置试听。"],
                       settings: settings, title: "配置试听",
                       nrsConfig: draft.build(), isPreview: true)
    }
}
