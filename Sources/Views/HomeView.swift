import SwiftUI
import UniformTypeIdentifiers

/// 单首页（无底部 Tab）：左上＋导入、右上设置、搜索、继续阅读、统计、筛选、书架网格。
struct HomeView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    /// 首页听书悬浮球展开态（D-82）
    @State private var homeBallExpanded = false
    /// 首页封面球点按展开全屏听书（D-100，不进书）
    @State private var showHomeFullscreen = false
    /// 全屏右上角定位（D-150）：收起后进书定位
    /// 当前朗读句，只定位不重播
    @State private var locateAfterHomeFullscreenDismiss = false
    /// 首页球面板进入配置（D-114）
    @State private var showHomeTTS = false
    /// 首页快速朗读（D-85/D-91）：失败明示/续章。
    /// 首页起播只播+悬浮球，不进书不弹全屏
    @State private var quickListenError: String?
    @State private var quickListenBookID: UUID?
    @State private var quickListenToken = 0
    @State private var quickSleepRemaining: Int?
    /// 列表行程序化导航（D-94）：左滑行内容不再
    /// 用 NavigationLink，避免全滑松手误触发进书
    @State private var listReaderBookID: UUID?
    @Environment(\.colorScheme) private var colorScheme

    // 深色配色（D-41）：底/卡片/chip 按外观双色，文字走语义色，
    // 杜绝 D-33 前的浅底白字
    // 配色抽到 HomeStyle 与设置页共用（D-133），数值不变
    private var pageBackground: Color {
        HomeStyle.pageBackground(dark: colorScheme == .dark)
    }
    private var cardBackground: Color {
        HomeStyle.cardBackground(dark: colorScheme == .dark)
    }
    private var accent: Color {
        HomeStyle.accent(dark: colorScheme == .dark)
    }
    @State private var searchText = ""
    // D-89 首页跨书全文搜索：搜全部书籍正文按书分组
    @State private var showLibrarySearch = false
    @State private var libraryQuery = ""
    @State private var libraryUsedQuery = ""
    @State private var libraryGroups: [LibrarySearchGroup] = []
    @State private var isLibrarySearching = false
    @State private var librarySearched = false
    @State private var librarySearchTask: Task<Void, Never>?
    @State private var librarySearchWorkTask:
        Task<[LibrarySearchGroup], Never>?
    @State private var librarySearchRoute: LibrarySearchRoute?
    /// 待导航的搜索结果（D-103）：sheet 关闭与
    /// navigationDestination 同事务设置会被 SwiftUI
    /// 吞掉导航，先存这里，sheet onDismiss 再导航
    @State private var pendingLibrarySearchRoute: LibrarySearchRoute?

    struct LibrarySearchRoute: Identifiable, Hashable {
        var bookID: UUID
        var jump: SearchJumpTarget
        var id: String {
            "\(bookID)-\(jump.chapterIndex)-\(jump.paragraphIndex)"
        }
    }
    @State private var selectedFormat: String? = nil
    @State private var showImporter = false
    @State private var showSettings = false
    @State private var importError: String?
    // 第十二波 D-50：分组筛选/折叠、WiFi 传书、封面自定义、每日目标
    @State private var groupFilter: GroupFilter = .all
    @State private var collapsedGroups: Set<UUID> = []
    @State private var ungroupedCollapsed = false
    @State private var showWiFi = false
    @State private var showGroupManager = false
    @State private var coverError: String?
    @State private var showGoalAchieved = false
    // 第十三波 D-52：书架批量多选
    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<UUID> = []
    @State private var showBatchDeleteConfirm = false
    /// 导入进度文案（第十四波 D-53）：非空时浮层提示，
    /// 大 TXT 后台解析不卡 UI
    @State private var importProgressText: String?
    @State private var importTask: Task<Void, Never>?
    // D-58：书籍信息编辑（长按已导入）+ 导入确认队列
    @State private var editTarget: Book?
    @State private var pendingImports: [Book] = []
    @State private var pendingImportTotal = 0
    @State private var pendingImportErrors: [String] = []
    // D-118 冷启动直达：初始 route 由 App 在首帧前
    // 注入（store 同步载入后算目标），NavigationStack
    // 首帧即呈现阅读页，不再先闪首页等 300ms 再推入；
    // 返回首页 route 清空，@State 保留不重开，后台回
    // 前台同样不重复触发。首页球回书内仍写此 route
    @State private var autoReadRoute: AutoReadRoute?

    init(initialAutoReadEntry: ListeningHistoryEntry? = nil) {
        _autoReadRoute = State(initialValue:
            initialAutoReadEntry.map {
                AutoReadRoute(entry: $0)
            })
    }

    struct AutoReadRoute: Identifiable, Hashable {
        var entry: ListeningHistoryEntry
        var id: UUID { entry.bookID }
    }

    enum GroupFilter: Hashable {
        case all, ungrouped, group(UUID)
    }

    private var importTypes: [UTType] {
        BookFormat.allImportable.compactMap { UTType(filenameExtension: $0) }
    }

    private var formatsPresent: [String] {
        Array(Set(store.books.map(\.format))).sorted()
    }

    /// 搜索+格式过滤（不含分组），分组折叠区在此基础上分节
    private var searchFormatBooks: [Book] {
        let filtered = store.books.filter { book in
            (selectedFormat == nil || book.format == selectedFormat)
                && (searchText.isEmpty
                    || book.title.localizedCaseInsensitiveContains(searchText)
                    || book.author.localizedCaseInsensitiveContains(searchText))
        }
        // 排序纯逻辑统一出口（D-54）：分组节/筛选/多选
        // 都在此排序结果上分节过滤，顺序一致
        return ShelfSortLogic.sorted(filtered,
                                     by: store.shelfSettings.sort)
    }

    private var filteredBooks: [Book] {
        switch groupFilter {
        case .all:
            return searchFormatBooks
        case .ungrouped:
            let ids = Set(BookGroupLogic.books(
                in: nil, from: store.books, groups: store.groups).map(\.id))
            return searchFormatBooks.filter { ids.contains($0.id) }
        case .group(let id):
            return searchFormatBooks.filter { $0.groupID == id }
        }
    }

    /// 书架自定义工具行（第六波）：布局/排序/封面大小，持久化
    private var shelfToolbar: some View {
        HStack(spacing: 10) {
            Picker("布局", selection: $store.shelfSettings.layout) {
                Image(systemName: "square.grid.2x2").tag(ShelfLayout.grid)
                Image(systemName: "list.bullet").tag(ShelfLayout.list)
            }
            .pickerStyle(.segmented)
            .frame(width: 92)
            Menu {
                Picker("排序", selection: $store.shelfSettings.sort) {
                    ForEach(ShelfSort.allCases) { Text($0.rawValue).tag($0) }
                }
            } label: {
                Label(store.shelfSettings.sort.rawValue, systemImage: "arrow.up.arrow.down")
                    .font(.footnote)
            }
            if store.shelfSettings.layout == .grid {
                Menu {
                    Picker("封面大小", selection: $store.shelfSettings.coverSize) {
                        ForEach(CoverSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("封面\(store.shelfSettings.coverSize.rawValue)",
                          systemImage: "rectangle.on.rectangle")
                        .font(.footnote)
                }
            }
            Spacer()
            if !store.books.isEmpty {
                Button(isSelecting ? "完成" : "多选") {
                    if isSelecting { exitSelection() }
                    else { isSelecting = true }
                }
                .font(.footnote)
            }
        }
    }

    var body: some View {
        NavigationStack { homeRoot }
    }

    private var homeRoot: some View {
        homeObservationModifiers(homeAlertModifiers(homeChrome))
    }

    private func homeAlertModifiers<Content: View>(_ content: Content) -> some View {
        content
                .alert("封面", isPresented: Binding(
                    get: { coverError != nil },
                    set: { if !$0 { coverError = nil } })) {
                    Button("好", role: .cancel) { coverError = nil }
                } message: {
                    Text(coverError ?? "")
                }
                .alert("数据提示", isPresented: Binding(
                    get: { store.loadWarning != nil },
                    set: { if !$0 { store.loadWarning = nil } })) {
                    Button("好", role: .cancel) { store.loadWarning = nil }
                } message: {
                    Text(store.loadWarning ?? "")
                }
                .alert("今日目标达成", isPresented: $showGoalAchieved) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text("今天已阅读 \(Int(store.todayReadingSeconds / 60)) 分钟，达到每日 \(store.dailyGoalMinutes) 分钟目标。")
                }
                .alert("朗读", isPresented: Binding(
                    get: { quickListenError != nil },
                    set: { if !$0 { quickListenError = nil } })) {
                    Button("好", role: .cancel) {
                        quickListenError = nil
                    }
                } message: {
                    Text(quickListenError ?? "")
                }
                .onChange(of: ttsPlayer.state) { _, state in
                    // 首页快速朗读失败明示（无 key/网络/
                    // 配置），不无声失败（D-81 同口径）；
                    // 书内朗读失败由阅读页弹窗，不重复
                    if case .failed(let message) = state,
                       quickListenBookID != nil,
                       quickListenBookID == ttsPlayer.currentBookID {
                        quickListenError = message
                        quickListenBookID = nil
                    }
                }
                .onAppear { checkGoalAchieved() }
                .navigationDestination(item: $librarySearchRoute) { route in
                    if let book = store.books.first(
                        where: { $0.id == route.bookID }) {
                        ReaderView(book: book, searchJump: route.jump)
                    }
                }
                .navigationDestination(item: $listReaderBookID) { id in
                    if let book = store.books.first(
                        where: { $0.id == id }) {
                        ReaderView(book: book)
                    }
                }
                .navigationDestination(item: $autoReadRoute) { route in
                    if let book = store.books.first(
                        where: { $0.id == route.entry.bookID }) {
                        ReaderView(book: book, resumeEntry: route.entry,
                                   isAutoReadLaunch: true)
                    }
                }
    }

    private func homeObservationModifiers<Content: View>(_ content: Content) -> some View {
        content
                .onChange(of: store.todayReadingSeconds) { _, _ in
                    checkGoalAchieved()
                }
                .onChange(of: store.groups) { _, groups in
                    // 筛选分组被删则回全部（审计 L6）
                    if case .group(let id) = groupFilter,
                       !groups.contains(where: { $0.id == id }) {
                        groupFilter = .all
                    }
                }
                .onChange(of: store.books) { _, _ in
                    if let format = selectedFormat,
                       !formatsPresent.contains(format) {
                        selectedFormat = nil
                    }
                    pruneSelectionToVisible()
                }
                // 筛选变化时剔除不可见已选，防批量删看不见的书
                .onChange(of: searchText) { _, _ in pruneSelectionToVisible() }
                .onChange(of: selectedFormat) { _, _ in pruneSelectionToVisible() }
                .onChange(of: groupFilter) { _, _ in pruneSelectionToVisible() }
                .alert("导入失败", isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } })) {
                    Button("好", role: .cancel) { importError = nil }
                } message: {
                    Text(importError ?? "")
                }
    }

    private var homeChrome: some View {
        // 滚动内容/呈现修饰符拆分（CI 类型检查超时预防），行为零变化
        homeSheetModifiers(homePresentationModifiers(homeScrollContent))
    }

    private var homeScrollContent: some View {
            ScrollView {
                // 首页重排（D-70）：书架优先一屏见书——统计并入
                // 目标卡、格式/分组筛选合并一行、工具行紧凑。
                // D-92：最近听书区去除（srv 要求），听书历史
                // 数据保留（冷启动定位/快速朗读续句仍用）
                VStack(alignment: .leading, spacing: 12) {
                    searchField
                    // WiFi 传书常驻状态入口（D-101）：启用后
                    // 离开传书页不关，首页可点进二维码页
                    // 查看/关闭，也可直接关闭
                    WiFiStatusEntry(server: store.wifiServer) {
                        showWiFi = true
                    }
                    if let current = store.continueReading, searchText.isEmpty, selectedFormat == nil, !isSelecting {
                        continueCard(current)
                    }
                    dailyGoalCard
                    filterChips
                    shelfToolbar
                    bookshelf
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
    }

    private func homePresentationModifiers<Content: View>(_ content: Content) -> some View {
        content
                .background(pageBackground.ignoresSafeArea())
                .navigationTitle("书房")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 16) {
                            Button { showImporter = true } label: {
                                Image(systemName: "plus.circle.fill").font(.title3)
                            }
                            .disabled(importProgressText != nil)
                            .accessibilityLabel("导入新书")
                            // 图标点按直开直关（D-104），
                            // 不打开页面；二维码走状态横条
                            WiFiToolbarButton(
                                server: store.wifiServer) {
                                store.configureWiFiServerIfNeeded()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("设置")
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if isSelecting { batchActionBar }
                }
                .overlay(alignment: .bottom) {
                    if let importProgressText {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(importProgressText)
                                .font(.caption).lineLimit(2)
                            Button("取消") { importTask?.cancel() }
                                .font(.caption)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.15),
                                radius: 8, y: 2)
                        .padding(.bottom, isSelecting ? 76 : 20)
                        .padding(.horizontal, 18)
                    }
                }
                // 首页听书悬浮球（D-82）：朗读进行中回首页
                // 也显示，不只书内；停止/试听不显示
                // 全局最上层（D-127）：盖导入进度/批量栏等
                // 首页浮层之上，与书内同层级口径
                .overlay {
                    if HomeListeningBallPolicy.visible(
                        isActive: ttsPlayer.isActive,
                        isPreview: ttsPlayer.isPreviewPlayback,
                        bookID: ttsPlayer.currentBookID) {
                        homeListeningBall
                            .zIndex(ReaderLayoutPolicy
                                .floatingBallZIndex)
                    }
                }
                .onChange(of: ttsPlayer.isActive) { _, active in
                    if !active { homeBallExpanded = false }
                }
    }

    /// 首页悬浮球（D-82）：与书内球同手势口径——点球
    /// 暂停/继续，长按展开（上下句/停止/点书名回书内
    /// 定位当前句），展开点外部收起；不透明底无阴影
    /// （D-78 防残影口径）
    private var homeListeningBall: some View {
        // D-100 与书内同样式：左侧圆形封面球 +
        // 胶囊条 + ×；点封面球展开全屏听书（不进书，
        // D-91 口径不变），长按展开旧面板（回书内定位）
        let book = store.books.first {
            $0.id == ttsPlayer.currentBookID
        }
        return GeometryReader { geo in
        ZStack {
            if homeBallExpanded {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) {
                            homeBallExpanded = false
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                if homeBallExpanded {
                    // 面板夹回屏内（D-108，与书内同口径）
                    homeBallPanel(width: ReaderLayoutPolicy
                        .ballPanelWidth(viewWidth: geo.size.width,
                                        natural: 260))
                        .offset(ReaderLayoutPolicy.ballPanelShift(
                            totalOffset: .zero,
                            panelWidth: ReaderLayoutPolicy
                                .ballPanelWidth(
                                    viewWidth: geo.size.width,
                                    natural: 260),
                            panelHeight: 196,
                            viewWidth: geo.size.width,
                            viewHeight: geo.size.height,
                            bottomPadding: isSelecting ? 84 : 28))
                        .transition(.opacity)
                }
                HStack(spacing: 10) {
                    CoverBallView(book: book)
                        .contentShape(Circle())
                        .onTapGesture {
                            homeBallExpanded = false
                            showHomeFullscreen = true
                        }
                        .onLongPressGesture(minimumDuration: 0.45) {
                            ListeningBallHaptics.expand()
                            withAnimation(.easeOut(duration: 0.18)) {
                                homeBallExpanded.toggle()
                            }
                        }
                        .accessibilityLabel(
                            "封面球：点按展开全屏听书，长按展开控制面板")
                    if ListeningControlPolicy.capsuleVisible(
                        isActive: ttsPlayer.isActive) {
                        ListeningCapsuleBar(
                            isPlaying: ttsPlayer.state != .paused,
                            canPrevious:
                                ttsPlayer.currentSentenceIndex > 0,
                            canNext: ttsPlayer.currentSentenceIndex + 1
                                < ttsPlayer.sentences.count,
                            onPrevious: {
                                ttsPlayer.jumpToSentence(
                                    ttsPlayer.currentSentenceIndex - 1)
                            },
                            onToggle: {
                                if ttsPlayer.state == .paused {
                                    ttsPlayer.resume()
                                } else { ttsPlayer.pause() }
                            },
                            onNext: {
                                ttsPlayer.jumpToSentence(
                                    ttsPlayer.currentSentenceIndex + 1)
                            },
                            onClose: {
                                homeBallExpanded = false
                                ttsPlayer.stopAndClearCallbacks()
                            })
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.bottom, isSelecting ? 84 : 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .bottomLeading)
        }
        }
        // 灵动岛点按进全屏（D-111）：在书内时阅读页
        // 自己接（带段落高亮），首页只在未进书时接
        .onReceive(NotificationCenter.default.publisher(
            for: .openFullscreenListening)) { _ in
            if ttsPlayer.isActive, listReaderBookID == nil,
               autoReadRoute == nil, librarySearchRoute == nil {
                showHomeFullscreen = true
            }
        }
        .fullScreenCover(isPresented: $showHomeFullscreen,
                         onDismiss: {
            if locateAfterHomeFullscreenDismiss {
                locateAfterHomeFullscreenDismiss = false
                // 进书定位当前句（D-150）：段锚点取
                // 播放器实时段下标，只定位不重播、
                // 朗读不中断（D-82 口径）
                guard let bookID = ttsPlayer.currentBookID,
                      ttsPlayer.currentChapterIndex >= 0
                else { return }
                let target = FullscreenLocatePolicy.target(
                    listeningChapter: ttsPlayer.currentChapterIndex,
                    paragraphIndices: ttsPlayer.paragraphIndices,
                    sentenceIndex: ttsPlayer.currentSentenceIndex)
                autoReadRoute = AutoReadRoute(entry:
                    HomeListeningBallPolicy.resumeEntry(
                        bookID: bookID,
                        bookTitle: ttsPlayer.nowPlayingTitle,
                        chapterIndex: ttsPlayer.currentChapterIndex,
                        chapterTitle: ttsPlayer.nowPlayingChapter,
                        sentenceIndex: ttsPlayer.currentSentenceIndex,
                        paragraphIndex: target?.paragraph,
                        history: store.listeningHistory))
            }
        }) {
            FullscreenListeningView(
                bookTitle: ttsPlayer.nowPlayingTitle,
                chapterTitle: ttsPlayer.nowPlayingChapter,
                onPlay: {
                    if ttsPlayer.state == .paused {
                        ttsPlayer.resume()
                    }
                },
                onStop: { ttsPlayer.stopAndClearCallbacks() },
                onLocate: {
                    locateAfterHomeFullscreenDismiss = true
                    showHomeFullscreen = false
                })
                .environmentObject(store)
                .environmentObject(ttsPlayer)
        }
        .sheet(isPresented: $showHomeTTS) {
            TTSView(chapter: nil, onPlayChapter: nil)
                .appAppearance()
        }
    }

    private func homeBallPanel(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                // 回书内定位当前句：只定位不重播，
                // 朗读不中断（D-82）
                guard let bookID = ttsPlayer.currentBookID else { return }
                homeBallExpanded = false
                autoReadRoute = AutoReadRoute(entry:
                    HomeListeningBallPolicy.resumeEntry(
                        bookID: bookID,
                        bookTitle: ttsPlayer.nowPlayingTitle,
                        chapterIndex: ttsPlayer.currentChapterIndex,
                        chapterTitle: ttsPlayer.nowPlayingChapter,
                        sentenceIndex: ttsPlayer.currentSentenceIndex,
                        history: store.listeningHistory))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ttsPlayer.nowPlayingTitle)
                        .font(.subheadline.bold()).lineLimit(1)
                    Text(ttsPlayer.nowPlayingChapter)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            Text("第 \(max(ttsPlayer.currentSentenceIndex + 1, 1))/\(ttsPlayer.sentences.count) 句 · 已缓存 \(ttsPlayer.cacheProgress.cachedSentences)/\(ttsPlayer.cacheProgress.plannedSentences) 句 · 点书名回书内")
                .font(.caption2).monospacedDigit()
                .foregroundStyle(.secondary)
            // 降级状态可点立即重试（D-157）
            FallbackRetryStatusView(player: ttsPlayer,
                                    tint: accent)
            // 缓存进度条（D-84）：与书内展开面板同口径
            ProgressView(value: ttsPlayer.cacheProgress.aheadFraction)
                .scaleEffect(y: 0.6)
            HStack(spacing: 18) {
                homeBallButton("上一句", icon: "backward.fill") {
                    ttsPlayer.jumpToSentence(
                        ttsPlayer.currentSentenceIndex - 1)
                }
                homeBallButton(ttsPlayer.state == .paused
                               ? "继续" : "暂停",
                               icon: ttsPlayer.state == .paused
                               ? "play.fill" : "pause.fill") {
                    if ttsPlayer.state == .paused {
                        ttsPlayer.resume()
                    } else { ttsPlayer.pause() }
                }
                homeBallButton("下一句", icon: "forward.fill") {
                    ttsPlayer.jumpToSentence(
                        ttsPlayer.currentSentenceIndex + 1)
                }
                homeBallButton("停止", icon: "stop.fill") {
                    homeBallExpanded = false
                    ttsPlayer.stopAndClearCallbacks()
                }
            }
            // 进入配置（D-114）：直达听书配置页
            Button {
                homeBallExpanded = false
                showHomeTTS = true
            } label: {
                Label("进入配置", systemImage: "gearshape")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(accent.opacity(0.12),
                                in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: width, alignment: .leading)
        .background(pageBackground,
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(accent.opacity(0.4), lineWidth: 0.5))
    }

    private func homeBallButton(_ title: String, icon: String,
                                action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption2)
            }
        }
        .buttonStyle(.plain)
    }

    private func homeSheetModifiers<Content: View>(_ content: Content) -> some View {
        content
                .confirmationDialog(
                    "删除选中的 \(selectedBookIDs.count) 本书？",
                    isPresented: $showBatchDeleteConfirm,
                    titleVisibility: .visible) {
                    Button("删除 \(selectedBookIDs.count) 本",
                           role: .destructive) {
                        store.deleteBooks(ids: selectedBookIDs)
                        exitSelection()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(batchDeleteMessage)
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: .openDocumentImport)) { note in
                    guard let url = note.object as? URL else { return }
                    handleImport(.success([url]))
                }
                .fileImporter(isPresented: $showImporter,
                              allowedContentTypes: importTypes,
                              allowsMultipleSelection: true) { result in
                    handleImport(result)
                }
                .sheet(isPresented: $showSettings) { SettingsView().appAppearance() }
                .sheet(isPresented: $showWiFi) {
                    WiFiTransferView(server: store.wifiServer)
                        .appAppearance()
                }
                .sheet(isPresented: $showLibrarySearch,
                       onDismiss: {
                           if let route = pendingLibrarySearchRoute {
                               pendingLibrarySearchRoute = nil
                               librarySearchRoute = route
                           }
                       }) {
                    librarySearchSheet.appAppearance()
                }
                .sheet(isPresented: $showGroupManager) { GroupManagerView().appAppearance() }
                .sheet(item: $editTarget) { book in
                    BookInfoEditorView(book: book, isImport: false) { result in
                        saveEditedBook(book, result: result)
                    }
                    .appAppearance()
                }
                // 导入确认队列（D-58）：逐本编辑确认，id 切换重建
                // 编辑页状态；下滑关闭=取消全部待确认
                .sheet(isPresented: Binding(
                    get: { !pendingImports.isEmpty },
                    set: { if !$0 { cancelPendingImports() } })) {
                    if let book = pendingImports.first {
                        BookInfoEditorView(
                            book: book, isImport: true,
                            queueText: "待确认 \(pendingImportTotal - pendingImports.count + 1) / \(pendingImportTotal) 本",
                            onSave: { result in
                                confirmPendingImport(book, result: result)
                            },
                            onSkip: { skipPendingImport(book) },
                            onImportAllRemaining: { result in
                                importAllPending(book, result: result)
                            },
                            onCancelAll: { cancelPendingImports() })
                        .id(book.id)
                        .appAppearance()
                    }
                }
    }

    // MARK: - 区块

    private var searchField: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索书名或作者", text: $searchText)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(cardBackground,
                        in: RoundedRectangle(cornerRadius: 10))
            // 跨书全文搜索入口（D-89）：搜全部书籍正文
            Button {
                libraryQuery = searchText
                showLibrarySearch = true
            } label: {
                Label("全文", systemImage: "text.magnifyingglass")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)
            .disabled(store.books.isEmpty)
        }
    }

    /// 跨书全文搜索页（D-89）：结果按书分组，点结果进书
    /// 定位章+段高亮；逐本后台加载章节扫描不卡 UI，
    /// 新搜索取消旧任务旧结果不回填（同书内 D-53 口径）
    private var librarySearchSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索全部书籍正文", text: $libraryQuery)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { runLibrarySearch() }
                    if isLibrarySearching {
                        ProgressView().controlSize(.small)
                    }
                    Button("搜索") { runLibrarySearch() }
                        .disabled(libraryQuery.trimmingCharacters(
                            in: .whitespaces).isEmpty)
                }
                .padding(12)
                if isLibrarySearching, libraryGroups.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索全部书籍…")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if libraryGroups.isEmpty {
                    ContentUnavailableView(
                        librarySearched ? "没有找到" : "跨书全文搜索",
                        systemImage: "text.magnifyingglass",
                        description: Text(librarySearched
                            ? "全部书籍正文都没有命中，换个关键词试试。"
                            : "输入关键词搜索全部书籍正文，结果按书分组，点结果进书定位。"))
                        .frame(maxHeight: .infinity)
                } else {
                    List {
                        ForEach(libraryGroups) { group in
                            Section {
                                ForEach(group.hits) { hit in
                                    Button {
                                        pendingLibrarySearchRoute =
                                            LibrarySearchRoute(
                                                bookID: group.bookID,
                                                jump: SearchJumpTarget(
                                                    chapterIndex:
                                                        hit.chapterIndex,
                                                    paragraphIndex:
                                                        hit.paragraphIndex,
                                                    query:
                                                        libraryUsedQuery))
                                        showLibrarySearch = false
                                    } label: {
                                        VStack(alignment: .leading,
                                               spacing: 3) {
                                            Text(hit.chapterTitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Text(hit.excerpt)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                                .lineLimit(3)
                                        }
                                    }
                                }
                            } header: {
                                Text("《\(group.bookTitle)》· \(group.hits.count) 处")
                            }
                        }
                    }
                    if libraryGroups.reduce(0, { $0 + $1.hits.count })
                        >= LibrarySearchAccumulator.totalLimit {
                        Text("只显示前 \(LibrarySearchAccumulator.totalLimit) 条，请缩小关键词。")
                            .font(.caption2).foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    }
                }
            }
            .navigationTitle("跨书全文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear {
                librarySearchTask?.cancel()
                librarySearchWorkTask?.cancel()
                isLibrarySearching = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func runLibrarySearch() {
        librarySearchTask?.cancel()
        librarySearchWorkTask?.cancel()
        let query = libraryQuery
        libraryUsedQuery = query
        // 主线程快照：书+目录+该书显示形态（繁体按书设置，
        // 与书内搜索同口径）；章节逐本后台加载不驻内存
        let snapshot = store.books.map { book in
            (book: book, dir: store.bookDir(book),
             traditional: store.effectiveSettings(
                bookID: book.id).traditional)
        }
        isLibrarySearching = true
        librarySearched = false
        let work = Task.detached(priority: .userInitiated) {
            var accumulator = LibrarySearchAccumulator()
            for entry in snapshot {
                if Task.isCancelled { break }
                let chapters = LibraryStore.loadChapters(
                    book: entry.book, bookDir: entry.dir)
                let hits = BookSearch.search(
                    chapters: chapters, query: query,
                    traditional: entry.traditional,
                    limit: accumulator.nextBookLimit,
                    shouldContinue: { !Task.isCancelled })
                if !accumulator.add(bookID: entry.book.id,
                                    bookTitle: entry.book.title,
                                    hits: hits) {
                    break
                }
            }
            return accumulator.groups
        }
        librarySearchWorkTask = work
        librarySearchTask = Task {
            let groups = await work.value
            guard !Task.isCancelled else { return }
            libraryGroups = groups
            isLibrarySearching = false
            librarySearched = true
        }
    }

    private func continueCard(_ book: Book) -> some View {
        NavigationLink { ReaderView(book: book) } label: {
            HStack(spacing: 12) {
                CoverView(book: book, width: 42, height: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text("继续阅读").font(.caption).foregroundStyle(.secondary)
                    Text(book.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    ProgressView(value: book.progress)
                        .tint(accent)
                    Text("第 \(book.currentChapter + 1) / \(book.totalChapters) 章 · \(Int(book.progress * 100))%")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    /// 统计一行小字（D-70）：并入目标卡，不再四卡占屏
    private var statsLine: some View {
        Text("藏书 \(store.books.count) · 在读 \(store.readingCount) · "
             + "时长 \(ReadingStatsFormat.duration(seconds: store.totalReadingSeconds)) · "
             + "已读 \(ReadingStatsFormat.characters(store.totalReadCharacters))字")
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
    }

    /// 格式+分组筛选合并一行横滑（D-70）：格式在前、
    /// 分隔线、分组与管理在后，筛选逻辑不变
    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                chip(title: "全部", selected: selectedFormat == nil) { selectedFormat = nil }
                ForEach(formatsPresent, id: \.self) { format in
                    chip(title: format.uppercased(), selected: selectedFormat == format) {
                        selectedFormat = format
                    }
                }
                Divider().frame(height: 18)
                chip(title: "全部分组", selected: groupFilter == .all) {
                    groupFilter = .all
                }
                chip(title: "未分组（\(store.bookCount(inGroup: nil))）",
                     selected: groupFilter == .ungrouped) {
                    groupFilter = .ungrouped
                }
                ForEach(store.groups) { group in
                    chip(title: "\(group.name)（\(store.bookCount(inGroup: group.id))）",
                         selected: groupFilter == .group(group.id)) {
                        groupFilter = .group(group.id)
                    }
                }
                Button { showGroupManager = true } label: {
                    Label("管理分组", systemImage: "folder.badge.gearshape")
                        .font(.footnote)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(cardBackground, in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(selected ? accent : cardBackground,
                            in: Capsule())
                .foregroundStyle(selected ? (colorScheme == .dark ? Color.black : Color.white) : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 每日目标与分组（第十二波 D-50）

    private var dailyGoalCard: some View {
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
                Text(store.dailyGoalAchieved ? "今日目标已达成" : "每日阅读目标")
                    .font(.footnote.bold())
                Text("今日已读 \(Int(store.todayReadingSeconds / 60)) / \(store.dailyGoalMinutes) 分钟")
                    .font(.caption).foregroundStyle(.secondary)
                statsLine
            }
            Spacer()
            if store.dailyGoalAchieved {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(accent).font(.title3)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 14))
    }

    /// 达成提示：同一天只弹一次（goalCelebratedDayKey 持久化）
    private func checkGoalAchieved() {
        let today = DailyGoalLogic.dayKey(for: Date())
        guard store.dailyGoalAchieved,
              store.goalCelebratedDayKey != today else { return }
        store.goalCelebratedDayKey = today
        showGoalAchieved = true
    }

    /// 已导入编辑保存（D-58）：信息与封面一并落盘，
    /// 书架 @Published 即时刷新
    private func saveEditedBook(_ book: Book,
                                result: BookInfoEditResult) {
        guard store.updateBookInfo(bookID: book.id, title: result.title,
                                   author: result.author,
                                   groupID: result.groupID) else {
            coverError = "书名不能为空，信息未保存"
            return
        }
        switch result.cover {
        case .keep:
            break
        case .replace(let data):
            do {
                try store.setCustomCover(bookID: book.id, imageData: data)
            } catch {
                coverError = error.localizedDescription
            }
        case .remove:
            store.removeCustomCover(bookID: book.id)
        }
    }

    private func applying(_ result: BookInfoEditResult,
                          to book: Book) -> Book {
        // 编辑页已保证书名非空，兜底回原书不丢导入
        BookInfoEditLogic.applying(title: result.title,
                                   author: result.author,
                                   groupID: result.groupID,
                                   to: book) ?? book
    }

    private func confirmPendingImport(_ book: Book,
                                      result: BookInfoEditResult) {
        var coverData: Data? = nil
        if case .replace(let data) = result.cover { coverData = data }
        do {
            try store.commitPrepared(applying(result, to: book),
                                     coverData: coverData)
        } catch {
            store.discardPrepared([book])
            pendingImportErrors.append(
                "\(book.title)：\(error.localizedDescription)")
        }
        pendingImports.removeAll { $0.id == book.id }
        finishPendingImportsIfDone()
    }

    private func skipPendingImport(_ book: Book) {
        store.discardPrepared([book])
        pendingImports.removeAll { $0.id == book.id }
        finishPendingImportsIfDone()
    }

    /// 全部直接导入：当前本用已编辑信息，其余按解析结果
    /// 直接入架，不再逐本确认
    private func importAllPending(_ book: Book,
                                  result: BookInfoEditResult) {
        let rest = pendingImports.filter { $0.id != book.id }
        var coverData: Data? = nil
        if case .replace(let data) = result.cover { coverData = data }
        do {
            try store.commitPrepared(applying(result, to: book),
                                     coverData: coverData)
        } catch {
            store.discardPrepared([book])
            pendingImportErrors.append(
                "\(book.title)：\(error.localizedDescription)")
        }
        for pending in rest {
            do { try store.commitPrepared(pending) }
            catch {
                store.discardPrepared([pending])
                pendingImportErrors.append(
                    "\(pending.title)：\(error.localizedDescription)")
            }
        }
        pendingImports = []
        finishPendingImportsIfDone()
    }

    private func cancelPendingImports() {
        guard !pendingImports.isEmpty else { return }
        store.discardPrepared(pendingImports)
        pendingImports = []
        finishPendingImportsIfDone()
    }

    private func finishPendingImportsIfDone() {
        guard pendingImports.isEmpty else { return }
        pendingImportTotal = 0
        if !pendingImportErrors.isEmpty {
            importError = pendingImportErrors.joined(separator: "\n")
            pendingImportErrors = []
        }
    }

    // MARK: - 首页快速朗读（D-85）

    private func isCurrentListening(_ book: Book) -> Bool {
        ttsPlayer.isActive && !ttsPlayer.isPreviewPlayback
            && ttsPlayer.currentBookID == book.id
    }

    private func badgeIsPause(_ book: Book) -> Bool {
        QuickListenPolicy.badgeIsPause(
            isCurrentBook: isCurrentListening(book),
            isPlayingOrSynthesizing: ttsPlayer.state == .playing
                || ttsPlayer.state == .synthesizing)
    }

    /// 首页直接朗读该书：正在朗读该书则暂停/继续；
    /// 否则后台加载章节，从听书历史（无则当前进度
    /// 章首）起播，复用书内句计划/引擎/过滤/规则，
    /// 首页悬浮球随之出现（D-82），失败弹窗明示
    private func startQuickListen(_ book: Book) {
        if isCurrentListening(book) {
            if ttsPlayer.state == .paused {
                ttsPlayer.resume()
            } else {
                ttsPlayer.pause()
            }
            return
        }
        quickListenToken += 1
        let token = quickListenToken
        quickListenBookID = book.id
        Task { @MainActor in
            let chapters = await store.chaptersAsync(for: book)
            guard token == quickListenToken else { return }
            guard !chapters.isEmpty else {
                quickListenError = "《\(book.title)》没有可朗读的章节。"
                quickListenBookID = nil
                return
            }
            let start = QuickListenPolicy.startPoint(
                history: store.listeningHistory, bookID: book.id,
                currentChapter: book.currentChapter,
                chapterCount: chapters.count)
            quickSleepRemaining = SleepChapterPolicy
                .initialRemaining(
                    sleepChapters: store.ttsSettings.sleepChapters)
            // D-91：首页起播不进书不弹全屏，只播+
            // 悬浮球；enterFullscreenOnPlay 只管书内
            // 起播（ReaderView），此处不消费该设置
            playQuickChapter(book: book, chapters: chapters,
                             index: start.chapter,
                             fromSentence: start.sentence,
                             isAutoContinue: false)
        }
    }

    /// 与阅读页 playChapter 同口径：正文替换/按段
    /// 跳过（简繁+替换显示文本判定）/句计划/历史/
    /// 跨章连续与按章睡眠，首页起播不进书也续章
    private func playQuickChapter(book: Book, chapters: [Chapter],
                                  index: Int, fromSentence: Int,
                                  isAutoContinue: Bool) {
        guard chapters.indices.contains(index) else { return }
        let chapter = chapters[index]
        let settings = store.effectiveSettings(bookID: book.id)
        var planChapter = chapter
        planChapter.title = TextRuleEngine.applyReplacements(
            chapter.title, rules: store.replacementRules,
            bookID: book.id)
        planChapter.paragraphs = chapter.paragraphs.map {
            TextRuleEngine.applyReplacements(
                $0, rules: store.replacementRules, bookID: book.id)
        }
        let skipped: Set<Int>
        if store.paragraphSkipRules.contains(
            where: { $0.applies(to: book.id) }) {
            skipped = ParagraphSkipEngine.skippedIndices(
                paragraphs: chapter.paragraphs.map {
                    TextRuleEngine.applyReplacements(
                        ChineseConverter.convert(
                            $0, traditional: settings.traditional),
                        rules: store.replacementRules,
                        bookID: book.id)
                },
                rules: store.paragraphSkipRules,
                bookID: book.id).skip
        } else {
            skipped = []
        }
        let plan = ChapterSentencePlanner.plan(
            chapter: planChapter, settings: store.ttsSettings,
            rules: store.filterRules, skippedParagraphs: skipped)
        guard !plan.sentences.isEmpty else {
            quickListenError = "《\(book.title)》本章没有可朗读内容。"
            quickListenBookID = nil
            return
        }
        let startSentence = min(max(fromSentence, 0),
                                plan.sentences.count - 1)
        ttsPlayer.play(sentences: plan.sentences, from: startSentence,
                       settings: store.ttsSettings,
                       title: book.title, chapterTitle: chapter.title,
                       pauseOverrides: plan.pauseOverrides,
                       dialogueFlags: plan.dialogueFlags,
                       nrsConfig: store.selectedNRSConfig,
                       pronunciationRules: TextRuleEngine
                           .applicablePronunciations(
                               store.pronunciationRules,
                               bookID: book.id),
                       resetSleepTimer: !isAutoContinue,
                       isFinalSleepChapter: quickSleepRemaining == 1,
                       bookID: book.id, chapterIndex: index,
                       paragraphIndices: plan.paragraphIndices)
        // play() 内清回调，起播后挂跨章续读（同书内）
        let token = quickListenToken
        ttsPlayer.onNaturalFinish = {
            let decision = SleepChapterPolicy.afterChapterFinished(
                remaining: quickSleepRemaining,
                continuousEnabled: store.ttsSettings.continuousChapter,
                hasNext: index + 1 < chapters.count)
            guard token == quickListenToken,
                  decision.shouldContinue,
                  index + 1 < chapters.count else { return }
            quickSleepRemaining = decision.remaining
            let pauseMs = ContinuousChapterPolicy.pauseMs(
                settings: store.ttsSettings)
            Task { @MainActor in
                if pauseMs > 0 {
                    try? await Task.sleep(
                        nanoseconds: UInt64(pauseMs) * 1_000_000)
                }
                guard token == quickListenToken else { return }
                playQuickChapter(book: book, chapters: chapters,
                                 index: index + 1, fromSentence: 0,
                                 isAutoContinue: true)
            }
        }
    }

    /// 长按菜单：移入分组 / 编辑书籍信息（书名作者封面分组，D-58）/ 删除
    @ViewBuilder
    private func bookContextMenu(_ book: Book) -> some View {
        Button {
            startQuickListen(book)
        } label: {
            Label(isCurrentListening(book)
                  && ttsPlayer.state != .paused ? "暂停朗读" : "朗读",
                  systemImage: isCurrentListening(book)
                  && ttsPlayer.state != .paused
                  ? "pause.fill" : "play.fill")
        }
        Menu {
            Button {
                store.moveBook(bookID: book.id, toGroup: nil)
            } label: {
                Label("未分组", systemImage: book.groupID == nil
                      ? "checkmark" : "tray")
            }
            ForEach(store.groups) { group in
                Button {
                    store.moveBook(bookID: book.id, toGroup: group.id)
                } label: {
                    Label(group.name, systemImage: book.groupID == group.id
                          ? "checkmark" : "folder")
                }
            }
            Button { showGroupManager = true } label: {
                Label("新建分组…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("移入分组", systemImage: "folder")
        }
        Button {
            editTarget = book
        } label: {
            Label("编辑书籍信息", systemImage: "pencil")
        }
        Button {
            isSelecting = true
            selectedBookIDs = [book.id]
        } label: {
            Label("多选", systemImage: "checkmark.circle")
        }
        Button(role: .destructive) { store.delete(book) } label: {
            Label("删除", systemImage: "trash")
        }
    }

    // MARK: - 批量多选（第十三波 D-52；最近听书区 D-92 去除，历史数据保留）

    private var batchDeleteMessage: String {
        let titles = store.books
            .filter { selectedBookIDs.contains($0.id) }
            .map(\.title)
        let listed = titles.prefix(3).joined(separator: "、")
        let suffix = titles.count > 3 ? " 等 \(titles.count) 本" : ""
        return "将删除：\(listed)\(suffix)。原书、进度、书签、笔记与听书记录一并删除，不可恢复。"
    }

    private func exitSelection() {
        isSelecting = false
        selectedBookIDs = []
    }

    private func pruneSelectionToVisible() {
        guard isSelecting else { return }
        selectedBookIDs = ShelfSelectionLogic.pruning(
            selectedBookIDs, visibleBookIDs: filteredBooks.map(\.id))
    }

    private var batchActionBar: some View {
        HStack(spacing: 14) {
            Text("已选 \(selectedBookIDs.count) 本")
                .font(.subheadline.bold())
            Button(ShelfSelectionLogic.isAllVisibleSelected(
                selected: selectedBookIDs,
                visibleBookIDs: filteredBooks.map(\.id))
                ? "取消全选" : "全选") {
                if ShelfSelectionLogic.isAllVisibleSelected(
                    selected: selectedBookIDs,
                    visibleBookIDs: filteredBooks.map(\.id)) {
                    selectedBookIDs = []
                } else {
                    selectedBookIDs = Set(filteredBooks.map(\.id))
                }
            }
            .font(.subheadline)
            Spacer()
            Menu {
                Button {
                    store.moveBooks(ids: selectedBookIDs, toGroup: nil)
                    exitSelection()
                } label: {
                    Label("未分组", systemImage: "tray")
                }
                ForEach(store.groups) { group in
                    Button {
                        store.moveBooks(ids: selectedBookIDs,
                                        toGroup: group.id)
                        exitSelection()
                    } label: {
                        Label(group.name, systemImage: "folder")
                    }
                }
                Button { showGroupManager = true } label: {
                    Label("新建分组…", systemImage: "folder.badge.plus")
                }
            } label: {
                Label("移入分组", systemImage: "folder")
                    .font(.subheadline)
            }
            .disabled(selectedBookIDs.isEmpty)
            Button(role: .destructive) {
                showBatchDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash").font(.subheadline)
            }
            .disabled(selectedBookIDs.isEmpty)
            Button("完成") { exitSelection() }
                .font(.subheadline.bold())
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.bar)
    }

    /// 多选选中角标
    @ViewBuilder
    private func selectionBadge(_ book: Book) -> some View {
        if isSelecting {
            Image(systemName: selectedBookIDs.contains(book.id)
                  ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selectedBookIDs.contains(book.id)
                                 ? accent : .secondary)
                .background(Circle().fill(cardBackground))
        }
    }

    @ViewBuilder
    private var bookshelf: some View {
        if store.books.isEmpty {
            ContentUnavailableView {
                Label("书架是空的", systemImage: "books.vertical")
            } description: {
                Text("点左上角 ＋ 导入，或 WiFi 传书")
            }
            .padding(.top, 30)
        } else if filteredBooks.isEmpty {
            Text("没有符合条件的书").foregroundStyle(.secondary).padding(.top, 20)
        } else if groupFilter == .all, !store.groups.isEmpty {
            // 全部分组视图：按分组分节可折叠（未分组在前）
            VStack(alignment: .leading, spacing: 18) {
                groupSection(title: "未分组",
                             books: sectionBooks(groupID: nil),
                             collapsed: ungroupedCollapsed) {
                    ungroupedCollapsed.toggle()
                }
                ForEach(store.groups) { group in
                    groupSection(title: group.name,
                                 books: sectionBooks(groupID: group.id),
                                 collapsed: collapsedGroups.contains(group.id)) {
                        if collapsedGroups.contains(group.id) {
                            collapsedGroups.remove(group.id)
                        } else {
                            collapsedGroups.insert(group.id)
                        }
                    }
                }
            }
        } else {
            bookCollection(filteredBooks)
        }
    }

    private func sectionBooks(groupID: UUID?) -> [Book] {
        let ids = Set(BookGroupLogic.books(
            in: groupID, from: store.books, groups: store.groups).map(\.id))
        return searchFormatBooks.filter { ids.contains($0.id) }
    }

    @ViewBuilder
    private func groupSection(title: String, books: [Book],
                              collapsed: Bool,
                              toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: collapsed
                          ? "chevron.right" : "chevron.down")
                        .font(.caption.bold())
                    Text("\(title)（\(books.count)）")
                        .font(.headline)
                    Spacer()
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            if !collapsed {
                if books.isEmpty {
                    Text("暂无书籍，长按书可移入分组")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    bookCollection(books)
                }
            }
        }
    }

    /// 书架格子外壳：多选模式点按切换选中（不导航、无长按
    /// 菜单），普通模式导航阅读+长按菜单。筛选/分组节
    /// 共用同一 collection，多选在各视图一致可用（D-52）。
    @ViewBuilder
    private func bookItem<Content: View>(
        _ book: Book, @ViewBuilder content: () -> Content) -> some View {
        if isSelecting {
            Button {
                selectedBookIDs = ShelfSelectionLogic.toggling(
                    book.id, in: selectedBookIDs)
            } label: {
                content()
                    .overlay(alignment: .topTrailing) {
                        selectionBadge(book).padding(4)
                    }
                    .opacity(selectedBookIDs.contains(book.id) ? 1 : 0.75)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink { ReaderView(book: book) } label: {
                content()
            }
            .buttonStyle(.plain)
            .contextMenu { bookContextMenu(book) }
        }
    }

    private func listCell(_ book: Book) -> some View {
        HStack(spacing: 12) {
            CoverView(book: book, width: 44, height: 62)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.subheadline).lineLimit(1)
                    .foregroundStyle(.primary)
                Text(book.author.isEmpty ? book.formatLabel
                     : "\(book.author) · \(book.formatLabel)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if book.progress > 0 {
                    ProgressView(value: book.progress)
                        .tint(accent)
                }
            }
            Spacer()
            if book.progress > 0 {
                Text("\(Int(book.progress * 100))%")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(cardBackground,
                    in: RoundedRectangle(cornerRadius: 12))
    }

    private func gridCell(_ book: Book, cover: CoverSize) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(book: book, width: cover.width, height: cover.height)
            Text(book.title).font(.subheadline).lineLimit(2)
                .foregroundStyle(.primary)
            HStack(spacing: 4) {
                Text(book.formatLabel)
                    .font(.caption2.bold())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(accent.opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 4))
                if book.progress > 0 {
                    Text("\(Int(book.progress * 100))%")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: cover.width, alignment: .leading)
    }

    @ViewBuilder
    private func bookCollection(_ books: [Book]) -> some View {
        if store.shelfSettings.layout == .list {
            LazyVStack(spacing: 12) {
                ForEach(books) { book in
                    if isSelecting {
                        bookItem(book) { listCell(book) }
                    } else {
                        // 列表左滑快速朗读（D-85/D-94）：
                        // 第一段露出可点按钮，滑到第二段
                        // 全滑松手朗读；行内容非导航链接，
                        // 朗读不进书，点行才进书
                        SwipeToListenRow(
                            isPause: badgeIsPause(book),
                            accent: accent,
                            onPlay: { startQuickListen(book) },
                            onOpen: { listReaderBookID = book.id }) {
                            listCell(book)
                                .contentShape(Rectangle())
                                .contextMenu { bookContextMenu(book) }
                        }
                    }
                }
            }
        } else {
            let cover = store.shelfSettings.coverSize
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cover.width), spacing: 16)],
                      spacing: 20) {
                ForEach(books) { book in
                    bookItem(book) { gridCell(book, cover: cover) }
                        .frame(width: cover.width)
                        .overlay(alignment: .topTrailing) {
                            // 封面右下角播放角标（D-85）：
                            // 放导航链接外层，点按只朗读
                            // 不进书；多选模式不显示
                            if !isSelecting {
                                Button {
                                    startQuickListen(book)
                                } label: {
                                    Image(systemName: badgeIsPause(book)
                                          ? "pause.circle.fill"
                                          : "play.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(accent)
                                        .background(Circle()
                                            .fill(pageBackground))
                                }
                                .buttonStyle(.plain)
                                .padding(.top, cover.height - 34)
                                .padding(.trailing, 4)
                                .accessibilityLabel(
                                    badgeIsPause(book)
                                    ? "暂停朗读" : "朗读")
                            }
                        }
                }
            }
        }
    }

    // MARK: - 导入

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            importError = error.localizedDescription
        case .success(let urls):
            guard importProgressText == nil,
                  pendingImports.isEmpty else { return }
            importProgressText = "准备导入…"
            importTask = Task {
                // 安全作用域在整个异步解析期间持有（D-53）
                let scopedURLs = urls.filter {
                    $0.startAccessingSecurityScopedResource()
                }
                // 解析后不直接入架（D-58）：进确认队列逐本
                // 编辑书名/作者/封面/分组，确认才入架
                let prepared = await store.prepareBooksAsync(
                    from: urls) {
                    importProgressText = $0
                }
                for url in scopedURLs {
                    url.stopAccessingSecurityScopedResource()
                }
                importProgressText = nil
                importTask = nil
                pendingImportErrors = prepared.errors
                if prepared.books.isEmpty {
                    finishPendingImportsIfDone()
                } else {
                    pendingImports = prepared.books
                    pendingImportTotal = prepared.books.count
                }
            }
        }
    }
}

/// 无封面图时的色块封面（书名竖排感 + 格式角标在外层）
struct CoverView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    /// 首页听书悬浮球展开态（D-82）
    @State private var homeBallExpanded = false
    let book: Book
    var width: CGFloat
    var height: CGFloat

    private static let palette: [(Color, Color)] = [
        (Color(red: 0.13, green: 0.42, blue: 0.33), .white),
        (Color(red: 0.55, green: 0.25, blue: 0.20), .white),
        (Color(red: 0.20, green: 0.30, blue: 0.55), .white),
        (Color(red: 0.85, green: 0.72, blue: 0.45), Color(red: 0.30, green: 0.22, blue: 0.10)),
        (Color(red: 0.35, green: 0.25, blue: 0.45), .white),
        (Color(red: 0.25, green: 0.25, blue: 0.27), Color(red: 0.90, green: 0.85, blue: 0.70)),
    ]

    var body: some View {
        // 自定义封面优先（第十二波 D-50），无则色块封面
        if let image = store.customCoverImage(for: book) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        } else {
            defaultCover
        }
    }

    private var defaultCover: some View {
        let colors = Self.palette[abs(book.coverSeed) % Self.palette.count]
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(colors.0)
            Rectangle().fill(Color.black.opacity(0.18)).frame(width: 5)
            Text(book.title)
                .font(.system(size: width * 0.16, weight: .semibold, design: .serif))
                .foregroundStyle(colors.1)
                .lineLimit(4)
                .padding(.leading, 12).padding(.top, 10).padding(.trailing, 8)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}


