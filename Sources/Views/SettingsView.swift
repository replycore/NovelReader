import SwiftUI
import UniformTypeIdentifiers

/// 设置页（D-133 与首页同风格）：奶油纸面底+白透
/// 圆角卡片+墨绿强调，与首页共用 HomeStyle；顶部
/// 阅读概览卡同首页目标卡。原 Form 八段设置项与
/// 说明文案全部保留，只换容器与排版。
struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    // D-148：播放器只调方法不读 @Published 状态，
    // 改弱引用注入不订阅——朗读中逐句/缓存进度
    // 发布不再整页重绘设置页（滑动卡顿源之一）
    @Environment(\.ttsPlayerReference) private var ttsPlayerRef
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var pageBackground: Color {
        HomeStyle.pageBackground(dark: colorScheme == .dark)
    }
    private var cardBackground: Color {
        HomeStyle.cardBackground(dark: colorScheme == .dark)
    }
    private var accent: Color {
        HomeStyle.accent(dark: colorScheme == .dark)
    }
    @State private var showTTS = false
    @State private var showWiFi = false
    // D-148：扫盘统计不在 init/onAppear 同步做，
    // 后台算完回填（缓存目录可达上千文件）
    @State private var audioCacheStats: (count: Int, bytes: Int64) = (0, 0)
    // D-148：Azure 密钥有无只查一次缓存，
    // 不在 body 每次重绘查 Keychain（IPC）
    @State private var azureKeyPresent =
        Keychain.loadAzureKey() != nil
    @State private var libraryBytes: Int64 = 0
    // 第十波 D-48：备份导出/导入
    @State private var backupDocument: BackupFileDocument?
    @State private var showBackupExporter = false
    @State private var showBackupImporter = false
    @State private var pendingBackupData: Data?
    @State private var pendingBackupSummary = ""
    @State private var backupError: String?
    @State private var backupDoneMessage: String?
    // 开发者模式（D-124/D-129）：版本号连点五次进入，
    // 开启只在本次生命周期有效（进程内存标记），
    // 重启隐藏须重新连点；初值取本次是否已开启，
    // 设置页关掉再打开入口仍在
    @State private var developerModeEnabled =
        DeveloperModePolicy.isUnlockedThisLaunch
    @State private var versionTapCount = 0
    @State private var lastVersionTapAt: Date?
    @State private var showDeveloperMode = false

    private static let importableFormats = [
        "TXT", "EPUB", "FB2", "HTML", "PDF", "CBZ", "MOBI", "AZW", "AZW3",
        "PRC", "DOC", "DOCX", "RTF", "UMD", "CBT", "ZIP", "CBR", "RAR",
    ]

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        // 分区/修饰符分组拆分（CI 类型检查超时预防），行为零变化
        NavigationStack {
            settingsImportModifiers(settingsBackupModifiers(settingsChromeModifiers(settingsForm)))
        }
    }

    private var settingsForm: some View {
        ScrollView {
            // D-148：懒加载，只布局渲染可见卡片，
            // 屏外卡片（格式标签云/控件）不进层级
            LazyVStack(alignment: .leading,
                   spacing: HomeStyle.sectionSpacing) {
                overviewCard
                appearanceSection
                launchSection
                onlineTTSSection
                dailyGoalSection
                wifiSection
                backupSection
                formatsSection
                dataAboutSection
            }
            .padding(.horizontal,
                     HomeStyle.pageHorizontalPadding)
            .padding(.top, 4)
            .padding(.bottom, 28)
        }
        .background(pageBackground.ignoresSafeArea())
        .tint(accent)
        .font(.subheadline)
        .controlSize(.small)
    }

    /// 顶部阅读概览卡：与首页每日目标卡同构
    /// （进度环+目标+统计一行小字）
    private var overviewCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(accent.opacity(0.2), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: store.dailyGoalProgress)
                    .stroke(accent, style: StrokeStyle(
                        lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int(store.dailyGoalProgress * 100))%")
                    .font(.caption2.bold())
            }
            .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.dailyGoalAchieved
                     ? "今日目标已达成" : "每日阅读目标")
                    .font(.footnote.bold())
                Text("今日已读 \(Int(store.todayReadingSeconds / 60)) / \(store.dailyGoalMinutes) 分钟")
                    .font(.caption).foregroundStyle(.secondary)
                Text("藏书 \(store.books.count) · 在读 \(store.readingCount) · 时长 \(ReadingStatsFormat.duration(seconds: store.totalReadingSeconds)) · 已读 \(ReadingStatsFormat.characters(store.totalReadCharacters))字")
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if store.dailyGoalAchieved {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(accent).font(.title3)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(cardBackground,
                    in: RoundedRectangle(
                        cornerRadius: HomeStyle.cardCornerRadius))
    }

    /// 分组卡片：标题行（图标+粗体小字）+ 内容，
    /// 与首页卡片同圆角同底色
    private func settingsCard<Content: View>(
        _ title: String, icon: String,
        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.footnote.bold())
                .foregroundStyle(accent)
            content()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground,
                    in: RoundedRectangle(
                        cornerRadius: HomeStyle.cardCornerRadius))
    }

    /// D-134：选项说明不平铺，收进选项旁 ⓘ 点击查看
    private func infoButton(_ title: String, _ text: String) -> some View {
        SettingInfoButton(title: title, text: text, accent: accent)
    }

    private func labelWithInfo(_ label: String, info: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(.secondary)
            infoButton(label, info)
            Spacer()
        }
    }

    private var appearanceSection: some View {
        settingsCard("外观", icon: "paintpalette") {
            labelWithInfo("外观模式", info: store.appearanceMode.detailText)
            Picker("外观模式", selection: $store.appearanceMode) {
                ForEach(AppearanceMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            labelWithInfo("屏幕方向", info: store.orientationLock.detailText)
            Picker("屏幕方向", selection: $store.orientationLock) {
                ForEach(OrientationLock.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    /// 冷启动开关（D-60/D-92）：原埋在「在线听书」区不易找，
    /// 挪到外观后独立「启动」区，同一字段默认开
    private var launchSection: some View {
        settingsCard("启动", icon: "play.circle") {
            Toggle(isOn: $store.ttsSettings.autoReadOnLaunch) {
                HStack(spacing: 4) {
                    Text("冷启动自动打开上次阅读")
                    infoButton("冷启动自动打开上次阅读",
                               SettingsInfoText.launch)
                }
            }
        }
    }

    private var onlineTTSSection: some View {
        settingsCard("在线听书", icon: "speaker.wave.2") {
            Button {
                showTTS = true
            } label: {
                HStack {
                    Label("合成配置与关键词过滤", systemImage: "speaker.wave.2")
                    Spacer()
                    Text(store.ttsSettings.engine == .nrs
                         ? (store.selectedNRSConfig?.name ?? "未选配置")
                         : store.ttsSettings.engine == .offline
                             ? "离线语音"
                             : (azureKeyPresent ? "Azure 已填密钥" : "Azure 未填密钥"))
                        .font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)
            Toggle(isOn: $store.ttsSettings.backgroundPlayback) {
                HStack(spacing: 4) {
                    Text("后台播放")
                    infoButton("后台播放",
                               SettingsInfoText.backgroundPlayback(
                                   enabled: store.ttsSettings.backgroundPlayback))
                }
            }
            Picker(selection: $store.ttsSettings.sleepMinutes) {
                Text("不定时").tag(0)
                Text("15 分钟").tag(15)
                Text("30 分钟").tag(30)
                Text("60 分钟").tag(60)
            } label: {
                HStack(spacing: 4) {
                    Text("睡眠定时")
                    infoButton("睡眠定时", SettingsInfoText.sleep)
                }
            }
            Picker("按章睡眠", selection: $store.ttsSettings.sleepChapters) {
                Text("不按章停").tag(0)
                Text("播完 1 章停").tag(1)
                Text("播完 2 章停").tag(2)
                Text("播完 3 章停").tag(3)
                Text("播完 5 章停").tag(5)
                Text("播完 10 章停").tag(10)
            }
        }
    }

    private var dailyGoalSection: some View {
        settingsCard("每日阅读目标", icon: "target") {
            Stepper(value: $store.dailyGoalMinutes,
                    in: DailyGoalLogic.goalRange, step: 5) {
                HStack(spacing: 4) {
                    Text("目标 \(store.dailyGoalMinutes) 分钟")
                    infoButton("每日阅读目标", SettingsInfoText.dailyGoal)
                }
            }
            Text("今日已读 \(Int(store.todayReadingSeconds / 60)) 分钟（\(Int(store.dailyGoalProgress * 100))%）\(store.dailyGoalAchieved ? "，已达成" : "")")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var wifiSection: some View {
        settingsCard("WiFi 传书", icon: "wifi") {
            HStack(spacing: 4) {
                Button {
                    showWiFi = true
                } label: {
                    HStack {
                        Label("传书服务（二维码/开关）", systemImage: "wifi")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
                infoButton("WiFi 传书", SettingsInfoText.wifi)
            }
        }
    }

    private var backupSection: some View {
        settingsCard("数据备份", icon: "externaldrive") {
            HStack(spacing: 4) {
                Button {
                    do {
                        backupDocument = BackupFileDocument(
                            data: try store.makeBackupData())
                        showBackupExporter = true
                    } catch {
                        backupError = "导出失败：\(error.localizedDescription)"
                    }
                } label: {
                    Label("导出备份", systemImage: "square.and.arrow.up")
                }
                .foregroundStyle(.primary)
                infoButton("数据备份", SettingsInfoText.backup)
                Spacer()
            }
            Button {
                showBackupImporter = true
            } label: {
                Label("导入备份", systemImage: "square.and.arrow.down")
            }
            .foregroundStyle(.primary)
        }
    }

    private var formatsSection: some View {
        settingsCard("格式支持", icon: "doc.on.doc") {
            HStack(spacing: 4) {
                Text("可导入格式").font(.footnote)
                    .foregroundStyle(.secondary)
                infoButton("格式支持", SettingsInfoText.formats)
                Spacer()
            }
            FlowLayout(spacing: 5) {
                ForEach(Self.importableFormats, id: \.self) { format in
                    formatChip(format)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var dataAboutSection: some View {
        settingsCard("数据与关于", icon: "info.circle") {
            LabeledContent("书库",
                           value: "\(store.books.count) 本 · \(byteText(libraryBytes))")
            HStack {
                HStack(spacing: 4) {
                    Text("朗读音频缓存")
                    infoButton("朗读音频缓存", SettingsInfoText.audioCache)
                }
                Spacer()
                Text("\(audioCacheStats.count) 个 · \(byteText(audioCacheStats.bytes))")
                    .foregroundStyle(.secondary)
                Button("清除") {
                    TTSAudioCache.clearAll()
                    ttsPlayerRef.player?.clearMemoryCache()
                    refreshDiskStats()
                }
                .disabled(audioCacheStats.count == 0)
            }
            LabeledContent("导入字体", value: "\(store.customFonts.count) 个")
            // 阅读统计真实数（第九波 D-46）
            LabeledContent("累计阅读时长",
                           value: ReadingStatsFormat.duration(
                               seconds: store.totalReadingSeconds))
            LabeledContent("已读字数",
                           value: "\(ReadingStatsFormat.characters(store.totalReadCharacters)) / \(ReadingStatsFormat.characters(store.totalBookCharacters))")
            if let recent = store.mostRecentlyRead,
               let lastReadAt = recent.lastReadAt {
                LabeledContent("最近阅读",
                               value: "\(recent.title) · \(lastReadAt.formatted(date: .abbreviated, time: .shortened))")
            }
            Button {
                let result = DeveloperModePolicy.registerTap(
                    count: versionTapCount,
                    lastTapAt: lastVersionTapAt, now: Date())
                versionTapCount = result.count
                lastVersionTapAt = Date()
                if result.unlocked {
                    DeveloperModePolicy.unlockForThisLaunch()
                    developerModeEnabled = true
                    showDeveloperMode = true
                }
            } label: {
                LabeledContent("版本", value: versionText)
            }
            .foregroundStyle(.primary)
            HStack(spacing: 4) {
                Text("数据存放").font(.footnote)
                    .foregroundStyle(.secondary)
                infoButton("数据与关于", SettingsInfoText.privacy)
                Spacer()
            }
            if developerModeEnabled {
                Button {
                    showDeveloperMode = true
                } label: {
                    HStack {
                        Label("开发者模式", systemImage: "hammer")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
            }
        }
    }

    /// D-148：书库/缓存扫盘后台算，回主线程回填，
    /// 打开设置页与滑动不被文件枚举堵主线程
    private func refreshDiskStats() {
        let booksDir = store.booksDirectory
        Task.detached(priority: .utility) {
            let stats = TTSAudioCache.stats()
            let bytes = LibraryStore.directoryBytes(at: booksDir)
            await MainActor.run {
                audioCacheStats = stats
                libraryBytes = bytes
            }
        }
    }

    private func settingsChromeModifiers<Content: View>(_ content: Content) -> some View {
        content
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
                .sheet(isPresented: $showTTS, onDismiss: {
                    // 听书页可能刚填/清 Azure 密钥，回页刷新一次
                    azureKeyPresent = Keychain.loadAzureKey() != nil
                }) {
                    TTSView(chapter: nil, onPlayChapter: nil).appAppearance()
                }
                .sheet(isPresented: $showDeveloperMode) {
                    NavigationStack { DeveloperModeView() }
                        .appAppearance()
                }
                .sheet(isPresented: $showWiFi) {
                WiFiTransferView(server: store.wifiServer)
                    .appAppearance()
            }
    }

    private func settingsBackupModifiers<Content: View>(_ content: Content) -> some View {
        content
                // 全部听书设置变更同步播放器（第十五波 D-54
                // 审计：旧实现只同步后台播放，在设置页朗读中
                // 改睡眠定时/淡出不重排，要等下次朗读才生效）
                .onChange(of: store.ttsSettings) { _, newValue in
                    ttsPlayerRef.player?.updateSettings(newValue, nrsConfig: store.selectedNRSConfig)
                }
                .onAppear {
                    refreshDiskStats()
                    // D-129：清旧版持久化残留，入口显隐
                    // 只认本次生命周期标记
                    DeveloperModePolicy.clearLegacyPersistedFlag()
                    developerModeEnabled =
                        DeveloperModePolicy.isUnlockedThisLaunch
                }
                .fileExporter(isPresented: $showBackupExporter,
                              document: backupDocument,
                              contentType: UTType(filenameExtension: "nrbackup") ?? .data,
                              defaultFilename: "书房备份") { result in
                    if case .failure(let error) = result {
                        backupError = "导出失败：\(error.localizedDescription)"
                    }
                }
                .fileImporter(isPresented: $showBackupImporter,
                              allowedContentTypes: [
                                  UTType(filenameExtension: "nrbackup") ?? .data,
                                  .zip, .data]) { result in
                    switch result {
                    case .success(let url):
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let data = try Data(contentsOf: url)
                            let manifest = try store.inspectBackup(data: data)
                            pendingBackupData = data
                            pendingBackupSummary = BackupLogic.summary(
                                manifest: manifest,
                                existingIDs: Set(store.books.map(\.id)))
                        } catch {
                            backupError = error.localizedDescription
                        }
                    case .failure(let error):
                        backupError = "导入失败：\(error.localizedDescription)"
                    }
                }
    }

    private func settingsImportModifiers<Content: View>(_ content: Content) -> some View {
        content
                .confirmationDialog("导入备份？", isPresented: Binding(
                    get: { pendingBackupData != nil },
                    set: { if !$0 { pendingBackupData = nil } }),
                    titleVisibility: .visible) {
                    Button("导入并合并") {
                        if let data = pendingBackupData {
                            do {
                                try store.applyBackup(data: data)
                                // 恢复后同步播放器（审计 M4）：新引擎/音色/
                                // 停顿即时生效，缓存按新保留天数清理
                                ttsPlayerRef.player?.updateSettings(
                                    store.ttsSettings,
                                    nrsConfig: store.selectedNRSConfig)
                                ttsPlayerRef.player?.invalidateCache()
                                TTSAudioCache.prune(
                                    days: store.ttsSettings.audioCacheDays,
                                    maxMB: store.ttsSettings.audioCacheMaxMB)
                                refreshDiskStats()
                                backupDoneMessage = "备份已导入合并。"
                            } catch {
                                backupError = "导入失败：\(error.localizedDescription)"
                            }
                        }
                        pendingBackupData = nil
                    }
                    Button("取消", role: .cancel) { pendingBackupData = nil }
                } message: {
                    Text(pendingBackupSummary)
                }
                .alert("备份", isPresented: Binding(
                    get: { backupError != nil || backupDoneMessage != nil },
                    set: { if !$0 { backupError = nil; backupDoneMessage = nil } })) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(backupError ?? backupDoneMessage ?? "")
                }
    }

    /// 格式标签：未经真实样本验证的带 * 且橙底区分
    /// （第十三波 D-52），不与已验证格式同等宣称
    private func formatChip(_ format: String) -> some View {
        let unverified = BookFormat.unverifiedWithRealSamples
            .contains(format.lowercased())
        return Text(BookFormat.settingsLabel(for: format))
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(unverified
                        ? Color.orange.opacity(0.22)
                        : accent.opacity(0.12),
                        in: Capsule())
            .foregroundStyle(unverified ? .primary : accent)
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}


/// 备份文件文档（第十波）：fileExporter 用，数据即 .nrbackup ZIP
struct BackupFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// D-134 设置选项说明目录：页面不平铺说明，
/// 全部收进选项旁 ⓘ 点击查看，文案与原平铺一致
enum SettingsInfoText {
    static let launch = "开（默认）：冷启动自动打开上次听书（没有则最近在读）的书并定位到上次位置，不自动朗读，点悬浮球或朗读钮开始；从后台回前台不会重复触发。关：启动停在首页。"
    static func backgroundPlayback(enabled: Bool) -> String {
        enabled
            ? "开：切后台/锁屏继续朗读。在容器（如 LiveStore）内运行时，后台能否持续取决于宿主保活，宿主被系统挂起则会暂停。"
            : "关：切到后台自动暂停朗读，回前台在朗读页继续。"
    }
    static let sleep = "分钟与按章两种睡眠定时并列，任一先到先停。"
    static let dailyGoal = "阅读时长按阅读页前台停留累计，挂机不计。"
    static let wifi = "同一局域网浏览器上传书籍，默认关；开启后离开页面不关，首页有状态入口，手动关或杀进程才止。服务无鉴权，仅限可信局域网。"
    static let backup = "单个 .nrbackup 文件含书架原书、进度、阅读/听书设置、书签与笔记。明确不含 Azure 密钥与导入听书配置（可能带 token），换机导入后需自行重填密钥、重导配置。导入时同书以备份为准，本机其它书保留。"
    static let formats = "带 * 的 AZW3 / UMD 尚无真实文件样本验证（构造样本/规格验证：AZW3 内嵌图映射、UMD 真实块序变体未证），导入异常请保留样本。部分支持：CHM LZX 实验性 · DJVU 的 JPEG/G4 层不支持。DRM 书无法打开，扫描版 PDF 不做 OCR，解不了会说明原因。"
    static let audioCache = "清除只清已播缓存；已下载章节音频豁免清除，在目录或听书页删除下载才释放。"
    static let privacy = "书与设置只存本机沙盒；Azure 密钥只存 Keychain。"

    /// 全部静态说明（单测锁定无空文案）
    static var allStatic: [String] {
        [launch, sleep, dailyGoal, wifi, backup,
         formats, audioCache, privacy]
    }
}

/// 选项旁 ⓘ：点击弹出说明，不占页面排版
struct SettingInfoButton: View {
    let title: String
    let text: String
    let accent: Color
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            Image(systemName: "info.circle")
                .font(.footnote)
                .foregroundStyle(accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)说明")
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(text).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: 320, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}


/// D-148：播放器弱引用盒。设置页只调用播放器方法
/// （同步设置/清缓存），不读其 @Published 状态；
/// 用 EnvironmentObject 会订阅逐句下标/缓存进度
/// 发布，朗读中开设置页每句整页重绘。弱引用
/// 不延长播放器生命周期，App 的 StateObject 持有。
final class TTSPlayerReference {
    weak var player: AzureTTSPlayer?
    init(_ player: AzureTTSPlayer? = nil) { self.player = player }
}

private struct TTSPlayerReferenceKey: EnvironmentKey {
    static let defaultValue = TTSPlayerReference()
}

extension EnvironmentValues {
    var ttsPlayerReference: TTSPlayerReference {
        get { self[TTSPlayerReferenceKey.self] }
        set { self[TTSPlayerReferenceKey.self] = newValue }
    }
}
