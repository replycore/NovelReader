import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 朗读面板：引擎选择（Azure 内置 / 爱阅记 .nrs 导入，D-43）/
/// 配置 / 关键词过滤 / 测试区 / 六档停顿 / SSML 预览 / 播放控制。
struct TTSView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @EnvironmentObject private var liveActivity:
        ListeningLiveActivityManager
    @Environment(\.dismiss) private var dismiss

    /// 当前章节（从阅读页打开时传入，用于「朗读本章」与 SSML 预览正文）
    var chapter: Chapter?
    /// 整章预下载（D-131）：阅读页传入书/章身份与
    /// 入队回调（count=本章起章数，返回未入队原因）；
    /// 设置/首页打开时为空，只显示汇总与删除管理
    var downloadBookID: UUID?
    var downloadChapterIndex: Int?
    var onDownloadChapters: ((Int) async -> String?)?
    var onPlayChapter: (() -> Void)?

    @ObservedObject private var downloads =
        ChapterDownloadManager.shared
    @State private var downloadMessage: String?
    @State private var showDeleteAllDownloads = false
    @State private var showDeleteChapterDownload = false
    @State private var isPreparingDownload = false

    @State private var keyDraft = ""
    @State private var hasSavedKey = Keychain.loadAzureKey() != nil
    @State private var testText = "桥洞里的灯还亮着，本章完，求推荐票。淼淼站在雾里，听见远处有钟声。"
    @State private var copied = false
    @State private var showVoicePicker = false
    @State private var showDialogueVoicePicker = false
    @State private var editingRule: FilterRule?
    @State private var inlineKeyword: [String: String] = [:]
    @State private var inlineReplacement: [String: String] = [:]
    @State private var inlineRegex: [String: Bool] = [:]
    @State private var inlineHint: [String: String] = [:]
    @State private var voiceMessage: String?
    @State private var audioCacheStats = TTSAudioCache.stats()
    @State private var showResetConfirm = false
    @State private var showNRSImporter = false
    @State private var showNRSPaste = false
    /// UI 配置编辑器（D-63）：新建 config=nil，编辑传已有
    @State private var editorTarget: EditorTarget?
    @State private var showNRSLink = false
    @State private var nrsLinkDraft = ""
    @State private var importingLink = false
    /// 配置管理分组筛选（D-78）：nil=全部，""=未分组
    @State private var configGroupFilter: String?
    /// 音色列表手动折叠（D-147）：nil=按默认口径
    /// （多音色折叠只显当前，少音色展开），手动切换后
    /// 本次页面生命周期内以手动为准，不落盘
    @State private var nrsVoiceListManualExpanded: Bool?
    @State private var offlineVoiceListManualExpanded: Bool?

    struct EditorTarget: Identifiable {
        var id = UUID()
        var config: NRSConfig?
    }
    @State private var showNRSExporter = false
    @State private var nrsExportDocument: BackupFileDocument?
    @State private var nrsPasteDraft = ""
    @State private var nrsMessage: String?
    /// 加密 .itts 待输口令：数据只留内存，口令用完即清不落盘（D-44）
    @State private var pendingITTS: (data: Data, fileName: String)?
    @State private var ittsPasswordDraft = ""
    @State private var ittsPasswordHint: String?

    private var testResult: FilterPipeline.Result {
        FilterPipeline.apply(testText, rules: store.filterRules)
    }

    private var ssmlPreview: String {
        let paragraphs = testResult.text.isEmpty ? [] : [testResult.text]
        return SSMLBuilder.build(title: chapter?.title, paragraphs: paragraphs,
                                 settings: store.ttsSettings)
    }

    var body: some View {
        // 表单/呈现/观察分组拆分（CI 类型检查超时预防），
        // 修饰符顺序与原链一致，行为零变化
        ttsObservationModifiers(NavigationStack {
            ttsPresentationModifiers(ttsForm)
        })
    }

    private var ttsForm: some View {
            Form {
                managementSection
                basicSection
                advancedListeningSection
                offlineProsodySection
                dialogueVoiceSection
                cacheSection
                downloadSection
                if store.ttsSettings.engine == .azure {
                    ssmlSection
                }
                Section {
                    Button(role: .destructive) {
                        showResetConfirm = true
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                    }
                    Text("语速/音调/六档停顿/自然听书/跨章连续/提前缓存/音频保留/睡眠定时与淡出/后台播放及听书补全项回默认；区域、音色、引擎选择、密钥与关键词过滤不动。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
    }

    private func ttsPresentationModifiers<Content: View>(_ content: Content) -> some View {
        content
                .denseSettingsForm()
                .navigationTitle("听书朗读")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
                .sheet(isPresented: $showVoicePicker) {
                    VoicePickerView(target: .narration).appAppearance()
                }
                .sheet(isPresented: $showDialogueVoicePicker) {
                    VoicePickerView(target: .dialogue).appAppearance()
                }
                .fileImporter(isPresented: $showNRSImporter,
                              allowedContentTypes: Self.nrsImportTypes) { result in
                    importNRSFile(result)
                }
                .sheet(isPresented: $showNRSPaste) {
                    nrsPasteSheet.appAppearance()
                }
                .sheet(item: $editorTarget) { target in
                    NRSConfigEditorView(config: target.config).appAppearance()
                }
                .sheet(isPresented: $showNRSLink) {
                    nrsLinkSheet.appAppearance()
                }
                .fileExporter(isPresented: $showNRSExporter,
                              document: nrsExportDocument,
                              contentType: .json,
                              defaultFilename: "听书配置.json") { result in
                    if case .failure(let error) = result {
                        nrsMessage = "导出失败：\(error.localizedDescription)"
                    }
                }
                .alert("听书配置", isPresented: Binding(
                    get: { nrsMessage != nil },
                    set: { if !$0 { nrsMessage = nil } })) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(nrsMessage ?? "")
                }
                .alert("输入 .itts 口令", isPresented: Binding(
                    get: { pendingITTS != nil },
                    set: { if !$0 { pendingITTS = nil; ittsPasswordDraft = "" } })) {
                    SecureField("口令", text: $ittsPasswordDraft)
                    Button("导入") { importPendingITTS() }
                    Button("取消", role: .cancel) {
                        pendingITTS = nil
                        ittsPasswordDraft = ""
                        ittsPasswordHint = nil
                    }
                } message: {
                    Text(ittsPasswordHint
                         ?? "此听书配置已加密，输入导出时设置的口令。口令只用于本次解密，不保存。")
                }
                .sheet(item: $editingRule) { rule in
                    RuleEditView(rule: rule) { updated in
                        if let i = store.filterRules.firstIndex(where: { $0.id == updated.id }) {
                            store.filterRules[i] = updated
                        }
                    }.appAppearance()
                }
    }

    private func ttsObservationModifiers<Content: View>(_ content: Content) -> some View {
        content
            .confirmationDialog("恢复默认朗读设置？", isPresented: $showResetConfirm,
                                titleVisibility: .visible) {
                Button("恢复默认", role: .destructive) {
                    store.ttsSettings.resetToDefaultsKeepingVoice()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("密钥与关键词过滤规则不会动。")
            }
            .presentationDetents([.large])
            .onChange(of: store.ttsSettings) { oldValue, newValue in
                // 音色/语速/音调/区域/引擎变更失效已缓存音频；缓存字符数变更按新目标补齐
                ttsPlayer.updateSettings(newValue, nrsConfig: store.selectedNRSConfig)
                // 换音色/区域/自定义名后已选风格不在支持表则自动清（审计 M2）
                if (oldValue.effectiveVoice != newValue.effectiveVoice
                    || oldValue.region != newValue.region),
                   !newValue.azureStyle.isEmpty,
                   let voice = AzureVoiceService.cached(region: newValue.region)?
                       .first(where: { $0.shortName == newValue.effectiveVoice }),
                   !voice.styleList.contains(newValue.azureStyle) {
                    store.ttsSettings.azureStyle = ""
                    voiceMessage = "当前音色不支持原情感风格，已恢复默认"
                }
            }
            .onChange(of: store.nrsConfigs) { _, _ in
                // 配置内容被同 ID 导入覆盖时，指纹变化失效已缓存音频
                ttsPlayer.updateSettings(store.ttsSettings,
                                         nrsConfig: store.selectedNRSConfig)
            }
            .onChange(of: store.filterRules) { _, _ in
                ttsPlayer.invalidateCache()
            }
            .onChange(of: store.ttsSettings.audioCacheDays) { _, days in
                // 保留天数变更立即按新天数清理（0 = 清全部）
                TTSAudioCache.prune(
                    days: days, maxMB: store.ttsSettings.audioCacheMaxMB)
                audioCacheStats = TTSAudioCache.stats()
            }
            .onChange(of: store.ttsSettings.audioCacheMaxMB) { _, maxMB in
                // 容量上限变更立即按 LRU 淘汰到上限内（D-52）
                TTSAudioCache.enforceCapacity(maxMB: maxMB)
                audioCacheStats = TTSAudioCache.stats()
            }
            .onAppear {
                audioCacheStats = TTSAudioCache.stats()
                downloads.wifiOnlyOverride =
                    store.ttsSettings.wifiOnlySynthesis
            }
            .onChange(of: store.ttsSettings.wifiOnlySynthesis) {
                _, value in
                // 下载中途开关仅 WiFi 立即生效（D-131）
                downloads.wifiOnlyOverride = value
            }
            .alert("章节下载", isPresented: Binding(
                get: { downloadMessage != nil },
                set: { if !$0 { downloadMessage = nil } })) {
                Button("好", role: .cancel) {
                    downloadMessage = nil
                }
            } message: {
                Text(downloadMessage ?? "")
            }
            .confirmationDialog(
                "删除全部已下载章节？",
                isPresented: $showDeleteAllDownloads,
                titleVisibility: .visible) {
                Button("删除全部下载", role: .destructive) {
                    downloads.deleteAll()
                    audioCacheStats = TTSAudioCache.stats()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("全部已下载音频释放占用，离线听需重新合成。")
            }
            .confirmationDialog(
                "删除本章下载？",
                isPresented: $showDeleteChapterDownload,
                titleVisibility: .visible) {
                Button("删除下载", role: .destructive) {
                    if let downloadBookID,
                       let downloadChapterIndex {
                        downloads.delete(id:
                            ChapterDownloadRecord.makeID(
                                bookID: downloadBookID,
                                chapterIndex: downloadChapterIndex))
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后该章音频释放占用，离线听需重新合成。")
            }
    }

    // MARK: - 管理 / 基本 / 高级（D-78，参考爱阅记听书页）

    /// 管理：入口行推子页，右侧显示当前值/条数
    private var managementSection: some View {
        Section("管理") {
            NavigationLink {
                configManagementPage
            } label: {
                entryRow("听书配置管理", value: currentEngineName)
            }
            NavigationLink {
                Form {
                    prosodySection
                    pauseSection
                }
                .denseSettingsForm()
                .navigationTitle("符号停顿配置")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                entryRow("符号停顿配置",
                         value: store.ttsSettings.prosody.enabled
                             ? "自然听书开" : "六档停顿")
            }
            NavigationLink {
                Form {
                    filterSection
                    testSection
                }
                .denseSettingsForm()
                .navigationTitle("关键词过滤")
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                entryRow("关键词过滤",
                         value: "\(store.filterRules.filter(\.enabled).count)"
                             + "/\(store.filterRules.count) 条启用")
            }
            NavigationLink {
                textRulesPage
            } label: {
                entryRow("替换/读音/过滤规则",
                         value: "\(store.replacementRules.count + store.pronunciationRules.count + store.paragraphSkipRules.count) 条")
            }
        }
    }

    private func entryRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var currentEngineName: String {
        switch store.ttsSettings.engine {
        case .azure: return "Azure 内置"
        case .offline: return "离线语音"
        case .nrs: return store.selectedNRSConfig?.name ?? "未选配置"
        }
    }

    /// 基本：当前引擎音色/语速/音调/音量 + 后台 + 睡眠/跨章/朗读
    @ViewBuilder
    private var basicSection: some View {
        Section("基本") {
            HStack {
                Text("朗读引擎")
                Spacer()
                Text(currentEngineName)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            if store.ttsSettings.engine == .azure {
                azureKeyRows
                azureVoiceRows
                azureSliderRows
                azureStyleRows
            } else if store.ttsSettings.engine == .offline {
                offlineVoiceRows
            } else {
                nrsVoiceListRows
                nrsEngineRows
            }
            Toggle("听书时独占音频",
                   isOn: $store.ttsSettings.exclusiveAudio)
            Text("开：朗读打断其它音频不混音。关：与其它音频混音共存。朗读中切换立即生效。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("通知混音播放（不暂停）",
                   isOn: $store.ttsSettings
                    .notificationMixPlayback)
            Text("开：Siri 通知播报时朗读不暂停，自动降低音量与播报混音，播报完恢复音量。优先于独占音频。关：播报打断朗读，播报完自动恢复。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("听书时进入全屏",
                   isOn: $store.ttsSettings.enterFullscreenOnPlay)
            Text("仅书内开始朗读时进入全屏听书；首页快速朗读不进书、不弹全屏，只显示悬浮球。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("进入听书界面直接播放",
                   isOn: $store.ttsSettings.fullscreenAutoPlay)
            Picker("全屏听书时屏幕常亮",
                   selection: $store.ttsSettings.fullscreenKeepAwake) {
                ForEach(FullscreenKeepAwake.allCases, id: \.self) {
                    Text($0.label).tag($0)
                }
            }
            Picker("系统控制界面显示内容",
                   selection: $store.ttsSettings.nowPlayingStyle) {
                ForEach(NowPlayingStyle.allCases, id: \.self) {
                    Text($0.label).tag($0)
                }
            }
            Toggle("后台播放", isOn: $store.ttsSettings.backgroundPlayback)
            playbackRows
        }
    }

    /// 听书配置管理子页：分组 chips 筛选 + 配置列表 + 导入
    private var configManagementPage: some View {
        Form {
            if !store.nrsConfigs.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            groupChip(title: "全部",
                                      selected: configGroupFilter == nil) {
                                configGroupFilter = nil
                            }
                            ForEach(NRSConfigGrouping.groups(
                                store.nrsConfigs), id: \.self) { group in
                                groupChip(
                                    title: NRSConfigGrouping.label(group),
                                    selected: configGroupFilter == group) {
                                    configGroupFilter = group
                                }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(
                        top: 4, leading: 12, bottom: 4, trailing: 12))
                }
            }
            engineSection
        }
        .denseSettingsForm()
        .navigationTitle("听书配置管理")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func groupChip(title: String, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor
                            : Color.gray.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 替换/读音/按段过滤规则子页：启停/删除；
    /// 新增与编辑（试匹配）在阅读页长按选字/段落
    private var textRulesPage: some View {
        Form {
            Section("正文替换") {
                if store.replacementRules.isEmpty {
                    Text("暂无。阅读页长按选字选「替换」添加。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.replacementRules) { rule in
                    ruleToggleRow(
                        title: "\(rule.source) → \(rule.replacement)",
                        subtitle: rule.scope == .allBooks
                            ? "全文（所有书）" : "指定书",
                        enabled: rule.enabled) { on in
                        if let i = store.replacementRules
                            .firstIndex(where: { $0.id == rule.id }) {
                            store.replacementRules[i].enabled = on
                        }
                    } onDelete: {
                        store.replacementRules
                            .removeAll { $0.id == rule.id }
                    }
                }
            }
            Section("多音字读音") {
                if store.pronunciationRules.isEmpty {
                    Text("暂无。阅读页长按选字选「读音」添加。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.pronunciationRules) { rule in
                    ruleToggleRow(
                        title: rule.summary,
                        subtitle: rule.scope == .allBooks
                            ? "全文（所有书）" : "指定书",
                        enabled: rule.enabled) { on in
                        if let i = store.pronunciationRules
                            .firstIndex(where: { $0.id == rule.id }) {
                            store.pronunciationRules[i].enabled = on
                        }
                    } onDelete: {
                        store.pronunciationRules
                            .removeAll { $0.id == rule.id }
                    }
                }
            }
            Section("按段跳过合成") {
                if store.paragraphSkipRules.isEmpty {
                    Text("暂无。阅读页长按段落选「按段过滤」添加。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.paragraphSkipRules) { rule in
                    ruleToggleRow(
                        title: rule.summary.isEmpty ? "（空规则）" : rule.summary,
                        subtitle: rule.scope == .allBooks
                            ? "全文（所有书）" : "指定书",
                        enabled: rule.enabled) { on in
                        if let i = store.paragraphSkipRules
                            .firstIndex(where: { $0.id == rule.id }) {
                            store.paragraphSkipRules[i].enabled = on
                        }
                    } onDelete: {
                        store.paragraphSkipRules
                            .removeAll { $0.id == rule.id }
                    }
                }
            }
        }
        .denseSettingsForm()
        .navigationTitle("替换/读音/过滤规则")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func ruleToggleRow(title: String, subtitle: String,
                               enabled: Bool,
                               onToggle: @escaping (Bool) -> Void,
                               onDelete: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(subtitle).font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { enabled }, set: onToggle))
                .labelsHidden()
        }
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive, action: onDelete)
        }
    }

    /// 高级（D-79 补全）：WiFi/全角/翻页/后台动作
    private var advancedListeningSection: some View {
        Section("高级") {
            Toggle("仅在 WiFi 下进行在线合成",
                   isOn: $store.ttsSettings.wifiOnlySynthesis)
            Text("开：蜂窝网络暂停在线合成并明确提示，已缓存的句子可播；离线语音不受影响。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("听书时自动过滤全角符号",
                   isOn: $store.ttsSettings.filterFullWidthSymbols)
            Text("合成前删全角装饰/运算符号、全角字母数字转半角；中文标点保留，阅读显示不受影响。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("听书时翻页，自动从当前页播放",
                   isOn: $store.ttsSettings.pageTurnAutoPlay)
            Text("朗读中翻页/翻章后从新页首段第一句重播；朗读自动跟随翻页不触发。")
                .font(.caption2).foregroundStyle(.secondary)
            Picker("后台听书暂停时",
                   selection: $store.ttsSettings.backgroundPauseAction) {
                ForEach(BackgroundPauseAction.allCases, id: \.self) {
                    Text($0.label).tag($0)
                }
            }
            Text("不操作：跟随「后台播放」开关。暂停朗读：进后台必暂停。继续朗读：进后台不暂停（容器内取决于宿主保活）。")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text("灵动岛/锁屏")
                Spacer()
                Text(liveActivity.statusText)
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            Text("朗读时显示封面+书名章名。需独立签名安装且签名工具一并签名小组件扩展；容器内运行系统不注册扩展，无法显示。状态行会写明卡在哪一环。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// 离线单独语速/音调/音量（D-125）：在线引擎时也
    /// 常显，网络降级切本地前可先调好；离线引擎时基本区
    /// 已有同组滑杆，这里不重复
    @ViewBuilder
    private var offlineProsodySection: some View {
        if store.ttsSettings.engine != .offline {
            Section("高级 · 离线语音") {
                offlineSliderRows
                Text("网络波动降级本地语音时用这组语速/音调/音量，恢复在线后用在线配置；两组互不影响，避免快慢不一致。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var offlineSliderRows: some View {
        sliderRow("离线语速", value: $store.ttsSettings.offlineRate,
                  range: -50...100, unit: "%")
        sliderRow("离线音调", value: $store.ttsSettings.offlinePitch,
                  range: -50...50, unit: "%")
        sliderRow("离线音量", value: $store.ttsSettings.offlineVolume,
                  range: -50...100, unit: "%")
    }

    /// 离线语音驱动（D-79）：系统语音列表（中文优先），
    /// 点选+星标收藏，语速/音调/音量同滑杆
    @ViewBuilder
    private var offlineVoiceRows: some View {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .sorted {
                let a = $0.language.hasPrefix("zh")
                let b = $1.language.hasPrefix("zh")
                if a != b { return a }
                return $0.name < $1.name
            }
        if voices.isEmpty {
            Text("系统没有可用离线语音，请在 iOS 设置-辅助功能-朗读内容里下载语音。")
                .font(.caption2).foregroundStyle(.orange)
        } else {
            voiceListHeader(
                currentDisplay: voices.first {
                    $0.identifier
                        == store.ttsSettings.offlineVoiceID
                }?.name ?? "系统中文默认",
                count: voices.count,
                expanded: VoiceListCollapsePolicy.isExpanded(
                    manual: offlineVoiceListManualExpanded,
                    count: voices.count)) {
                withAnimation {
                    offlineVoiceListManualExpanded =
                        !VoiceListCollapsePolicy.isExpanded(
                            manual:
                                offlineVoiceListManualExpanded,
                            count: voices.count)
                }
            }
        }
        if VoiceListCollapsePolicy.isExpanded(
            manual: offlineVoiceListManualExpanded,
            count: voices.count) {
        ForEach(voices, id: \.identifier) { voice in
            HStack(spacing: 6) {
                Button {
                    store.ttsSettings.offlineVoiceID = voice.identifier
                } label: {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(voice.name).foregroundStyle(.primary)
                            Text(voice.language)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.ttsSettings.offlineVoiceID
                            == voice.identifier {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .buttonStyle(.plain)
                favoriteStar(FavoriteVoice(
                    engine: .offline, configID: nil,
                    voiceName: voice.identifier,
                    display: voice.name))
            }
        }
        }
        Text("离线语音用系统合成，无需网络与密钥；过滤/停顿/按段跳过照常生效，睡眠淡出对系统合成器不生效。未选音色用系统中文默认语音。语速/音调/音量为离线单独配置，与在线合成互不影响。")
            .font(.caption2).foregroundStyle(.secondary)
        offlineSliderRows
        Button {
            previewVoice()
        } label: {
            Label("试听离线语音", systemImage: "play.circle")
        }
    }

    // MARK: - 播放

    @ViewBuilder
    private var playbackRows: some View {
            Toggle("跨章连续朗读", isOn: $store.ttsSettings.continuousChapter)
            Text("开：本章播完等章节停顿后自动朗读下一章，阅读页同步翻章；最后一章停。关：只读本章。")
                .font(.caption2).foregroundStyle(.secondary)
            Picker("睡眠定时", selection: $store.ttsSettings.sleepMinutes) {
                Text("不定时").tag(0)
                Text("15 分钟").tag(15)
                Text("30 分钟").tag(30)
                Text("60 分钟").tag(60)
            }
            Picker("按章睡眠", selection: $store.ttsSettings.sleepChapters) {
                Text("不按章停").tag(0)
                Text("播完 1 章停").tag(1)
                Text("播完 2 章停").tag(2)
                Text("播完 3 章停").tag(3)
                Text("播完 5 章停").tag(5)
                Text("播完 10 章停").tag(10)
            }
            Text("与分钟睡眠定时并列，任一先到先停；设了按章停会连播到该章数（手动重播重新计数）。朗读中改停顿/韵律/过滤规则：已规划的段后停顿与切句下章生效，音频缓存立即失效重合成。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("睡眠定时淡出",
                   isOn: $store.ttsSettings.sleepFadeEnabled)
            Text("默认开，只在设了睡眠定时时触发：分钟定时最后 30 秒音量渐弱再停；按章停无法预知整章时长，在最后一句最后至多 5 秒渐弱。手动停止立即停不淡出，暂停时冻结淡出、继续后按剩余时间重排。")
                .font(.caption2).foregroundStyle(.secondary)
            if let chapter, !chapter.paragraphs.isEmpty, let onPlayChapter {
                HStack {
                    Button {
                        if ttsPlayer.isActive { ttsPlayer.stopAndClearCallbacks() } else { onPlayChapter() }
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

    @ViewBuilder
    private var statusText: some View {
        switch ttsPlayer.state {
        case .synthesizing:
            Label("合成中…", systemImage: "waveform").font(.caption).foregroundStyle(.secondary)
        case .playing, .paused:
            // 窗口口径（D-52）：已缓存/规划窗口句、已备/窗口字
            VStack(alignment: .leading, spacing: 4) {
                Text("第 \(ttsPlayer.currentSentenceIndex + 1) / \(ttsPlayer.sentences.count) 句"
                     + " · 已缓存 \(ttsPlayer.cacheProgress.cachedSentences)/\(ttsPlayer.cacheProgress.plannedSentences) 句"
                     + (ttsPlayer.cacheProgress.plannedChars > 0
                        ? " · 已备 \(ttsPlayer.cacheProgress.cachedAheadChars)/\(ttsPlayer.cacheProgress.plannedChars) 字"
                        : ""))
                    .font(.caption).foregroundStyle(.secondary)
                // 降级状态可点立即重试（D-157）
                FallbackRetryStatusView(player: ttsPlayer)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.red)
        case .idle:
            EmptyView()
        }
    }

    // MARK: - 引擎选择（D-43）

    /// .nrs/.itts 无系统 UTType，按扩展名构造；同收 .json 与 zip
    private static var nrsImportTypes: [UTType] {
        [UTType(filenameExtension: "nrs") ?? .data,
         UTType(filenameExtension: "itts") ?? .data,
         .json, .zip, .plainText]
    }

    @ViewBuilder
    private var engineSection: some View {
        Section("在线语音库") {
            engineRow(title: "Azure 内置", subtitle: "微软在线合成，自备密钥",
                      selected: store.ttsSettings.engine == .azure) {
                store.ttsSettings.engine = .azure
            }
            engineRow(title: "离线语音驱动",
                      subtitle: "系统语音，无需网络与密钥",
                      selected: store.ttsSettings.engine == .offline) {
                store.ttsSettings.engine = .offline
            }
            ForEach(NRSConfigGrouping.filtered(store.nrsConfigs,
                          group: configGroupFilter)) { config in
                engineRow(title: config.name,
                          subtitle: configSubtitle(config),
                          selected: store.ttsSettings.engine == .nrs
                              && store.ttsSettings.nrsConfigID == config.id) {
                    store.ttsSettings.engine = .nrs
                    store.ttsSettings.nrsConfigID = config.id
                }
                .swipeActions(edge: .leading) {
                    Button("编辑") {
                        editorTarget = EditorTarget(config: config)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("删除", role: .destructive) {
                        store.deleteNRSConfig(id: config.id)
                    }
                }
            }
            engineImportRows
        }
    }

    @ViewBuilder
    private var engineImportRows: some View {
        Button {
            showNRSImporter = true
        } label: {
            Label("导入听书配置（.nrs/.itts）", systemImage: "square.and.arrow.down")
        }
        Button {
            showNRSPaste = true
        } label: {
            Label("粘贴配置 JSON 导入", systemImage: "doc.on.clipboard")
        }
        Button {
            editorTarget = EditorTarget(config: nil)
        } label: {
            Label("新建配置（UI）", systemImage: "slider.horizontal.3")
        }
        Button {
            showNRSLink = true
        } label: {
            Label("从导入链接添加", systemImage: "link")
        }
        Text("已有配置左滑可编辑。导入链接支持爱阅记 iReadNote://、阅读 legado:// 一键导入链接与配置直链（如 tts.yfi.moe 生成的链接）。")
            .font(.caption2).foregroundStyle(.secondary)
        Text("兼容爱阅记在线语音库配置（.nrs JSON / .itts 加密包，加密包导入时输口令）：导入后点选为当前引擎，过滤/停顿/提前缓存照常生效；语速音调由配置自身参数决定。")
            .font(.caption2).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var nrsVoiceListRows: some View {
        if store.ttsSettings.engine == .nrs,
           let config = store.selectedNRSConfig,
           !config.voiceList.isEmpty {
            // 导入配置音色列表（D-74）：点选+星标收藏，
            // 收藏后悬浮球面板可快捷切换。D-147 可手动
            // 折叠：折叠只显当前音色，展开选/收藏
            voiceListHeader(
                currentDisplay: config.voiceList.first {
                    $0.name == config.effectiveVoiceName(
                        selected: store.ttsSettings
                            .nrsVoiceByConfigID[config.id])
                }?.display,
                count: config.voiceList.count,
                expanded: VoiceListCollapsePolicy.isExpanded(
                    manual: nrsVoiceListManualExpanded,
                    count: config.voiceList.count)) {
                withAnimation {
                    nrsVoiceListManualExpanded =
                        !VoiceListCollapsePolicy.isExpanded(
                            manual: nrsVoiceListManualExpanded,
                            count: config.voiceList.count)
                }
            }
            if VoiceListCollapsePolicy.isExpanded(
                manual: nrsVoiceListManualExpanded,
                count: config.voiceList.count) {
            ForEach(config.voiceList) { voice in
                HStack(spacing: 6) {
                    Button {
                        store.ttsSettings
                            .nrsVoiceByConfigID[config.id] = voice.name
                    } label: {
                        HStack(spacing: 6) {
                            Text(voice.display)
                                .foregroundStyle(.primary)
                            Spacer()
                            if config.effectiveVoiceName(
                                selected: store.ttsSettings
                                    .nrsVoiceByConfigID[config.id])
                                == voice.name {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    favoriteStar(FavoriteVoice(
                        engine: .nrs, configID: config.id,
                        voiceName: voice.name,
                        display: voice.display))
                }
            }
            }
        }
    }

    /// 音色列表折叠头（D-147）：左「音色」，右当前
    /// 音色摘要+展开/折叠箭头，整行点按手动切换
    private func voiceListHeader(
        currentDisplay: String?, count: Int,
        expanded: Bool,
        toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text("音色").foregroundStyle(.primary)
                Spacer()
                Text(VoiceListCollapsePolicy.summary(
                    currentDisplay: currentDisplay,
                    count: count))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: expanded
                      ? "chevron.up" : "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded
            ? "折叠音色列表" : "展开音色列表")
        .accessibilityValue(VoiceListCollapsePolicy.summary(
            currentDisplay: currentDisplay, count: count))
    }

    @ViewBuilder
    private var nrsEngineRows: some View {
        if store.ttsSettings.engine == .nrs {
            // 通用占位映射：配置带 @json:/{{}} 占位或空
            // rate/pitch/volume 时吃这里的设置；固定值不吃
            sliderRow("语速", value: $store.ttsSettings.rate,
                      range: -50...100, unit: "%")
            sliderRow("音调", value: $store.ttsSettings.pitch,
                      range: -50...50, unit: "%")
            sliderRow("音量", value: $store.ttsSettings.volume,
                      range: -50...100, unit: "%")
            if let config = store.selectedNRSConfig {
                Button {
                    do {
                        nrsExportDocument = BackupFileDocument(
                            data: try config.exportData())
                        showNRSExporter = true
                    } catch {
                        nrsMessage = "导出失败：\(error.localizedDescription)"
                    }
                } label: {
                    Label("导出当前配置（自有格式 JSON）",
                          systemImage: "square.and.arrow.up")
                }
                Text("导出为 NovelReader 自有格式，可再导入本应用；配置含访问凭据时导出文件同样含凭据，请勿外发。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    previewVoice()
                } label: {
                    Label("试听当前配置", systemImage: "play.circle")
                }
                if let voiceMessage {
                    Text(voiceMessage).font(.caption).foregroundStyle(.red)
                }
            }
            if let config = store.selectedNRSConfig,
               let loginUrl = config.loginUrl, !loginUrl.isEmpty {
                Text("此配置带登录地址，若合成报未登录，需先在爱阅记里登录该来源。")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
    }

    /// 星标收藏按钮（D-74）：收藏/取消收藏音色
    private func favoriteStar(_ favorite: FavoriteVoice) -> some View {
        let favored = store.ttsSettings.isFavoriteVoice(
            engine: favorite.engine, configID: favorite.configID,
            voiceName: favorite.voiceName)
        return Button {
            store.ttsSettings.toggleFavoriteVoice(favorite)
        } label: {
            Image(systemName: favored ? "star.fill" : "star")
                .foregroundStyle(favored ? Color.orange : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(favored ? "取消收藏音色" : "收藏音色")
    }

    private func engineRow(title: String, subtitle: String, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).foregroundStyle(.primary).lineLimit(1)
                    Text(subtitle).font(.caption2)
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private func configSubtitle(_ config: NRSConfig) -> String {
        var parts: [String] = []
        if let group = config.group { parts.append(group) }
        parts.append("\(config.handles.count) 步请求")
        if !config.voiceList.isEmpty {
            parts.append("\(config.voiceList.count) 个音色")
        }
        if let host = config.handles.first.flatMap({ URL(string: $0.url)?.host }) {
            parts.append(host)
        }
        if let source = config.sourceFileName { parts.append(source) }
        return parts.joined(separator: " · ")
    }

    private func importNRSFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            nrsMessage = "导入失败：\(error.localizedDescription)"
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                nrsMessage = "导入失败：\(error.localizedDescription)"
                return
            }
            do {
                try performImport(data: data, fileName: url.lastPathComponent,
                                  password: nil)
            } catch ITTSArchiveError.passwordRequired {
                // 加密 .itts：留数据在内存，弹口令框（D-44）
                pendingITTS = (data: data, fileName: url.lastPathComponent)
                ittsPasswordHint = nil
            } catch {
                nrsMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    private func importPendingITTS() {
        guard let pending = pendingITTS else { return }
        let password = ittsPasswordDraft
        ittsPasswordDraft = ""
        do {
            try performImport(data: pending.data, fileName: pending.fileName,
                              password: password)
            pendingITTS = nil
            ittsPasswordHint = nil
        } catch ITTSArchiveError.wrongPassword {
            // 口令错：保留待导入数据，提示后可重试
            ittsPasswordHint = "口令不对，请核对后重试。口令只用于本次解密，不保存。"
            // alert 已随按钮关闭，重新呈现
            let retry = pending
            pendingITTS = nil
            DispatchQueue.main.async { pendingITTS = retry }
        } catch {
            pendingITTS = nil
            ittsPasswordHint = nil
            nrsMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    /// 粘贴 JSON 导入（与文件导入同管线）：整段配置 JSON
    /// 粘进来即可，含 token 的配置只存本机沙盒不外发。
    private var nrsPasteSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text("把爱阅记听书配置的完整 JSON 粘贴到下面，导入后在引擎列表点选。配置含访问凭据时只保存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $nrsPasteDraft)
                    .font(.caption.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .stroke(.quaternary))
            }
            .padding()
            .navigationTitle("粘贴配置 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showNRSPaste = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { importPastedNRS() }
                        .disabled(nrsPasteDraft.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var nrsLinkSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text("粘贴一键导入链接或配置直链，抓取配置后自动导入（爱阅记/阅读/自有格式均可）。链接含凭据时只保存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("iReadNote://… 或 legado://… 或 https://…",
                          text: $nrsLinkDraft, axis: .vertical)
                    .lineLimit(2...4)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                if importingLink {
                    Label("抓取配置中…", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("从导入链接添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showNRSLink = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { importFromLink(nrsLinkDraft) }
                        .disabled(importingLink
                            || nrsLinkDraft.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// 导入链接抓取（D-63）：解析出配置直链后下载 JSON
    /// 走同一导入管线；SSRF/大小/超时防护见 NRSImportLink.fetch。
    private func importFromLink(_ text: String) {
        guard let url = NRSImportLink.resolve(text) else {
            nrsMessage = "导入失败：不是可识别的导入链接（支持 iReadNote://、legado:// 与 https 配置直链）"
            showNRSLink = false
            return
        }
        importingLink = true
        Task {
            defer { importingLink = false }
            do {
                // 无 cookie/重定向校验/流式限大小（审计 D-64）
                let data = try await NRSImportLink.fetch(url)
                try performImport(data: data, fileName: "导入链接",
                                  password: nil)
                nrsLinkDraft = ""
                showNRSLink = false
            } catch {
                showNRSLink = false
                nrsMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    private func importPastedNRS() {
        let text = nrsPasteDraft.trimmingCharacters(
            in: .whitespacesAndNewlines)
        // 粘贴的也可能是导入链接（D-63）
        if NRSImportLink.resolve(text) != nil {
            showNRSPaste = false
            nrsPasteDraft = ""
            importFromLink(text)
            return
        }
        do {
            try performImport(data: Data(text.utf8),
                              fileName: "粘贴导入", password: nil)
            nrsPasteDraft = ""
            showNRSPaste = false
        } catch {
            // 失败保留粘贴内容可改，错误走统一提示
            showNRSPaste = false
            nrsMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func performImport(data: Data, fileName: String,
                               password: String?) throws {
        // 同 ID 覆盖不静默（审计 D-64）：提示被覆盖的已有配置
        let existingIDs = Set(store.nrsConfigs.map(\.id))
        let imported = try store.importNRSConfigs(
            data: data, sourceFileName: fileName, password: password)
        let overwritten = imported.filter { existingIDs.contains($0.id) }
        // 显式类型拆分（CI 类型检查超时）：拼接分步成型
        let importedNames: String = imported.map(\.name)
            .joined(separator: "、")
        let overwrittenNames: String = overwritten.map(\.name)
            .joined(separator: "、")
        let overwrittenNote: String = overwritten.isEmpty ? ""
            : "其中同 ID 已覆盖原有配置：" + overwrittenNames + "。"
        let message: String = "已导入 \(imported.count) 个听书配置："
            + importedNames + "。点选即可设为当前引擎。" + overwrittenNote
        nrsMessage = message
    }

    // MARK: - Azure 配置

    @ViewBuilder
    private var azureKeyRows: some View {
        HStack {
            SecureField(hasSavedKey ? "密钥已保存（输入可覆盖）" : "订阅密钥", text: $keyDraft)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("保存") {
                // 保存失败明示（D-81）：旧实现不查状态，
                // 容器签名形态下 Add 失败也假装已存
                switch Keychain.saveAzureKey(keyDraft) {
                case .saved:
                    hasSavedKey = Keychain.loadAzureKey() != nil
                    keyDraft = ""
                    nrsMessage = hasSavedKey ? nil
                        : "密钥保存后读不回，请重试"
                case .failed(let status):
                    hasSavedKey = Keychain.loadAzureKey() != nil
                    nrsMessage = "密钥保存失败（Keychain 状态 \(status)），"
                        + "未保存成功，请重试；反复失败多为容器签名形态问题"
                }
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
    }

    @ViewBuilder
    private var azureVoiceRows: some View {
        Picker("区域", selection: $store.ttsSettings.region) {
            ForEach(TTSSettings.regions, id: \.self) { Text($0).tag($0) }
        }
        Button {
            showVoicePicker = true
        } label: {
            HStack {
                Text("音色")
                Spacer()
                Text(currentVoiceLabel).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
        TextField("自定义音色名（高级，留空用所选）",
                  text: $store.ttsSettings.customVoiceName)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(.caption)
        HStack {
            Button {
                previewVoice()
            } label: {
                Label("试听", systemImage: "play.circle")
            }
            if let voiceMessage {
                Text(voiceMessage).font(.caption).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var azureSliderRows: some View {
        sliderRow("语速", value: $store.ttsSettings.rate, range: -50...100, unit: "%")
        // 倍速快捷档（D-55）：与滑杆同一 rate 字段
        HStack(spacing: 6) {
            ForEach(SpeechRatePreset.all, id: \.label) { preset in
                Button(preset.label) {
                    store.ttsSettings.rate = preset.rate
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .tint(SpeechRatePreset.isSelected(
                    rate: store.ttsSettings.rate,
                    preset: preset.rate) ? .accentColor : .secondary)
            }
        }
        sliderRow("音调", value: $store.ttsSettings.pitch, range: -50...50, unit: "%")
        sliderRow("音量", value: $store.ttsSettings.volume, range: -50...100, unit: "%")
    }

    /// 对话多音色（第十四波 D-53）：旁白/对话分音色，
    /// 仅 Azure；导入引擎明确不支持不假装
    @ViewBuilder
    private var dialogueVoiceSection: some View {
        Section("高级 · 对话多音色") {
            Toggle("对话单独音色",
                   isOn: $store.ttsSettings.dialogueVoiceEnabled)
            if store.ttsSettings.engine != .azure {
                Text(store.ttsSettings.engine == .offline
                     ? "当前是离线语音引擎，对话多音色不支持；切回 Azure 后生效。"
                     : "当前是导入听书配置引擎，音色由配置决定，对话多音色不支持；切回 Azure 后生效。")
                    .font(.caption2).foregroundStyle(.orange)
            } else if store.ttsSettings.dialogueVoiceEnabled {
                Button {
                    showDialogueVoicePicker = true
                } label: {
                    HStack {
                        Text("对话音色")
                        Spacer()
                        Text(voiceLabel(store.ttsSettings.dialogueVoice))
                            .foregroundStyle(.secondary).lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
                Text("引号内占一半以上的句子用对话音色，其余旁白音色；情感风格只作用旁白。朗读中开关/换音色，已缓存音频失效重合成。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// Azure 情感风格（第十一波）：选项来自在线拉取音色表的
    /// StyleList（微软官方数据），未拉取/该音色无风格时明确提示，
    /// 不编造支持表。已选风格不在当前音色支持表内时橙字警告，
    /// 合成可能被 Azure 拒绝或忽略。
    @ViewBuilder
    private var azureStyleRows: some View {
        let voice = AzureVoiceService.cached(region: store.ttsSettings.region)?
            .first { $0.shortName == store.ttsSettings.effectiveVoice }
        if let voice, !voice.styleList.isEmpty {
            Picker("情感风格", selection: $store.ttsSettings.azureStyle) {
                Text("默认（中性）").tag("")
                ForEach(voice.styleList, id: \.self) { style in
                    Text(AzureVoice.styleLabel(style)).tag(style)
                }
            }
            if !store.ttsSettings.azureStyle.isEmpty {
                if voice.styleList.contains(store.ttsSettings.azureStyle) {
                    HStack {
                        Text("风格强度").frame(width: 52, alignment: .leading)
                        Slider(value: $store.ttsSettings.azureStyleDegree,
                               in: 0.01...2, step: 0.01)
                        Text(String(format: "%.2f",
                                    store.ttsSettings.azureStyleDegree))
                            .font(.caption2).monospacedDigit()
                            .frame(width: 36, alignment: .trailing)
                    }
                } else {
                    Text("当前音色不支持已选风格「\(store.ttsSettings.azureStyle)」，合成可能失败，请改选或恢复默认。")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
        } else {
            HStack {
                Text("情感风格").frame(width: 52, alignment: .leading)
                Text(voice == nil
                     ? "先在音色页在线拉取区域音色，拉取后按该音色支持表选择"
                     : "当前音色无情感风格（以在线音色表为准）")
                    .font(.caption2).foregroundStyle(.secondary)
                if !store.ttsSettings.azureStyle.isEmpty {
                    Spacer()
                    Button("清除已选") { store.ttsSettings.azureStyle = "" }
                        .font(.caption)
                }
            }
        }
    }

    /// 整章预下载（D-131）：本章状态/批量入队/取消/
    /// 删除；离线引擎明示不适用
    private var downloadSection: some View {
        Section("高级 · 离线下载") {
            if store.ttsSettings.engine == .offline {
                Text(ChapterDownloadPolicy.offlineMessage)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let downloadBookID, let downloadChapterIndex,
               let onDownloadChapters {
                let status = downloads.status(
                    bookID: downloadBookID,
                    chapterIndex: downloadChapterIndex,
                    currentFingerprint: AzureTTSPlayer
                        .synthesisContextFingerprint(
                            settings: store.ttsSettings,
                            nrsConfig: store.selectedNRSConfig,
                            pronunciation: TextRuleEngine
                                .applicablePronunciations(
                                    store.pronunciationRules,
                                    bookID: downloadBookID)))
                HStack {
                    Text("本章")
                    Spacer()
                    Text(status.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .downloading(let done, let total, _)
                    = status {
                    ProgressView(
                        value: ChapterDownloadPolicy
                            .progressFraction(done: done,
                                              total: total))
                }
                if case .failed(let message, _, _) = status {
                    Text(message)
                        .font(.caption).foregroundStyle(.red)
                }
                HStack(spacing: 8) {
                    downloadButton("下载本章", count: 1,
                                   action: onDownloadChapters)
                    downloadButton("本章起 5 章", count: 5,
                                   action: onDownloadChapters)
                    downloadButton("本章起 10 章", count: 10,
                                   action: onDownloadChapters)
                    if isPreparingDownload {
                        ProgressView().controlSize(.small)
                    }
                }
                if status.isActive {
                    Button("取消本章下载", role: .destructive) {
                        downloads.cancel(id:
                            ChapterDownloadRecord.makeID(
                                bookID: downloadBookID,
                                chapterIndex: downloadChapterIndex))
                    }
                } else if downloads.record(
                    bookID: downloadBookID,
                    chapterIndex: downloadChapterIndex) != nil {
                    Button("删除本章下载", role: .destructive) {
                        showDeleteChapterDownload = true
                    }
                }
            } else {
                Text("在阅读页打开听书或目录，可提前下载本章/后续章节离线听。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("已下载 \(downloads.records.values.filter { $0.state == .completed }.count) 章 · 占用 "
                     + ByteCountFormatter.string(
                        fromByteCount: downloads.totalBytes,
                        countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if downloads.isBusy {
                    Button("取消全部下载") {
                        downloads.cancelAll()
                    }
                    .font(.caption)
                }
                if !downloads.records.isEmpty {
                    Button("删除全部下载", role: .destructive) {
                        showDeleteAllDownloads = true
                    }
                    .font(.caption)
                }
            }
            Text("下载走当前引擎/音色/过滤/多音字逐句合成，与播放同一缓存，离线直接命中；离开页面与切后台继续下载，进程被系统结束则重启显示中断可续下。仅 WiFi 合成已开时非 WiFi 等待 WiFi，不走蜂窝。换音色后已下载章标「音色已变」，重下才按新音色命中。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func downloadButton(
        _ title: String, count: Int,
        action: @escaping (Int) async -> String?)
        -> some View {
        Button(title) {
            Task {
                isPreparingDownload = true
                downloadMessage = await action(count)
                isPreparingDownload = false
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .disabled(isPreparingDownload
                  || store.ttsSettings.engine == .offline)
    }

    /// 提前缓存/已播缓存：两引擎共用
    private var cacheSection: some View {
        Section("高级 · 缓存") {
            preCacheRow
            Text("提前合成约 \(store.ttsSettings.preCacheChars) 字，调大更费配额，0 关闭。")
                .font(.caption2).foregroundStyle(.secondary)
            audioCacheRow
            Text("保留期内重播不重复合成；超期自动清理，0 不保留。已下载章节豁免保留清理与立即清除，删除下载才释放。")
                .font(.caption2).foregroundStyle(.secondary)
            audioCacheMaxRow
            Text("磁盘缓存容量上限与保留天数并列：超限按最久未用先淘汰，0 不限。已下载章节不被淘汰，占用可超上限。")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text("提示音量").frame(width: 52, alignment: .leading)
                Slider(value: Binding(
                    get: { Double(store.ttsSettings.promptVolumePercent) },
                    set: { store.ttsSettings.promptVolumePercent = Int($0) }),
                    in: 0...100, step: 5)
                Stepper("", value: $store.ttsSettings.promptVolumePercent,
                        in: 0...100, step: 5)
                    .labelsHidden()
                Text("\(store.ttsSettings.promptVolumePercent)%")
                    .font(.caption).monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
            }
            Text("网络降级/恢复混音提醒的提示语音音量，默认 50% 小于正文。")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text("衔接停顿").frame(width: 52, alignment: .leading)
                Slider(value: Binding(
                    get: { Double(store.ttsSettings
                        .effectiveTransitionPauseMs) },
                    set: { store.ttsSettings.transitionPauseMs
                        = Int($0) }),
                    in: 0...2000, step: 50)
                Stepper("", value: Binding(
                    get: { store.ttsSettings
                        .effectiveTransitionPauseMs },
                    set: { store.ttsSettings.transitionPauseMs = $0 }),
                    in: 0...2000, step: 50)
                    .labelsHidden()
                Text("\(store.ttsSettings.effectiveTransitionPauseMs)ms")
                    .font(.caption).monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
            }
            Text("在线与本地语音切换时的句间停顿，默认跟随正常句间停顿（\(store.ttsSettings.pauses.sentence)ms），调过后独立固定；0 不补停顿。")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text("缓存占用 \(audioCacheStats.count) 个文件 · "
                     + ByteCountFormatter.string(
                        fromByteCount: audioCacheStats.bytes, countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("立即清除缓存", role: .destructive) {
                    TTSAudioCache.clearAll()
                    ttsPlayer.clearMemoryCache()
                    audioCacheStats = TTSAudioCache.stats()
                }
                .font(.caption)
                .disabled(audioCacheStats.count == 0)
            }
        }
    }

    /// 已播音频保留天数：滑杆 + 步进，0 显示「不保留」
    private var audioCacheRow: some View {
        HStack {
            Text("缓存保留").frame(width: 52, alignment: .leading)
            Slider(value: Binding(
                get: { Double(store.ttsSettings.audioCacheDays) },
                set: { store.ttsSettings.audioCacheDays = Int($0) }),
                in: 0...90, step: 1)
            Stepper("", value: $store.ttsSettings.audioCacheDays,
                    in: 0...90, step: 1)
                .labelsHidden()
            Text(store.ttsSettings.audioCacheDays == 0
                 ? "不保留" : "\(store.ttsSettings.audioCacheDays)天")
                .font(.caption).monospacedDigit()
                .frame(width: 52, alignment: .trailing)
        }
    }

    /// 磁盘缓存容量上限 MB：滑杆 + 步进，0 显示「不限」
    private var audioCacheMaxRow: some View {
        HStack {
            Text("容量上限").frame(width: 52, alignment: .leading)
            Slider(value: Binding(
                get: { Double(store.ttsSettings.audioCacheMaxMB) },
                set: { store.ttsSettings.audioCacheMaxMB = Int($0) }),
                in: 0...1024, step: 50)
            Stepper("", value: $store.ttsSettings.audioCacheMaxMB,
                    in: 0...1024, step: 50)
                .labelsHidden()
            Text(store.ttsSettings.audioCacheMaxMB == 0
                 ? "不限" : "\(store.ttsSettings.audioCacheMaxMB)MB")
                .font(.caption).monospacedDigit()
                .frame(width: 52, alignment: .trailing)
        }
    }

    /// 提前缓存字符：滑杆 + 步进，0 显示「关闭」
    private var preCacheRow: some View {
        HStack {
            Text("提前缓存").frame(width: 52, alignment: .leading)
            Slider(value: Binding(
                get: { Double(store.ttsSettings.preCacheChars) },
                set: { store.ttsSettings.preCacheChars = Int($0) }),
                in: 0...10000, step: 100)
            Stepper("", value: $store.ttsSettings.preCacheChars,
                    in: 0...10000, step: 100)
                .labelsHidden()
            Text(store.ttsSettings.preCacheChars == 0
                 ? "关闭" : "\(store.ttsSettings.preCacheChars)字")
                .font(.caption).monospacedDigit()
                .frame(width: 52, alignment: .trailing)
        }
    }

    private var currentVoiceLabel: String {
        voiceLabel(store.ttsSettings.effectiveVoice)
    }

    private func voiceLabel(_ id: String) -> String {
        if let voice = AzureVoice.builtin.first(where: { $0.shortName == id }) {
            return "\(voice.name) · \(voice.locale)"
        }
        return id
    }

    private func previewVoice() {
        if store.ttsSettings.engine == .azure {
            guard Keychain.loadAzureKey() != nil else {
                voiceMessage = "未填密钥，先保存 Azure 密钥再试听"
                return
            }
        } else if store.ttsSettings.engine == .offline {
            // 离线试听无需密钥/配置
        } else {
            guard store.selectedNRSConfig != nil else {
                voiceMessage = "未选中听书配置，先导入并点选"
                return
            }
        }
        voiceMessage = nil
        ttsPlayer.play(sentences: ["你好，这是音色试听。雾桥夜话，第一章。"],
                       settings: store.ttsSettings, title: "音色试听",
                       nrsConfig: store.selectedNRSConfig,
                       isPreview: true)
    }

    // MARK: - 关键词过滤

    /// 按动作分组：删除/替换/跳过整句/改读，组内内联添加（不弹表单）
    @ViewBuilder
    private var filterSection: some View {
        ForEach(FilterGrouping.groups(rules: store.filterRules)) { group in
            Section {
                if group.rules.isEmpty {
                    Text("暂无\(group.action.rawValue)规则，在下方直接添加")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !group.rules.isEmpty {
                    FlowLayout(spacing: 8) {
                        ForEach(group.rules) { rule in
                            ruleChip(rule)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                }
                inlineAddRow(action: group.action)
                if let hint = inlineHint[group.action.rawValue] {
                    Text(hint).font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("关键词过滤 · \(group.title)")
            }
        }
    }

    /// 组底部内联添加行：关键词（+替换文本）+ 正则小开关 + 添加，可连加
    private func inlineAddRow(action: FilterAction) -> some View {
        let key = action.rawValue
        return HStack(spacing: 8) {
            TextField("关键词", text: Binding(
                get: { inlineKeyword[key] ?? "" },
                set: { inlineKeyword[key] = $0 }))
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { addInlineRule(action: action) }
            if action.needsReplacement {
                TextField(action == .pronounce ? "读音" : "替换为", text: Binding(
                    get: { inlineReplacement[key] ?? "" },
                    set: { inlineReplacement[key] = $0 }))
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { addInlineRule(action: action) }
            }
            Toggle("正则", isOn: Binding(
                get: { inlineRegex[key] ?? false },
                set: { inlineRegex[key] = $0 }))
                .labelsHidden()
                .toggleStyle(.switch)
                .scaleEffect(0.7)
            Text("正则").font(.caption2).foregroundStyle(.secondary)
            Button("添加") { addInlineRule(action: action) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func addInlineRule(action: FilterAction) {
        let key = action.rawValue
        let keyword = (inlineKeyword[key] ?? "").trimmingCharacters(in: .whitespaces)
        let replacement = (inlineReplacement[key] ?? "").trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else {
            inlineHint[key] = "先输入关键词"
            return
        }
        if action.needsReplacement, replacement.isEmpty {
            inlineHint[key] = action == .pronounce ? "先输入读音文本" : "先输入替换文本"
            return
        }
        guard !store.filterRules.contains(where: {
            $0.action == action && $0.keyword == keyword
        }) else {
            inlineHint[key] = "「\(keyword)」已存在，不重复添加"
            return
        }
        store.filterRules.append(FilterRule(
            keyword: keyword, action: action, replacement: replacement,
            isRegex: inlineRegex[key] ?? false))
        inlineKeyword[key] = ""
        inlineReplacement[key] = ""
        inlineHint[key] = nil
    }

    /// 规则标签：点按切换启用（禁用变灰+删除线），长按菜单编辑/删除
    private func ruleChip(_ rule: FilterRule) -> some View {
        let enabled = store.filterRules.first { $0.id == rule.id }?.enabled ?? rule.enabled
        return Button {
            if let i = store.filterRules.firstIndex(where: { $0.id == rule.id }) {
                store.filterRules[i].enabled.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Text(chipLabel(rule))
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .strikethrough(!enabled)
                if rule.isRegex {
                    Text(".*")
                        .font(.caption2).bold()
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.25), in: Capsule())
                }
            }
            .frame(maxWidth: 240)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(enabled ? Color.primary : Color.secondary)
            .background(
                enabled ? Color(red: 0.13, green: 0.42, blue: 0.33).opacity(0.16)
                        : Color.gray.opacity(0.15),
                in: Capsule())
            .overlay(Capsule().stroke(
                enabled ? Color(red: 0.13, green: 0.42, blue: 0.33).opacity(0.45)
                        : Color.gray.opacity(0.3), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                editingRule = rule
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.filterRules.removeAll { $0.id == rule.id }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func chipLabel(_ rule: FilterRule) -> String {
        rule.action.needsReplacement
            ? "\(rule.keyword) → \(rule.replacement)"
            : rule.keyword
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
                ForEach(FilterGrouping.hitGroups(hits: testResult.hits)) { group in
                    Text(group.action.rawValue)
                        .font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(group.hits) { hit in
                        Text("命中「\(hit.keyword)」× \(hit.count)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - 自然听书（D-45）

    private var prosodySection: some View {
        Section("自然听书") {
            Toggle("自然听书模式", isOn: $store.ttsSettings.prosody.enabled)
            if store.ttsSettings.prosody.enabled {
                Picker("朗读风格", selection: $store.ttsSettings.prosody.style) {
                    ForEach(ProsodyStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                Picker("停顿策略", selection: $store.ttsSettings.prosody.strategy) {
                    ForEach(ProsodyStrategy.allCases) { strategy in
                        Text(strategy.rawValue).tag(strategy)
                    }
                }
                Picker("停顿强度", selection: $store.ttsSettings.prosody.intensity) {
                    ForEach(PauseIntensity.allCases) { intensity in
                        Text(intensity.rawValue).tag(intensity)
                    }
                }
                pauseRow("段落停顿", value: $store.ttsSettings.prosody.paragraphPause)
                pauseRow("对话停顿", value: $store.ttsSettings.prosody.dialoguePause)
                pauseRow("章节停顿", value: $store.ttsSettings.prosody.chapterPause)
                Text("Hybrid 只补段落/场景/对话/章节边界，句内标点交引擎原生韵律；Manual 系统全控（Azure 句内 exact silence、句间播放器间隔，导入引擎全靠分段间隔）；Native 不加额外停顿。引擎原生停顿无法精确测量，配置值是插入目标不保证实际总静音等值。章节停顿在章节结束/切换时生效。")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("关时按下方六档停顿时长逐句朗读（原有行为）。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 停顿

    private var pauseSection: some View {
        Section(store.ttsSettings.prosody.enabled
                ? "停顿时长（自然听书关时生效）" : "停顿时长") {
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
            Text(title).frame(width: 80, alignment: .leading)
            Slider(value: Binding(
                get: { Double(value.wrappedValue) },
                set: { value.wrappedValue = Int($0) }), in: 0...3000, step: 50)
            Text("\(value.wrappedValue)ms")
                .font(.caption2).monospacedDigit().frame(width: 52, alignment: .trailing)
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
            Text("高级 · SSML 预览（正文为过滤后测试文本）")
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, unit: String) -> some View {
        HStack {
            Text(title).frame(width: 52, alignment: .leading)
            // 第十一波细粒度：1% 步进（原 5%）+ 步进器微调
            Slider(value: value, in: range, step: 1)
            Stepper("", value: value, in: range, step: 1).labelsHidden()
            Text("\(Int(value.wrappedValue))\(unit)")
                .font(.caption2).monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }
}

/// 编辑过滤规则（长按标签菜单打开；添加走组内内联行，不弹表单）
struct RuleEditView: View {
    @Environment(\.dismiss) private var dismiss
    var onSave: (FilterRule) -> Void
    @State private var draft: FilterRule

    init(rule: FilterRule, onSave: @escaping (FilterRule) -> Void) {
        self.onSave = onSave
        _draft = State(initialValue: rule)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("关键词", text: $draft.keyword)
                    .autocorrectionDisabled()
                Picker("动作", selection: $draft.action) {
                    ForEach(FilterAction.allCases) { Text($0.rawValue).tag($0) }
                }
                if draft.action.needsReplacement {
                    TextField(draft.action == .pronounce ? "读音文本" : "替换为",
                              text: $draft.replacement)
                        .autocorrectionDisabled()
                }
                Toggle("正则表达式", isOn: $draft.isRegex)
                Toggle("启用", isOn: $draft.enabled)
            }
            .denseSettingsForm()
            .navigationTitle("编辑规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.keyword.trimmingCharacters(in: .whitespaces).isEmpty
                              || (draft.action.needsReplacement
                                  && draft.replacement.isEmpty))
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 音色选择：内置 30 个 + 在线拉取区域全集（缓存本地），可搜索、按语言/性别筛选
struct VoicePickerView: View {
    /// 选择目标（D-53）：旁白音色 / 对话音色
    enum Target { case narration, dialogue }
    var target: Target = .narration
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var voices: [AzureVoice] = AzureVoice.builtin
    @State private var query = ""
    @State private var localeFilter: String?
    @State private var genderFilter: String?
    @State private var fetching = false
    @State private var message: String?
    @State private var usingOnline = false

    private var locales: [String] {
        Array(Set(voices.map(\.locale))).sorted()
    }
    private var filtered: [AzureVoice] {
        AzureVoice.filter(voices, query: query, locale: localeFilter, gender: genderFilter)
    }

    var body: some View {
        NavigationStack {
            List {
                voiceFilterSection
                voiceListSection
            }
            .denseSettingsForm()
            .searchable(text: $query, prompt: "搜索音色名或 ID")
            .navigationTitle(target == .dialogue
                             ? "选择对话音色" : "选择音色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if let cached = AzureVoiceService.cached(region: store.ttsSettings.region),
                   !cached.isEmpty {
                    voices = cached
                    usingOnline = true
                }
            }
        }
    }

    private var voiceFilterSection: some View {
        Section {
            HStack(spacing: 10) {
                Menu {
                    Button("全部语言") { localeFilter = nil }
                    ForEach(locales, id: \.self) { locale in
                        Button(locale) { localeFilter = locale }
                    }
                } label: {
                    Label(localeFilter ?? "全部语言", systemImage: "globe")
                        .font(.subheadline)
                }
                Menu {
                    Button("全部性别") { genderFilter = nil }
                    Button("女") { genderFilter = "Female" }
                    Button("男") { genderFilter = "Male" }
                } label: {
                    Label(genderFilter == nil ? "全部性别"
                          : (genderFilter == "Female" ? "女" : "男"),
                          systemImage: "person")
                        .font(.subheadline)
                }
                Spacer()
                Text("\(filtered.count) 个").font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                fetchOnline()
            } label: {
                if fetching {
                    Label("拉取中…", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label("在线拉取 \(store.ttsSettings.region) 全部音色",
                          systemImage: "cloud.download")
                }
            }
            .disabled(fetching)
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            Text(usingOnline ? "当前为在线拉取的区域音色表（已缓存）"
                 : "当前为内置中文音色表（\(AzureVoice.builtin.count) 个）")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var voiceListSection: some View {
        Section {
            ForEach(filtered) { voice in
              HStack(spacing: 6) {
                Button {
                    switch target {
                    case .narration:
                        store.ttsSettings.voice = voice.shortName
                        store.ttsSettings.customVoiceName = ""
                    case .dialogue:
                        store.ttsSettings.dialogueVoice
                            = voice.shortName
                    }
                    dismiss()
                } label: {
                    HStack(spacing: 6) {
                        Text(voice.name).foregroundStyle(.primary)
                        Text("\(voice.locale) · \(voice.genderLabel)")
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if (target == .narration
                            && store.ttsSettings.voice
                                == voice.shortName
                            && store.ttsSettings.customVoiceName
                                .isEmpty)
                            || (target == .dialogue
                                && store.ttsSettings.dialogueVoice
                                    == voice.shortName) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .buttonStyle(.plain)
                // 星标收藏（D-74）：仅旁白音色收藏，
                // 悬浮球面板切换的是朗读主音色
                if target == .narration {
                    let fav = FavoriteVoice(
                        engine: .azure, configID: nil,
                        voiceName: voice.shortName,
                        display: voice.name)
                    let favored = store.ttsSettings
                        .isFavoriteVoice(
                            engine: .azure, configID: nil,
                            voiceName: voice.shortName)
                    Button {
                        store.ttsSettings
                            .toggleFavoriteVoice(fav)
                    } label: {
                        Image(systemName: favored
                              ? "star.fill" : "star")
                            .foregroundStyle(favored
                                ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(favored
                        ? "取消收藏音色" : "收藏音色")
                }
              }
            }
        }
    }

    private func fetchOnline() {
        fetching = true
        message = nil
        Task {
            do {
                voices = try await AzureVoiceService.fetch(region: store.ttsSettings.region)
                usingOnline = true
            } catch {
                // 拉取失败明确报错并回退内置表
                voices = AzureVoice.builtin
                usingOnline = false
                message = "\(error.localizedDescription)；已回退内置音色表"
            }
            fetching = false
        }
    }
}

/// 标签云流式布局：按内容宽度逐个排，超宽自动换行（iOS 17 Layout 协议）
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth == .infinity ? x : maxWidth,
                      height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