/// 分组管理（第十二波 D-50）：新建/改名/删除，删组书回未分组。
struct GroupManagerView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    /// 首页听书悬浮球展开态（D-82）
    @State private var homeBallExpanded = false
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var renaming: BookGroup?
    @State private var renameText = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                newGroupSection
                existingGroupsSection
            }
            .denseSettingsForm()
            .navigationTitle("书架分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("改名", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } })) {
                TextField("分组名", text: $renameText)
                Button("保存") {
                    if let group = renaming {
                        do {
                            try store.renameGroup(id: group.id,
                                                  name: renameText)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    renaming = nil
                }
                Button("取消", role: .cancel) { renaming = nil }
            }
            .alert("分组", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var newGroupSection: some View {
        Section("新建分组") {
            HStack {
                TextField("分组名", text: $newName)
                    .autocorrectionDisabled()
                Button("添加") {
                    do {
                        _ = try store.createGroup(name: newName)
                        newName = ""
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .disabled(newName.trimmingCharacters(
                    in: .whitespaces).isEmpty)
            }
        }
    }

    private var existingGroupsSection: some View {
        Section("已有分组") {
            if store.groups.isEmpty {
                Text("暂无分组").foregroundStyle(.secondary)
            }
            ForEach(store.groups) { group in
                HStack {
                    Label(group.name, systemImage: "folder")
                    Spacer()
                    Text("\(store.bookCount(inGroup: group.id)) 本")
                        .foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button(role: .destructive) {
                        store.deleteGroup(id: group.id)
                    } label: {
                        Label("删除分组", systemImage: "trash")
                    }
                    Button {
                        renaming = group
                        renameText = group.name
                    } label: {
                        Label("改名", systemImage: "pencil")
                    }
                }
            }
            Text("删除分组不删书，组内书回到未分组。长按书架上的书可移入分组。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// 列表左滑快速朗读行（D-85/D-94）：书架列表是
/// LazyVStack 无系统 swipeActions，自实现两段——
/// 第一段左滑露出按钮，松手后点按钮朗读/暂停；
/// 继续滑到第二段全滑阈值松手直接朗读。行内容
/// 不是 NavigationLink（全滑松手曾误触发链接
/// 进书），点行经 onOpen 程序化导航，露出态点
/// 行只收起；纵向滚动不拦截，右滑/小位移回弹
private struct SwipeToListenRow<Content: View>: View {
    var isPause: Bool
    var accent: Color
    var onPlay: () -> Void
    var onOpen: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var revealed = false

    private var revealWidth: CGFloat {
        QuickListenPolicy.swipeRevealWidth
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // 露出按钮可点（D-94）：一段松手后点按
            // 朗读/暂停并收起，不进书
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    offset = 0
                    revealed = false
                }
                if QuickListenPolicy.swipeButtonTap() == .play {
                    onPlay()
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: isPause
                          ? "pause.fill" : "play.fill")
                    Text(isPause ? "暂停" : "朗读")
                        .font(.caption2)
                }
                .foregroundStyle(.white)
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity)
                .background(accent,
                            in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(offset < -8 ? 1 : 0)
            .allowsHitTesting(revealed)
            .accessibilityLabel(isPause ? "暂停朗读" : "朗读")
            content()
                .offset(x: offset)
                .onTapGesture {
                    // 点行判定（D-94）：未露出进书，
                    // 露出态只收起；拖拽后点按不触发
                    switch QuickListenPolicy
                        .swipeRowTap(revealed: revealed) {
                    case .open:
                        onOpen()
                    case .close, .play:
                        withAnimation(.easeOut(duration: 0.18)) {
                            offset = 0
                            revealed = false
                        }
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 18)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) else { return }
                            let base: CGFloat = revealed
                                ? -revealWidth : 0
                            offset = min(0, max(-240, base + dx))
                        }
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) else {
                                withAnimation(
                                    .easeOut(duration: 0.18)) {
                                    offset = revealed
                                        ? -revealWidth : 0
                                }
                                return
                            }
                            // 两段判定（D-94）：全滑松手
                            // 朗读不进书，第一段露按钮
                            switch QuickListenPolicy
                                .swipeOutcome(offset: offset) {
                            case .play:
                                withAnimation(
                                    .easeOut(duration: 0.18)) {
                                    offset = 0
                                    revealed = false
                                }
                                onPlay()
                            case .reveal:
                                withAnimation(
                                    .easeOut(duration: 0.18)) {
                                    offset = -revealWidth
                                    revealed = true
                                }
                            case .close:
                                withAnimation(
                                    .easeOut(duration: 0.18)) {
                                    offset = 0
                                    revealed = false
                                }
                            }
                        })
        }
    }
}

/// WiFi 呼吸灯图标（D-102）：服务启用时透明度与
/// 光晕脉动，停用恢复静态。减动效开启时不脉动。
struct BreathingWiFiIcon: View {
    var active: Bool
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Image(systemName: "wifi")
            .foregroundStyle(active ? Color.green : Color.primary)
            .opacity(active && pulsing ? 0.35 : 1)
            .scaleEffect(active && pulsing ? 1.12 : 1)
            .shadow(color: active
                    ? Color.green.opacity(pulsing ? 0.9 : 0.25)
                    : .clear,
                    radius: active && pulsing ? 7 : 2)
            .onAppear { updatePulse() }
            .onChange(of: active) { _, _ in updatePulse() }
            .onDisappear { pulsing = false }
    }

    private func updatePulse() {
        guard active, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.2)) {
                pulsing = false
            }
            return
        }
        pulsing = false
        withAnimation(.easeInOut(duration: 1.1)
            .repeatForever(autoreverses: true)) {
            pulsing = true
        }
    }
}

/// 工具栏 WiFi 图标按钮（D-102/D-104）：观察服务
/// 状态，启用时呼吸灯、停用静态；点按直接开启/
/// 关闭服务不打开页面。开启前先注入回调
/// （onWillStart），否则上传无人处理。
struct WiFiToolbarButton: View {
    @ObservedObject var server: WiFiTransferServer
    var onWillStart: () -> Void

    var body: some View {
        Button {
            if WiFiTransferPolicy.toggleAction(
                isRunning: server.isRunning,
                isStarting: server.isStarting) == .start {
                onWillStart()
            }
            server.toggle()
        } label: {
            BreathingWiFiIcon(
                active: server.isRunning || server.isStarting)
        }
        .accessibilityLabel(
            WiFiTransferPolicy.toolbarAccessibilityLabel(
                isRunning: server.isRunning,
                isStarting: server.isStarting))
    }
}

/// 首页 WiFi 传书状态入口（D-101）：服务运行/启动中
/// 才显示，点进二维码页查看，右侧可直接关闭。
/// 服务常驻 LibraryStore，离开传书页不关。
struct WiFiStatusEntry: View {
    @ObservedObject var server: WiFiTransferServer
    var onOpen: () -> Void

    var body: some View {
        if WiFiTransferPolicy.showsHomeEntry(
            isRunning: server.isRunning,
            isStarting: server.isStarting) {
            VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button(action: onOpen) {
                    HStack(spacing: 8) {
                        BreathingWiFiIcon(active: true)
                        Text(WiFiTransferPolicy.statusText(
                            isRunning: server.isRunning,
                            isStarting: server.isStarting,
                            address: server.address))
                            .font(.caption).lineLimit(1)
                        Spacer()
                        Text("查看二维码").font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button("关闭") { server.stop() }
                    .font(.caption)
            }
            // 图标直开失败/等待网络（D-104）：错误就地
            // 显示在横条，不用进传书页才看得到
            if let error = server.lastError {
                Text(error).font(.caption2)
                    .foregroundStyle(.red)
            }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.green.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel("WiFi 传书已开启，点按查看二维码")
        }
    }
}
