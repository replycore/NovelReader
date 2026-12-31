import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ImageIO

/// 阅读页：左右点按翻页、中央点按显隐菜单、目录跳章、进度条、
/// Aa 悬浮面板（D-38，不挡正文、改设置实时可见）与朗读面板。
struct ReaderView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @EnvironmentObject private var continuousCoordinator:
        ContinuousChapterCoordinator
    /// 整章预下载队列（D-131）：独立于页面，后台继续
    @ObservedObject private var downloads =
        ChapterDownloadManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var fontDownloads = FontDownloadManager.shared
    let book: Book

    @State private var chapters: [Chapter] = []
    @State private var chapterIndex: Int
    @State private var anchorParagraph = 0
    /// 滚动模式可见段集合（审计 M7）：书签/统计/章内进度
    /// 跟随实际滚动位置，不停在导航锚点
    @State private var visibleParagraphs: Set<Int> = []
    private var effectiveAnchor: Int {
        settings.pageTurnMode == .scroll
            ? (visibleParagraphs.min() ?? anchorParagraph)
            : anchorParagraph
    }
    @State private var showBars = true
    @State private var showTOC = false
    @State private var showAa = false
    /// Aa 打开定位分区（D-92 底栏布局直达页面区）
    @State private var showSleepTimer = false
    @State private var aaInitialTab: AaView.AaTab = .general
    /// Aa 草稿（D-71）：打开面板建草稿，改动实时预览，
    /// 保存才写 store，取消丢弃恢复原样
    @State private var aaDraftState: ReaderSettingsDraft?
    @State private var aaEnabledDraft = false
    @State private var showTTS = false
    /// 整章下载（D-131）：入队失败/已下载提示、
    /// 删除确认、句计划准备中
    @State private var downloadMessage: String?
    @State private var pendingDeleteDownloadChapter: Int?
    @State private var isPreparingDownloads = false
    /// 章节目录人工修正（D-132）：修正状态、改名/拆分/
    /// 合并/恢复目标、撤销快照（操作前修正，nil 快照
    /// 也是有效撤销目标，另用 hasUndoOverride 区分）
    @State private var overrideState = ChapterOverrideState.none
    @State private var renameTarget: Int?
    @State private var renameDraft = ""
    @State private var splitTarget: Int?
    @State private var splitParagraph: Int?
    @State private var splitTitleDraft = ""
    @State private var mergeTarget: Int?
    @State private var showRestoreOverride = false
    @State private var chapterEditError: String?
    @State private var undoOverrideSnapshot: ChapterOverride?
    @State private var hasUndoOverride = false
    /// 全屏听书（D-79）
    @State private var showFullscreenListening = false
    /// 全屏右上角定位（D-150）：收起动画完成
    /// （onDismiss）后再定位，防滚动/跳页被
    /// cover 盖住或与收起动画抢帧
    @State private var locateAfterFullscreenDismiss = false
    /// 翻页自动播放抑制：朗读跟随/自动续章引起的
    /// 锚点/章变化不算用户翻页，不触发重播
    @State private var suppressPageAutoPlay = false
    @State private var pageAutoPlayTask: Task<Void, Never>?
    @State private var showPageImage = false
    @State private var viewWidth: CGFloat = 390
    @State private var sliderValue: Double = 0
    // 翻页动画状态：方向/防重复触发/新页 z 序
    @State private var pageDirection = 1
    @State private var isPageAnimating = false
    // 仅动画期间为 1（新页盖旧页），动画毕归零；绝不递增累积，
    // 否则正文层级终将压过菜单栏截走点击（D-37）
    @State private var pageToken = 0
    // Aa 悬浮面板（D-38）：viewHeight 算默认 45% 高，aaPanelHeight
    // 为用户拖拽后的高度（0=未拖过，用默认），拖拽中记起始高
    @State private var viewHeight: CGFloat = 800
    @State private var aaPanelHeight: CGFloat = 0
    @State private var aaDragStartHeight: CGFloat?
    // 第九波 D-46：目录/书签页签、全文搜索、内嵌图放大、
    // 跨章连续等待、阅读计时、跳段定位
    @State private var tocTab = 0 // 0 目录 1 书签
    /// 目录页章节标题搜索（D-135）：输入即过滤目录，
    /// 点结果跳章；关目录清空，下次打开是完整目录
    @State private var tocSearchQuery = ""
    /// 目录分卷展开集（D-135）：nil=未手动展开过，
    /// 默认只展开当前章所在卷；手动展开/收起后以
    /// 本集为准，关目录重置回默认
    @State private var tocExpandedGroupIDs: Set<String>?
    /// 目录定位当前章（D-152）：当前章行是否在
    /// 可视区（行 onAppear/onDisappear 记账，划走
    /// 浮出「回到当前章」）；定位令牌触发滚动，
    /// 同值锚点也强制滚（D-103 同口径）
    @State private var tocCurrentRowVisible = true
    @State private var tocLocateToken = 0
    @State private var showSearch = false
    @State private var searchQuery = ""
    @State private var searchHits: [BookSearchHit] = []
    /// 全文搜索后台化（第十四波 D-53）：进行中标记 +
    /// 任务令牌，新搜索/关页作废旧结果不回填
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    /// 真正扫全章的 detached 任务：取消它才真停扫描
    /// （只取消外层等待任务停不了 detached，D-53）
    @State private var searchWorkTask: Task<[BookSearchHit], Never>?
    /// 笔记 Markdown 导出（D-53）
    @State private var showNotesExporter = false
    @State private var notesExportError: String?
    /// 搜索高亮词组（简繁变体，第十三波 D-52）：正文按
    /// 显示文本逐变体高亮，与搜索命中同坐标
    @State private var searchHighlightTerms: [String] = []
    @State private var zoomImageName: String?
    @State private var pendingAnchor: Int?
    /// 滚动定位请求（D-103）：段+令牌。锚点值未变
    /// （已在该段但滚走）或章节异步加载后锚点同值
    /// 时 onChange(anchor) 不触发，靠令牌变化强制
    /// scrollTo 命中段
    @State private var scrollRequestPara: Int?
    @State private var scrollRequestToken = 0
    /// 阅读位置节流保存（D-96）：滚动可见段变化频繁，
    /// 2 秒内只落盘一次，离页再无条件落盘。初值取
    /// 打开时刻：恢复定位滚动未落定前可见段是章首
    /// 一带，节流挡住它覆盖真位置
    @State private var lastPositionSaveAt = Date()
    @State private var readingAccumulator = ReadingTimeAccumulator()
    // 第十波 D-48：划线笔记编辑、按章睡眠剩余章数
    @State private var editingNoteParagraph: Int?
    /// 笔记编辑所属章（D-119）：卷页相邻章选字写笔记
    /// 不落当前章；nil=当前章（笔记列表入口）
    @State private var editingNoteChapter: Int?
    /// 选字浮动工具条（D-119）：选中文本+段+章+窗口矩形
    @State private var selectionToolbar: SelectionToolbarState?
    @State private var clearSelectionToken = 0
    @State private var translateText: String?
    /// 正文替换/读音/词典（D-72）：弹窗种类与字段
    @State private var ruleSheetKind: RuleSheetKind?
    @State private var ruleSource = ""
    @State private var ruleReplacement = ""
    @State private var rulePinyin = ""
    @State private var ruleContext = ""
    @State private var ruleHomophone = ""
    @State private var ruleScope: TextRuleScope = .book
    /// 按段过滤（D-73）编辑字段与被编辑规则 ID
    @State private var skipPrefix = ""
    @State private var skipSuffix = ""
    @State private var skipIsRegex = false
    @State private var skipHideInReading = false
    @State private var editingSkipRuleID: UUID?
    /// 多音字编辑（D-117）被编辑规则 ID，nil=新增
    @State private var editingPronunciationRuleID: UUID?
    @State private var showRuleManager = false
    @State private var showPronunciationManager = false
    /// 管理页内编辑（D-120）：与列表同一 sheet 内
    /// 切换，不收起重弹、高度不变
    @State private var ruleManagerState =
        ReaderLayoutPolicy.RuleManagerSheetState<RuleSheetKind>()
    @State private var pronunciationManagerState =
        ReaderLayoutPolicy.RuleManagerSheetState<RuleSheetKind>()
    @State private var dictionaryTerm: String?
    @State private var dictionaryMissTerm: String?
    @State private var noteDraftText = ""
    @State private var noteDraftColor: HighlightColor = .yellow
    @State private var sleepChaptersRemaining: Int?
    @State private var pendingReadingSeconds: Double = 0
    // 第十一波朗读悬浮球：位置（相对右下默认位偏移）、展开态、拖拽中偏移
    @State private var ballOffset = CGSize.zero
    @State private var ballDragOffset = CGSize.zero
    @State private var ballExpanded = false
    /// 悬浮球常显（D-61 srv 更正）：朗读过一次后阅读页内
    /// 永久显示（听书历史有本书即算朗读过，跨会话），展开
    /// 面板可手动关闭——关闭只对本次阅读有效，下次开始
    /// 朗读自动再出现。不单独持久化关闭状态。
    @State private var ballDismissed = false
    @State private var ballEverListened = false
    /// 待播句位（D-61/D-160）：冷启动自动开书定位或
    /// 手动停止时捕获的当前句，点悬浮球/朗读钮从
    /// 此句恢复；手动翻章后作废，无待播时恢复入口
    /// 回落听书历史同书同章句位。
    @State private var pendingResumeSentence: Int?
    // 第十三波 D-52：页眉页脚时钟刷新、听书历史、章节预加载
    @State private var clockTick = Date()
    /// 本视图正在朗读的章（听书历史记录归属；试听/别书不记）
    @State private var listeningChapterIndex: Int?
    /// 当前朗读计划的句→段下标（D-55 历史锚点直存）
    @State private var currentPlanParagraphIndices: [Int] = []
    @State private var preloadedPlans: [Int: ChapterSentencePlan] = [:]
    @State private var preloadedImages: [String: UIImage] = [:]
    @State private var preloadTasks: [Int: Task<Void, Never>] = [:]
    @State private var preloadInFlight: Set<Int> = []
    /// 预加载任务令牌（第十五波 D-54 审计）：取消后重开
    /// 同章预加载时，旧任务收尾不得删新任务记账
    @State private var preloadTokens: [Int: UUID] = [:]
    /// 章节后台加载令牌（D-54 审计）：离页后加载完成
    /// 不得再触发续播/统计，旧结果不回填
    @State private var chaptersLoadToken = 0
    /// 搜索结果对应的实际搜索词（D-54 审计）：结果出来
    /// 后改输入框，点结果高亮仍按出结果的词
    @State private var searchUsedQuery = ""
    /// 首页听书历史一键续播入口（打开即跳章并从记录句朗读）
    var resumeEntry: ListeningHistoryEntry?
    /// 冷启动自动开书入口（D-60/D-61）：只定位不自动朗读
    var isAutoReadLaunch = false
    /// 首页跨书全文搜索入口（D-89）：进书定位章+段并高亮
    var searchJump: SearchJumpTarget?
    @State private var didResume = false
    /// 章节后台加载中（D-53 大书打开不卡）
    @State private var isLoadingChapters = false

    struct SelectionToolbarState: Equatable {
        var text: String
        var paragraphIndex: Int
        var chapterIndex: Int
        var rect: CGRect
    }

    enum RuleSheetKind: Identifiable, Equatable {
        case replace, pronounce, dictionary, filter
        var id: Int { hashValue }
    }

    init(book: Book, resumeEntry: ListeningHistoryEntry? = nil,
         isAutoReadLaunch: Bool = false,
         searchJump: SearchJumpTarget? = nil) {
        self.book = book
        self.resumeEntry = resumeEntry
        self.isAutoReadLaunch = isAutoReadLaunch
        self.searchJump = searchJump
        _chapterIndex = State(initialValue: searchJump?.chapterIndex
                              ?? resumeEntry?.chapterIndex
                              ?? book.currentChapter)
        // 打开定位上次位置（D-96）：搜索跳转优先，
        // 其次持久化的段锚点；听书续播在章节就绪后
        // 再覆盖（afterChaptersLoaded）
        _anchorParagraph = State(
            initialValue: searchJump?.paragraphIndex
                ?? max(book.currentParagraph, 0))
        _curlAnchorPara = State(
            initialValue: searchJump?.paragraphIndex
                ?? max(book.currentParagraph, 0))
        _curlAnchorChunk = State(
            initialValue: searchJump == nil
                ? max(book.currentParagraphChunk, 0) : 0)
        _searchHighlightTerms = State(initialValue: searchJump.map {
            BookSearch.queryVariants($0.query)
        } ?? [])
    }

    private var settings: ReaderSettings {
        aaDraftState?.draft ?? store.effectiveSettings(bookID: book.id)
    }
    private var isLandscape: Bool { viewWidth > viewHeight }
    private var doublePageActive: Bool {
        ReaderPageLayoutPolicy.isDoublePage(
            mode: settings.pageLayoutMode,
            landscapeAutoDouble: settings.landscapeAutoDoublePage,
            isLandscape: isLandscape)
    }
    /// 渲染用设置（D-41 自动夜间）：颜色类一律读它，其余读 settings
    private var displaySettings: ReaderSettings {
        settings.displaySettings(colorScheme: colorScheme)
    }
    /// 底栏菜单统一配色（D-112 C 版渐变浮层）
    private var menuPalette: ReaderMenuPalette {
        ReaderMenuPalette(settings: displaySettings)
    }

    private var chapter: Chapter? {
        chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
    }

    /// 页眉/页脚常驻占位高（D-65）：开启即占位，与菜单显隐
    /// 无关，正文首末行永不被页眉页脚压住，菜单切换不重排
    private var headerReserve: CGFloat { settings.headerEnabled ? 26 : 0 }
    private var footerReserve: CGFloat { settings.footerEnabled ? 26 : 0 }

    /// 单页层（D-65）：不透明主题底 + 背景图 + 正文一体，
    /// 翻页动画中新页整层盖住旧页，不再两页文字透叠成乱码
    private var pageLayer: some View {
        ZStack {
            displaySettings.effectiveBackground
            backgroundImageLayer
            content
        }
        .clipped()
    }

    var body: some View {
        // 顶层 GeometryReader 测真实窗口尺寸（D-110）：
        // 旧背景 GeometryReader 随层栈尺寸，旋转后卷页
        // VC 旧 frame 撑住层栈，尺寸状态不更新、双页
        // 判定停在横屏，翻一页才重算。顶层 geo 随窗口
        // 旋转即变，尺寸/双页/分页旋转即重排，锚点靠
        // 段+切块派生当前页不丢。
        GeometryReader { geo in
            // 修饰符分组拆分（CI 类型检查超时）：顺序与原链一致，
            // 每组独立函数单独类型检查，行为零变化
            readerSheetModifiers(readerProgressModifiers(readerObservationModifiers(
                readerTeardownModifiers(readerLifecycleModifiers(
                    readerChromeModifiers(readerStack))))))
                .frame(width: geo.size.width,
                       height: geo.size.height)
                .onAppear { syncViewSize(geo.size) }
                .onChange(of: geo.size) { _, size in
                    syncViewSize(size)
                }
        }
    }

    /// 尺寸同步（D-110）：只认真变化，避免同值写状态
    /// 触发无谓重排；变化后 curlKey 含尺寸+双页判定，
    /// onChange 即重分页
    private func syncViewSize(_ size: CGSize) {
        guard size.width > 100, size.height > 100 else { return }
        if abs(viewWidth - size.width) > 0.5 {
            viewWidth = size.width
        }
        if abs(viewHeight - size.height) > 0.5 {
            viewHeight = size.height
        }
    }

    /// 窗口尺寸同步（D-110）：bounds 扣安全区与顶层
    /// geo 同口径（安全区内尺寸），不混全屏高，
    /// 否则分页高多算截行
    private func syncViewSizeFromWindow() {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first
        else { return }
        let insets = window.safeAreaInsets
        syncViewSize(CGSize(
            width: window.bounds.width - insets.left - insets.right,
            height: window.bounds.height - insets.top
                - insets.bottom))
    }

    /// 阅读页层栈：正文/页眉页脚/菜单栏/亮度/Aa/悬浮球
    private var readerStack: some View {
            // 背景只作 .background（D-65）：旧版 ignoresSafeArea
            // 背景作 ZStack 子层把整栈撑满全屏，顶栏/页眉被顶进
            // 状态栏与灵动岛区；改 background 后各层回到安全区内
            ZStack {
                pageLayer
                    .id(pageIdentity)
                    .transition(pageTransition)
                    // 固定层级（D-37/D-127）：正文 0、动画中新页 1、
                    // 页眉页脚与菜单栏 2、亮度遮罩 3、Aa 面板 4、
                    // 选字工具条 7、悬浮球 100 全局最上层
                    .zIndex(Double(pageToken))
                    // 不用 drawingGroup 栅格化（D-76 真机定案）：
                    // drawingGroup/ImageRenderer 画不了 UIKit 承载
                    // 视图（卷页 UIPageViewController、选字
                    // UITextView、ScrollView），整层被系统黄底红
                    // 禁止符号占位图替代，正文全没；且 opaque:false
                    // 照样栅格化，常驻占位。覆盖/淡入只动
                    // transform/opacity，靠图层合成即可。
                    // 页眉页脚常驻占位（D-65）；菜单栏纯 overlay
                    // 浮在正文上，显隐不改变正文布局，不闪不重排
                    .safeAreaInset(edge: .top, spacing: 0) {
                        Color.clear.frame(height: headerReserve)
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        Color.clear.frame(height: footerReserve)
                    }
                headerFooterLayer
                    .zIndex(2)
                widgetTitleLayer
                    .zIndex(2)
                menuBarsLayer
                fontGateLayer
                brightnessLayer
                aaLayer
                floatingBallLayer
                selectionToolbarLayer
            }
    }

    /// 字体首帧门控（D-87）：可下载字体未激活时不先画
    /// 回退系统字体（闪变根源），主题底盖住正文出准备
    /// 提示；激活完成状态变化自动撤门控首帧即真字体。
    /// 失败/超时终态放行回退（Aa 明示）；Aa 打开时不
    /// 门控，面板内预览与下载状态照常可见。
    @ViewBuilder
    private var fontGateLayer: some View {
        if !showAa, let pending = ReaderFontResolver
            .pendingDownloadName(settings: settings),
           FontFirstFramePolicy.shouldGate(
               hasPendingFont: true,
               isFailedOrTimedOut: fontDownloads.state(for: pending)
                   == .failed
                   || fontDownloads.state(for: pending) == .timedOut) {
            ZStack {
                displaySettings.effectiveBackground
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在准备字体…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .ignoresSafeArea()
            .zIndex(1.5)
        }
    }

    @ViewBuilder
    private var menuBarsLayer: some View {
        // 顶部缓存条已取消（D-84 srv 定）：缓存信息只在
        // 悬浮窗展开面板/听书页，不再占阅读页顶部
        if showBars, !showAa {
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
            .zIndex(ReaderLayoutPolicy.menuBarsZIndex)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var brightnessLayer: some View {
        if settings.brightness < 1 {
            // 亮度用黑色遮罩实现，不改系统亮度（D-26）。
            // Aa 面板在遮罩之上（z4）：调亮度时面板本身不被压暗，
            // 面板外正文变暗当场可见（D-38）
            Color.black.opacity((1 - settings.brightness) * 0.75)
                .ignoresSafeArea().allowsHitTesting(false)
                .zIndex(ReaderLayoutPolicy.brightnessZIndex)
        }
    }

    @ViewBuilder
    private var aaLayer: some View {
        if showAa {
            ZStack {
                // 点外收起捕获层（D-116）：面板外露出
                // 正文处点按只收起面板，该次点击被吞、
                // 不翻页不触发正文，与目录/睡眠/多音字
                // sheet 点外收起同口径；面板在捕获层
                // 之上，面板内点按照常
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { closeAaPanel() }
                aaPanel
            }
            .zIndex(ReaderLayoutPolicy.aaPanelZIndex)
            .transition(.move(edge: .bottom))
        }
    }


    /// 选字浮动工具条（D-119，参考截图）：深色胶囊
    /// 两行——复制/搜索/净化/语音/词典/翻译/笔记/更多，
    /// 下划线/波浪线/高亮/虚线/管理。更多展开替换/
    /// 读音/收藏/规则（现有功能不丢）。定位选区下方
    /// 优先、放不下上方，横向夹屏内。
    /// 取消选字（D-153）：收工具条+清选区，不触发
    /// 任何功能。点菜单外区域/正文点按/卷页中央
    /// 点按/换章共用，与动作后收尾同口径
    private func dismissSelectionToolbar() {
        selectionToolbar = nil
        clearSelectionToken += 1
    }

    @ViewBuilder
    private var selectionToolbarLayer: some View {
        if let state = selectionToolbar, !showAa {
            GeometryReader { geo in
                let width = min(geo.size.width - 16, 360.0)
                let center = SelectionToolbarPolicy.center(
                    selectionRect: state.rect,
                    screen: geo.size, toolbarWidth: width)
                ZStack {
                    // 点外取消捕获条（D-153）：菜单外
                    // 点按/拖动只收工具条清选区，该次
                    // 触摸被吞、不翻页不触发正文，与
                    // Aa 点外收起（D-116）同口径；选区
                    // 外扩洞内放行，拖柄调选区照常。
                    // 旧实现无捕获层，长按后无取消路，
                    // 只能选一个功能按钮（srv 真机报）
                    ForEach(Array(SelectionToolbarPolicy
                        .captureStrips(
                            hole: SelectionToolbarPolicy
                                .captureHole(
                                    selectionRect: state.rect,
                                    screen: geo.size),
                            screen: geo.size).enumerated()),
                        id: \.offset) { _, strip in
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: strip.width,
                                   height: strip.height)
                            .position(x: strip.midX,
                                      y: strip.midY)
                            .onTapGesture {
                                dismissSelectionToolbar()
                            }
                            .gesture(DragGesture(
                                minimumDistance: 12)
                                .onChanged { _ in
                                    dismissSelectionToolbar()
                                })
                    }
                    selectionToolbarContent(state)
                        .frame(width: width)
                        .position(center)
                }
            }
            .ignoresSafeArea()
            .zIndex(ReaderLayoutPolicy.selectionToolbarZIndex)
        }
    }

    private func selectionToolbarContent(
        _ state: SelectionToolbarState) -> some View {
        func act(_ action: ParagraphSelectionAction) {
            handleSelectionAction(action, selected: state.text,
                                  paragraphIndex: state.paragraphIndex,
                                  chapter: state.chapterIndex)
        }
        func item(_ title: String, _ icon: String,
                  _ action: ParagraphSelectionAction) -> some View {
            Button { act(action) } label: {
                VStack(spacing: 2) {
                    Image(systemName: icon).font(.system(size: 17))
                    Text(title).font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        return VStack(spacing: 6) {
            HStack(spacing: 0) {
                item("复制", "doc.on.doc", .copy)
                item("搜索", "magnifyingglass", .search)
                item("净化", "wand.and.stars", .filter)
                item("语音", "headphones", .readFromHere)
                item("词典", "character.book.closed", .dictionary)
                item("翻译", "character.bubble", .translate)
                item("笔记", "square.and.pencil", .note)
                Menu {
                    Button { act(.replace) } label: {
                        Label("替换…",
                              systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button { act(.pronounce) } label: {
                        Label("读音校正…",
                              systemImage: "speaker.wave.2")
                    }
                    Button { act(.favorite) } label: {
                        Label("收藏段落", systemImage: "star")
                    }
                    Button { act(.ruleManager) } label: {
                        Label("替换/读音/过滤规则…",
                              systemImage: "list.bullet")
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 17))
                        Text("更多").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(.white)
                }
            }
            HStack(spacing: 8) {
                ForEach(HighlightStyle.allCases) { style in
                    Button {
                        applySelectionStyle(style, state: state)
                    } label: {
                        HStack(spacing: 3) {
                            Circle().fill(style == .wavy
                                          ? Color.pink : Color.blue)
                                .frame(width: 7, height: 7)
                            Text(style.rawValue).font(.caption)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.14),
                                    in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                Button { act(.ruleManager) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "gearshape")
                            .font(.caption)
                        Text("管理").font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14),
                                in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(Color(red: 0.16, green: 0.18, blue: 0.22)
                        .opacity(0.97),
                    in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    @ViewBuilder
    private var floatingBallLayer: some View {
        // 朗读悬浮球（D-61）：朗读过后常显，手动关闭本次
        // 阅读不再显示，下次朗读再出现
        // 全局最上层（D-127，撤 D-67 Aa 打开时让位隐藏）：
        // Aa/菜单/选字工具条打开时球仍在最上层不被遮
        if ballVisible {
            ttsFloatingBall.zIndex(
                ReaderLayoutPolicy.floatingBallZIndex)
        }
    }

    private func readerChromeModifiers<Content: View>(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    displaySettings.effectiveBackground
                    backgroundImageLayer
                }
                .ignoresSafeArea()
            }
            .animation(.easeInOut(duration: 0.2), value: showBars)
            .onChange(of: curlKey) { _, _ in refreshCurlPages() }
            .onChange(of: showAa) { _, open in
                if open { ballExpanded = false }
            }
            // 换章选区矩形失效，收工具条+清选区
            // （D-119/D-153：旧只收工具条，选区高亮
            // 残留旧章段落）
            .onChange(of: chapterIndex) { _, _ in
                dismissSelectionToolbar()
            }
            // 旋转后重新夹取悬浮球偏移（D-67）：竖屏拖到顶部的
            // 偏移在横屏会把球带出屏外且无从拖回
            .onChange(of: viewWidth) { _, w in
                ballOffset = ReaderLayoutPolicy.clampedBallOffset(
                    ballOffset, viewWidth: w, viewHeight: viewHeight)
            }
            .onChange(of: viewHeight) { _, h in
                ballOffset = ReaderLayoutPolicy.clampedBallOffset(
                    ballOffset, viewWidth: viewWidth, viewHeight: h)
            }
            // 旋转即重排（D-110）：方向变化后读窗口
            // bounds 同步尺寸（通知可能早于布局完成，
            // 延一拍再读一次），与顶层 geo 双保险；
            // 横屏转竖屏双页判定随尺寸实时回单页
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.orientationDidChangeNotification)) { _ in
                syncViewSizeFromWindow()
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + 0.35) {
                    syncViewSizeFromWindow()
                }
            }
            .statusBarHidden(!settings.statusBarAlwaysVisible
                             && !showBars && !showAa)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
    }

    private func readerLifecycleModifiers<Content: View>(_ content: Content) -> some View {
        content
            .onAppear {
                // 字体激活在出现时触发（D-87），不在正文
                // 渲染里异步触发——那正是首帧闪变时序
                if let pending = ReaderFontResolver
                    .pendingDownloadName(settings: settings) {
                    fontDownloads.ensureDownloaded(
                        postScriptName: pending)
                }
                UIDevice.current.isBatteryMonitoringEnabled = true
                readingAccumulator.interact(at: Date())
                if chapters.isEmpty, !isLoadingChapters {
                    // 大书章节后台解码（D-53），先出打开中提示；
                    // 令牌校验防离页后旧加载回填/误续播（D-54）
                    isLoadingChapters = true
                    chaptersLoadToken += 1
                    let loadToken = chaptersLoadToken
                    Task {
                        let loaded = await store.chaptersAsync(for: book)
                        guard loadToken == chaptersLoadToken else { return }
                        chapters = loaded
                        isLoadingChapters = false
                        // 跨书搜索进书（D-89）：定位搜索章+段，
                        // 不被进度章重置；pendingAnchor 防
                        // chapterIndex onChange 把锚点清零
                        if let searchJump {
                            // 卷页锚点+滚动请求一并写（D-103）：
                            // 章号 init 已是目标章，chapterIndex
                            // 赋值同值不触发 onChange，旧版只写
                            // pending/anchor，滚动模式无 scrollTo
                            // 触发、停在章首
                            let targetChapter = min(
                                max(searchJump.chapterIndex, 0),
                                max(chapters.count - 1, 0))
                            let count = chapters.indices
                                .contains(targetChapter)
                                ? chapters[targetChapter]
                                    .paragraphs.count : 0
                            let para = ReadingPositionPolicy
                                .clampedParagraph(
                                    saved: searchJump.paragraphIndex,
                                    paragraphCount: count)
                            pendingAnchor = para
                            pendingCurlPara = para
                            pendingCurlChunk = 0
                            anchorParagraph = para
                            curlAnchorPara = para
                            curlAnchorChunk = 0
                            scrollRequestPara = para
                            scrollRequestToken += 1
                        } else if resumeEntry == nil {
                            // 恢复上次位置（D-96）：段锚点夹取
                            // 到本章范围，pending 防下面
                            // chapterIndex 变更把锚点清零
                            // （章号被夹取改动时 onChange 触发）
                            let targetChapter = min(
                                max(book.currentChapter, 0),
                                max(chapters.count - 1, 0))
                            let count = chapters.indices
                                .contains(targetChapter)
                                ? chapters[targetChapter]
                                    .paragraphs.count : 0
                            anchorParagraph = ReadingPositionPolicy
                                .clampedParagraph(
                                    saved: anchorParagraph,
                                    paragraphCount: count)
                            curlAnchorPara = anchorParagraph
                            pendingAnchor = anchorParagraph
                            pendingCurlPara = curlAnchorPara
                            pendingCurlChunk = curlAnchorChunk
                        }
                        chapterIndex = min(
                            max(searchJump?.chapterIndex
                                ?? book.currentChapter, 0),
                            max(chapters.count - 1, 0))
                        sliderValue = chapters.isEmpty ? 0
                            : Double(chapterIndex)
                                / Double(max(chapters.count - 1, 1))
                        afterChaptersLoaded()
                    }
                    return
                }
                afterChaptersLoaded()
            }
            .overlay {
                if isLoadingChapters {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在打开《\(book.title)》…")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(20)
                    .background(.regularMaterial,
                                in: RoundedRectangle(cornerRadius: 14))
                }
            }

    }

    private func readerTeardownModifiers<Content: View>(_ content: Content) -> some View {
        content
            .onDisappear {
                // 离页落盘阅读位置（D-96），下次打开定位
                saveReadingPosition()
                // 离开阅读页：落盘计时；跨章续读由 App 层
                // 协调器持有不作废（D-159，退首页/后台
                // 听完整章也续下一章）；预加载任务与缓存
                // 一并释放（切书不留，D-52）
                flushReadingSeconds()
                chaptersLoadToken += 1
                isLoadingChapters = false
                searchTask?.cancel()
                searchTask = nil
                searchWorkTask?.cancel()
                searchWorkTask = nil
                isSearching = false
                for task in preloadTasks.values { task.cancel() }
                preloadTasks = [:]
                preloadInFlight = []
                preloadTokens = [:]
                preloadedPlans = [:]
                preloadedImages = [:]
            }
            // 页眉页脚时间/电量刷新（第十三波 D-52）：内容含
            // 时间/电量时每 15 秒重算，电量变化通知即时刷新；
            // 不含时不跑定时器
            .task(id: clockRefreshKey) {
                guard needsClockRefresh else { return }
                clockTick = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard !Task.isCancelled else { return }
                    clockTick = Date()
                }
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.batteryLevelDidChangeNotification)) { _ in
                clockTick = Date()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.batteryStateDidChangeNotification)) { _ in
                clockTick = Date()
            }
    }

    private func readerObservationModifiers<Content: View>(_ content: Content) -> some View {
        content
            // 朗读跟随（D-68）：句下标变化同步卷页锚点；
            // 位置记录已移 App 层记录器（D-136），
            // 后台/退首页也实时落盘，不靠本视图
            .onChange(of: ttsPlayer.currentSentenceIndex) { _, sentence in
                // 卷页朗读跟随（D-68）：高亮段不在当前页时锚点跟过去，
                // pageCurl 同步跳页（无动画，不打断卷页手势外状态）
                if useCurl, listeningChapterIndex == chapterIndex,
                   currentPlanParagraphIndices.indices.contains(sentence) {
                    let para = currentPlanParagraphIndices[sentence]
                    // 已在当前页（含同段后续切块页）不跳，避免
                    // 长段第 2 块页被每句拉回第 1 块（D-69）
                    if para >= 0,
                       !curlPages.indices.contains(currentCurlPage)
                        || !PagePaginator.pageContains(
                            curlPages[currentCurlPage],
                            chapter: chapterIndex, paragraph: para) {
                        suppressPageAutoPlay = true
                        anchorParagraph = para
                        curlAnchorPara = para
                        curlAnchorChunk = 0
                    }
                }
                checkChapterPreload()
            }
            // 协调器自动续章同步翻章（D-159）：阅读页
            // 在场时跟到朗读章，句计划段映射同步重建；
            // 本页起播的章变化已是当前章不重复动作
            .onChange(of: ttsPlayer.currentChapterIndex) { _, idx in
                guard idx >= 0,
                      ttsPlayer.currentBookID == book.id,
                      chapters.indices.contains(idx),
                      listeningChapterIndex != idx else { return }
                listeningChapterIndex = idx
                let target = chapters[idx]
                let plan = ChapterSentencePlanner.plan(
                    chapter: replacedChapter(target),
                    settings: store.ttsSettings,
                    rules: store.filterRules,
                    skippedParagraphs: skipInfo(target).skip)
                currentPlanParagraphIndices = plan.paragraphIndices
                if chapterIndex != idx {
                    pendingAnchor = 0
                    suppressPageAutoPlay = true
                    chapterIndex = idx
                }
            }
            // 朗读中改按章睡眠立即生效（D-54 审计）：remaining
            // 以当前章为第一章重新计数，淡出最后一章标记同步
            .onChange(of: store.pronunciationRules) { _, rules in
                ttsPlayer.updatePronunciationRules(
                    TextRuleEngine.applicablePronunciations(
                        rules, bookID: book.id))
            }
            .onChange(of: store.ttsSettings.sleepChapters) { _, chapters in
                guard listeningChapterIndex != nil,
                      ttsPlayer.isActive,
                      !ttsPlayer.isPreviewPlayback else { return }
                sleepChaptersRemaining = SleepChapterPolicy
                    .initialRemaining(sleepChapters: chapters)
                continuousCoordinator.updateSleepRemaining(
                    sleepChaptersRemaining)
                ttsPlayer.updateFinalSleepChapter(
                    sleepChaptersRemaining == 1)
            }
            // 阅读计时（D-46）：每 5 秒 tick，前台才计、无操作
            // 120 秒后暂停累计防挂机；朗读中视为持续操作
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard !Task.isCancelled else { return }
                    if ttsPlayer.isActive {
                        readingAccumulator.interact(at: Date())
                    }
                    pendingReadingSeconds += readingAccumulator.tick(
                        now: Date(), isActive: scenePhase == .active)
                    if pendingReadingSeconds >= 30 { flushReadingSeconds() }
                }
            }
    }

    private func readerProgressModifiers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: chapterIndex) { _, newValue in
                visibleParagraphs = []
                anchorParagraph = pendingAnchor ?? 0
                curlAnchorPara = pendingCurlPara ?? anchorParagraph
                curlAnchorChunk = pendingCurlChunk ?? 0
                pendingAnchor = nil
                pendingCurlPara = nil
                pendingCurlChunk = nil
                readingAccumulator.interact(at: Date())
                saveReadingPosition()
                sliderValue = chapters.count > 1 ? Double(newValue) / Double(chapters.count - 1) : 0
                updateCharacterStats()
                // 预加载缓存只留当前+相邻章（D-52 有界）
                preloadedPlans = ChapterPreloadPolicy.trimming(
                    preloadedPlans, current: newValue,
                    chapterCount: chapters.count)
                checkChapterPreload()
                // 翻章自动从当前页播放（D-79）：朗读中
                // 用户翻到别章，从新章当前锚点段首句重播；
                // 自动续章/跟随引起的变化被抑制标记挡住
                if suppressPageAutoPlay {
                    suppressPageAutoPlay = false
                } else if store.ttsSettings.pageTurnAutoPlay,
                          ttsPlayer.isActive,
                          !ttsPlayer.isPreviewPlayback,
                          listeningChapterIndex != nil,
                          listeningChapterIndex != newValue {
                    playChapter(fromParagraph: anchorParagraph)
                }
            }
            .onChange(of: anchorParagraph) { _, newAnchor in
                saveReadingPosition()
                readingAccumulator.interact(at: Date())
                updateCharacterStats()
                checkChapterPreload()
                // 翻页自动从当前页播放（D-79）：朗读中
                // 用户翻页后防抖 0.4 秒，从新页首段首句
                // 重播；朗读跟随设锚点被抑制标记挡住，
                // 当前句已在新页段内不重播
                if suppressPageAutoPlay {
                    suppressPageAutoPlay = false
                    return
                }
                guard store.ttsSettings.pageTurnAutoPlay,
                      ttsPlayer.isActive,
                      !ttsPlayer.isPreviewPlayback,
                      listeningChapterIndex == chapterIndex
                else { return }
                let currentPara = currentPlanParagraphIndices
                    .indices.contains(ttsPlayer.currentSentenceIndex)
                    ? currentPlanParagraphIndices[
                        ttsPlayer.currentSentenceIndex] : -1
                guard newAnchor != currentPara else { return }
                pageAutoPlayTask?.cancel()
                pageAutoPlayTask = Task { @MainActor in
                    try? await Task.sleep(
                        nanoseconds: 400_000_000)
                    guard !Task.isCancelled,
                          anchorParagraph == newAnchor,
                          ttsPlayer.isActive else { return }
                    playChapter(fromParagraph: newAnchor)
                }
            }
            .onChange(of: visibleParagraphs) { _, _ in
                if settings.pageTurnMode == .scroll {
                    saveReadingPosition(throttled: true)
                    readingAccumulator.interact(at: Date())
                    updateCharacterStats()
                    checkChapterPreload()
                }
            }
            // 自动阅读步进间隔由 autoScrollSpeed 决定（此前定时器写死
            // 2 秒、速度设置从未被读，D-38 核查实时生效时发现并接线）：
            // 速度 30pt/s → 2 秒/段与旧行为一致，改速度即重启循环生效
            .task(id: "\(settings.autoScroll)-\(settings.autoScrollSpeed)") {
                guard settings.autoScroll else { return }
                while !Task.isCancelled {
                    let interval = min(max(60.0 / max(settings.autoScrollSpeed, 1), 0.5), 6.0)
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    guard !Task.isCancelled, settings.autoScroll,
                          let chapter, !chapter.paragraphs.isEmpty, !showPageImage else { continue }
                    if anchorParagraph < chapter.paragraphs.count - 1 {
                        anchorParagraph += 1
                    } else if chapterIndex < chapters.count - 1 {
                        chapterIndex += 1
                    }
                }
            }
    }

    private func readerSheetModifiers<Content: View>(_ content: Content) -> some View {
        content
            .sheet(isPresented: $showTOC) { tocSheet }
            .onChange(of: showTOC) { _, open in
                if open {
                    // 进目录自动定位当前章行（D-152）：
                    // 先按可见记账防浮钮闪现，列表
                    // onAppear 滚到当前章后行记账接管
                    tocCurrentRowVisible = true
                } else {
                    tocSearchQuery = ""
                    tocExpandedGroupIDs = nil
                }
            }
            .sheet(isPresented: $showSleepTimer) {
                sleepTimerSheet
            }
            .sheet(isPresented: $showTTS) {
                TTSView(chapter: chapter,
                        downloadBookID: book.id,
                        downloadChapterIndex: chapterIndex,
                        onDownloadChapters: { count in
                            await prepareDownloads(
                                from: chapterIndex, count: count)
                        }) { playFromResumeSentence() }.appAppearance()
            }
            // 灵动岛点按进全屏（D-111）：书内带段落
            // 高亮版，朗读中才进
            .onReceive(NotificationCenter.default.publisher(
                for: .openFullscreenListening)) { _ in
                if ttsPlayer.isActive {
                    showFullscreenListening = true
                }
            }
            .fullScreenCover(isPresented: $showFullscreenListening,
                             onDismiss: {
                if locateAfterFullscreenDismiss {
                    locateAfterFullscreenDismiss = false
                    locateCurrentSentence()
                }
            }) {
                FullscreenListeningView(
                    dark: ListeningPalette.readerDark(
                        settings: displaySettings),
                    bookTitle: book.title,
                    chapterTitle: listeningChapterTitle,
                    paragraphText: listeningParagraphText,
                    paragraphReadFraction:
                        listeningParagraphReadFraction,
                    onPlay: { playFromResumeSentence() },
                    onStop: { stopPlayback() },
                    onLocate: {
                        locateAfterFullscreenDismiss = true
                        showFullscreenListening = false
                    })
                    .environmentObject(store)
                    .environmentObject(ttsPlayer)
            }
            .sheet(isPresented: $showSearch) { searchSheet }
            .sheet(isPresented: Binding(
                get: { editingNoteParagraph != nil },
                set: { if !$0 { editingNoteParagraph = nil } })) {
                noteEditorSheet
            }
            .sheet(item: $ruleSheetKind) { kind in
                ruleEditorSheet(kind)
            }
            .sheet(isPresented: $showRuleManager,
                   onDismiss: { ruleManagerState.reset() }) {
                ruleManagerSheet
            }
            .sheet(isPresented: $showPronunciationManager,
                   onDismiss: {
                       pronunciationManagerState.reset()
                   }) {
                pronunciationManagerSheet
            }
            .sheet(isPresented: Binding(
                get: { dictionaryTerm != nil },
                set: { if !$0 { dictionaryTerm = nil } })) {
                if let dictionaryTerm {
                    DictionaryView(term: dictionaryTerm)
                }
            }
            .modifier(TranslatePresentation(text: $translateText))
            .alert("词典无词条", isPresented: Binding(
                get: { dictionaryMissTerm != nil },
                set: { if !$0 { dictionaryMissTerm = nil } })) {
                Button("好", role: .cancel) { dictionaryMissTerm = nil }
            } message: {
                Text("系统词典里没有「\(dictionaryMissTerm ?? "")」的释义。")
            }
            // 朗读失败明示（D-81）：旧实现 .failed 只在
            // 全屏/听书页显示，阅读页无声失败——无 key 时
            // 韵律开播落盘缓存看似正常、关后换句计划需
            // 新合成才暴露，用户只看到「无法朗读」
            .alert("朗读失败", isPresented: Binding(
                get: {
                    if case .failed = ttsPlayer.state { return true }
                    return false
                },
                set: { if !$0 { ttsPlayer.stop() } })) {
                Button("好", role: .cancel) { ttsPlayer.stop() }
            } message: {
                if case .failed(let message) = ttsPlayer.state {
                    Text(message)
                }
            }
            .sheet(isPresented: Binding(
                get: { zoomImageName != nil },
                set: { if !$0 { zoomImageName = nil } })) {
                if let zoomImageName { zoomSheet(fileName: zoomImageName).appAppearance() }
            }
    }

    /// 阅读位置落盘（D-96）：章+段+切块。章节未就绪
    /// 不保存，防打开瞬间用未恢复的锚点覆盖真位置
    private func saveReadingPosition(throttled: Bool = false) {
        guard chapters.indices.contains(chapterIndex) else { return }
        if throttled,
           Date().timeIntervalSince(lastPositionSaveAt) < 2 {
            return
        }
        lastPositionSaveAt = Date()
        let paragraph = ReadingPositionPolicy.paragraphToSave(
            isScroll: settings.pageTurnMode == .scroll,
            visibleMin: visibleParagraphs.min(),
            anchor: anchorParagraph)
        store.updateProgress(
            bookID: book.id, chapter: chapterIndex,
            paragraph: ReadingPositionPolicy.clampedParagraph(
                saved: paragraph,
                paragraphCount: chapters[chapterIndex]
                    .paragraphs.count),
            chunk: curlAnchorChunk)
    }

    /// 章节就绪后（首次后台加载或重进页面）：统计/续播/预加载
    private func afterChaptersLoaded() {
            // 章节修正状态与章数对账（D-132）：修正失效
            // 回自动分章时总章数跟随实际，不留旧总数
            if let state = store.cachedChapterOverrideState(
                bookID: book.id) {
                overrideState = state
            }
            store.reconcileChapterCount(
                bookID: book.id, count: chapters.count)
            refreshCurlPages()
            updateCharacterStats()
            // 听书历史一键续播（D-52）：跳到记录章、从记录句开始
            if searchJump == nil, let resumeEntry, !didResume,
               resumeEntry.bookID == book.id,
               chapters.indices.contains(resumeEntry.chapterIndex) {
                didResume = true
                chapterIndex = resumeEntry.chapterIndex
                // 阅读锚点跟到记录句所在段：新记录直存段
                // 下标（D-55）；旧记录回退摘录定位，找不到
                // 停章首不猜
                if let paragraph = resumeEntry.paragraphIndex,
                   chapters[resumeEntry.chapterIndex]
                       .paragraphs.indices.contains(paragraph) {
                    pendingAnchor = paragraph
                    pendingCurlPara = paragraph
                    pendingCurlChunk = 0
                    anchorParagraph = paragraph
                    curlAnchorPara = paragraph
                    curlAnchorChunk = 0
                    // 滚动请求令牌（D-150）：锚点同值时
                    // onChange 不触发，强制滚到定位段
                    scrollRequestPara = paragraph
                    scrollRequestToken += 1
                } else {
                    let needle = String(
                        resumeEntry.sentenceExcerpt.prefix(20))
                    if !needle.isEmpty,
                       let paragraph = chapters[resumeEntry.chapterIndex]
                           .paragraphs.firstIndex(where: {
                               $0.contains(needle)
                           }) {
                        pendingAnchor = paragraph
                        anchorParagraph = paragraph
                    }
                }
                if isAutoReadLaunch {
                    // 冷启动只开书定位不自动朗读（D-61 srv
                    // 更正）：待播句位留给悬浮球/朗读钮，
                    // 悬浮球因听书历史常显
                    pendingResumeSentence = resumeEntry.sentenceIndex
                    ballEverListened = true
                } else if !chapters[resumeEntry.chapterIndex]
                    .paragraphs.isEmpty {
                    playChapter(fromSentence: resumeEntry.sentenceIndex)
                }
            }
            checkChapterPreload()
    }

    // MARK: - 翻页动画

    /// 页身份：换章/步进换页时变化触发 transition；自动滚动时只认章节，
    /// 避免每步重建 ScrollView。朗读高亮/进度不进身份，不受影响。
    private var pageIdentity: String {
        if useCurl { return "curl" }
        return settings.autoScroll
            ? "ch\(chapterIndex)-img\(showPageImage)"
            : "ch\(chapterIndex)-p\(anchorParagraph)-img\(showPageImage)"
    }

    private var pageTransition: AnyTransition {
        if useCurl { return .identity }
        switch settings.pageAnimation {
        case .none:
            return .identity
        case .fade:
            // 先淡出旧页再淡入新页（D-65）：交叉淡入会两页
            // 文字同时半透明叠显
            return .asymmetric(
                insertion: .opacity.animation(
                    .easeIn(duration: 0.18).delay(0.17)),
                removal: .opacity.animation(.easeOut(duration: 0.17)))
        case .cover:
            // 新页从右滑入盖住旧页；上一页反向从左滑入
            return .asymmetric(
                insertion: .move(edge: pageDirection >= 0 ? .trailing : .leading),
                removal: .identity)
        case .curl:
            // rotation3D 以左边缘（上一页为右边缘）为轴的卷曲近似
            let anchor: UnitPoint = pageDirection >= 0 ? .leading : .trailing
            return .asymmetric(
                insertion: .modifier(
                    active: PageCurlModifier(angle: pageDirection >= 0 ? 72 : -72,
                                             anchor: anchor),
                    identity: PageCurlModifier(angle: 0, anchor: anchor)),
                removal: .identity)
        }
    }

    /// 点按/滑动换页换章统一入口：滚动模式与「无」动画直接切换；
    /// 其余播约 0.35s 所选动画，动画中防重复触发。
    private func turnPage(direction: Int, mutate: () -> Void) {
        guard !isPageAnimating else { return }
        guard settings.pageTurnMode != .scroll,
              settings.pageAnimation != .none else {
            mutate()
            return
        }
        pageDirection = direction
        // 新页 z 序只抬到 1 盖旧页（菜单栏固定 2 在其上），
        // 动画毕归零，层级不随翻页次数累积（D-37）
        pageToken = 1
        isPageAnimating = true
        withAnimation(.easeInOut(duration: 0.35)) { mutate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
            isPageAnimating = false
            pageToken = 0
        }
    }

    // MARK: - 真仿真卷页（D-68）

    @State private var curlPages: [CurlPage] = []
    @State private var curlVersion = ""
    /// 卷页锚点身份（段+切块，段 -1=标题项，D-69）：
    /// anchorParagraph 只记段，长段切块/标题独占页时
    /// 派生当前页会回跳，身份单独记首项
    @State private var curlAnchorPara = 0
    @State private var curlAnchorChunk = 0
    /// 卷过章界时目标页首项身份（段可为 -1 标题项+切块），
    /// chapterIndex 变更时消费（与 pendingAnchor 同生命周期）
    @State private var pendingCurlPara: Int?
    @State private var pendingCurlChunk: Int?
    /// 按章分页缓存（D-69）：跨章界只补新章一章，
    /// 不再三章全量重测高；排版签名变化整表失效
    @State private var curlChapterCache: [Int: [CurlPage]] = [:]
    @State private var curlLayoutSignature = ""
    /// 卷页内嵌图高度上限（与分页装箱同一值，防高图溢出裁切）
    @State private var curlImageMaxHeight: CGFloat = 300

    /// 仿真模式走系统 pageCurl 真卷页（跟手卷角+背面透字）；
    /// 滚动模式/图片章仍走原渲染。取舍：卷页按屏切页，
    /// 段落长按菜单保留，选词与自动滚动在卷页下不生效。
    private var useCurl: Bool {
        settings.pageAnimation == .curl
            && settings.pageTurnMode != .scroll
            && !(chapter?.isImageChapter == true
                 && (chapter?.paragraphs.isEmpty == true || showPageImage))
            && !curlPages.isEmpty
    }

    private var curlKey: String {
        "\(chapterIndex)|\(chapters.count)|\(Int(viewWidth))x\(Int(viewHeight))"
            + "|\(settings.fontSize)|\(settings.font.rawValue)|\(settings.fontWeight)"
            + "|\(settings.lineSpacing)|\(settings.paragraphSpacing)"
            + "|\(settings.horizontalMargin)|\(settings.verticalMargin)"
            + "|\(settings.firstLineIndent)|\(settings.letterSpacing)"
            + "|\(settings.traditional)|\(settings.paragraphBlankLine)"
            + "|\(settings.alignment.rawValue)"
            + "|\(fontDownloads.states.count)"
            + "|\(headerReserve)|\(footerReserve)|\(settings.pageAnimation)"
            // 主题进 key 只为清卷页 VC 缓存（背面透字不旧色），
            // 分页缓存签名不含主题，不触发重测高（D-69）
            + "|\(displaySettings.themeName)|\(colorScheme)"
            + "|\(settings.useCustomColors)"
            + "|\(settings.backgroundImageName ?? "")"
            + "|\(settings.showChapterTitle)|\(settings.titleAlignment)"
            + "|\(settings.titleTopMargin)|\(settings.titleBodySpacing)"
            + "|\(settings.boldAmount)|\(doublePageActive)"
            + "|\(settings.doublePageGap)"
            + "|\(ParagraphSkipEngine.fingerprint(rules: store.paragraphSkipRules, bookID: book.id))"
    }

    /// 分页排版签名：只含影响测高的量
    private var curlLayoutKey: String {
        "\(Int(viewWidth))x\(Int(viewHeight))"
            + "|\(settings.fontSize)|\(settings.font.rawValue)|\(settings.fontWeight)"
            + "|\(settings.customFontName ?? "")"
            + "|\(settings.lineSpacing)|\(settings.paragraphSpacing)"
            + "|\(settings.horizontalMargin)|\(settings.verticalMargin)"
            + "|\(settings.firstLineIndent)|\(settings.letterSpacing)"
            + "|\(settings.traditional)|\(settings.paragraphBlankLine)"
            + "|\(settings.alignment.rawValue)"
            // 可下载字体下载完成 states 变化：回退字体测高作废
            + "|\(fontDownloads.states.count)"
            + "|\(headerReserve)|\(footerReserve)"
            + "|\(settings.showChapterTitle)"
            + "|\(settings.titleTopMargin)|\(settings.titleBodySpacing)"
            + "|\(settings.boldAmount)|\(doublePageActive)"
            + "|\(settings.doublePageGap)"
            // 替换/过滤规则改显示文本与隐藏段，分页缓存
            // 须失效（D-73 顺带补替换指纹）
            + "|\(TextRuleEngine.fingerprint(replacements: store.replacementRules, pronunciations: [], bookID: book.id))"
            + "|\(ParagraphSkipEngine.fingerprint(rules: store.paragraphSkipRules, bookID: book.id))"
    }

    private var currentCurlPage: Int {
        PagePaginator.pageIndex(in: curlPages, chapter: chapterIndex,
                                paragraph: curlAnchorPara,
                                chunk: curlAnchorChunk) ?? 0
    }

    /// 当前章±相邻章预分页：卷过章界无缝。按章缓存（D-69）：
    /// 跨章界只测高新进窗口的一章，排版签名变化整表失效；
    /// 主题变化只进 curlVersion 清 VC 缓存，不重测高
    private func refreshCurlPages() {
        guard settings.pageAnimation == .curl,
              settings.pageTurnMode != .scroll,
              !chapters.isEmpty, viewWidth > 100, viewHeight > 100 else {
            curlPages = []
            return
        }
        if curlLayoutSignature != curlLayoutKey {
            curlLayoutSignature = curlLayoutKey
            curlChapterCache = [:]
        }
        let pageHeight = max(viewHeight - headerReserve - footerReserve
                             - settings.verticalMargin * 2, 200)
        let textWidth = doublePageActive
            ? CGFloat(ReaderPageLayoutPolicy.columnWidth(
                viewWidth: Double(viewWidth),
                horizontalMargin: settings.horizontalMargin,
                gap: settings.doublePageGap))
            : max(viewWidth - settings.horizontalMargin * 2, 100)
        let spacing = settings.paragraphSpacing
            + (settings.paragraphBlankLine ? settings.fontSize : 0)
        let lineHeight = bodyLinePitch
        // 安全边距防裁字（D-69）：装箱只用可用高
        let usableHeight = PagePaginator.usableHeight(
            pageHeight: Double(pageHeight),
            lineHeight: Double(lineHeight))
        curlImageMaxHeight = pageHeight * 0.5
        let window = max(0, chapterIndex - 1)
            ... min(chapters.count - 1, chapterIndex + 1)
        var pages: [CurlPage] = []
        for ci in window {
            if let cached = curlChapterCache[ci] {
                pages.append(contentsOf: cached)
            } else {
                // 双页按栏分页再配对（D-110）：每栏按栏
                // 可用高装箱，旧整页两倍高+字数对半分栏
                // 左栏超高截断底行
                let columnPages = paginateChapter(
                    ci, textWidth: textWidth,
                    usableHeight: usableHeight,
                    spacing: Double(spacing),
                    lineHeight: Double(lineHeight))
                let chapterPages = doublePageActive
                    ? PagePaginator.pairColumns(columnPages)
                    : columnPages
                curlChapterCache[ci] = chapterPages
                pages.append(contentsOf: chapterPages)
            }
        }
        // 缓存有界：只留窗口三章
        curlChapterCache = curlChapterCache.filter {
            window.contains($0.key) }
        ensureCurlImages(window: window)
        curlPages = pages
        curlVersion = curlKey
    }

    /// 单章分页（D-77 跨页拆段填满）：标题/图片真测高
    /// （D-69）；段落不再整段装箱——下一段高于本页剩余高
    /// 时按剩余高拆前缀填满本页、余下续下页（续块不缩进、
    /// 不加段距），页底空白至多一行。旧整段装箱+仅超整页
    /// 长段切块，页底常留大片空白（0.10.2 真机实证）。
    private func paginateChapter(_ ci: Int, textWidth: CGFloat,
                                 usableHeight: Double,
                                 spacing: Double,
                                 lineHeight: Double) -> [CurlPage] {
        let ch = chapters[ci]
        var pages: [[CurlPageItem]] = [[]]
        var used = 0.0
        func newPage() {
            pages.append([])
            used = 0
        }
        /// 整项入页：装不下且本页非空先换页；单项超整页
        /// 独占一页（图片/标题）
        func addWhole(_ item: CurlPageItem, height: Double) {
            let gap = pages[pages.count - 1].isEmpty
                ? 0 : item.spacingBefore
            if !pages[pages.count - 1].isEmpty,
               used + gap + height > usableHeight {
                newPage()
                pages[pages.count - 1].append(item)
                used = height
            } else {
                pages[pages.count - 1].append(item)
                used += gap + height
            }
        }
        var afterTitle = false
        if settings.showChapterTitle {
            addWhole(CurlPageItem(
                chapterIndex: ci, paragraphIndex: -1,
                text: display(ch.title), isChapterTitle: true),
                height: Double(measureTitleHeight(
                    display(ch.title), width: textWidth))
                    + settings.titleTopMargin
                    + settings.titleBodySpacing)
            afterTitle = true
        }
        let hideSet = skipInfo(ch).hide
        for (pi, paragraph) in ch.paragraphs.enumerated() {
            for image in inlineImages(ch, before: pi) {
                addWhole(CurlPageItem(
                    chapterIndex: ci, paragraphIndex: pi, text: "",
                    imageFileName: image.fileName,
                    spacingBefore: afterTitle ? 0 : spacing),
                    height: measureImageHeight(
                        image, textWidth: textWidth))
                afterTitle = false
            }
            // 阅读隐藏段不进卷页（D-73）
            if hideSet.contains(pi) { continue }
            var rest = display(paragraph)
            var chunkIndex = 0
            while !rest.isEmpty {
                let indent = chunkIndex == 0
                let spacingBefore = chunkIndex == 0
                    ? (afterTitle ? 0 : spacing) : 0
                let height = Double(measureHeight(
                    rest, width: textWidth, indent: indent))
                let gap = pages[pages.count - 1].isEmpty
                    ? 0 : spacingBefore
                let remaining = usableHeight - used - gap
                if height <= remaining {
                    pages[pages.count - 1].append(CurlPageItem(
                        chapterIndex: ci, paragraphIndex: pi,
                        text: rest, chunkIndex: chunkIndex,
                        spacingBefore: spacingBefore))
                    used += gap + height
                    rest = ""
                } else if !PagePaginator.canSplitLine(
                              remaining: remaining,
                              lineHeight: lineHeight),
                          !pages[pages.count - 1].isEmpty {
                    // 剩余装不下一整行才整段下页（D-84）：
                    // 旧 1.5 行阈值页底常空一至一行半，
                    // 装得下一行就拆一行填满
                    newPage()
                } else {
                    let count = PagePaginator.prefixFittingCount(
                        rest, maxHeight: remaining) {
                        Double(self.measureHeight(
                            $0, width: textWidth, indent: indent))
                    }
                    if count <= 0 {
                        if pages[pages.count - 1].isEmpty {
                            // 空页仍装不下（异常高行）：整段
                            // 独占，宁溢出不死循环
                            pages[pages.count - 1].append(
                                CurlPageItem(
                                    chapterIndex: ci,
                                    paragraphIndex: pi, text: rest,
                                    chunkIndex: chunkIndex,
                                    spacingBefore: spacingBefore))
                            used = usableHeight
                            rest = ""
                        } else {
                            newPage()
                        }
                    } else {
                        let chunk = String(rest.prefix(count))
                        pages[pages.count - 1].append(CurlPageItem(
                            chapterIndex: ci, paragraphIndex: pi,
                            text: chunk, chunkIndex: chunkIndex,
                            spacingBefore: spacingBefore))
                        rest = String(rest.dropFirst(count))
                        chunkIndex += 1
                        newPage()
                    }
                }
            }
            afterTitle = false
        }
        return pages.filter { !$0.isEmpty }.map {
            CurlPage(chapterIndex: ci, items: $0)
        }
    }

    /// 标题测高：与渲染 .title3.bold() 同字体同宽 boundingRect，
    /// 长标题多行不再按固定倍数低估溢出（D-69）
    private func measureTitleHeight(_ text: String,
                                    width: CGFloat) -> CGFloat {
        let base = UIFont.preferredFont(forTextStyle: .title3)
        let font = base.fontDescriptor.withSymbolicTraits(.traitBold)
            .map { UIFont(descriptor: $0, size: 0) } ?? base
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width,
                         height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: font], context: nil)
        return ceil(rect.height)
    }

    /// 图片测高：像素宽高比（预热图或 ImageIO 只读尺寸，
    /// 不全解码），EXIF 方向 5–8 宽高互换；未知回退估值
    private func measureImageHeight(_ image: InlineImage,
                                    textWidth: CGFloat) -> Double {
        var pixelWidth = 0.0
        var pixelHeight = 0.0
        if let cached = preloadedImages[image.fileName] {
            pixelWidth = Double(cached.size.width * cached.scale)
            pixelHeight = Double(cached.size.height * cached.scale)
        } else if let source = CGImageSourceCreateWithURL(
                      inlineImageURL(image) as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(
                      source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? NSNumber,
                  let h = props[kCGImagePropertyPixelHeight] as? NSNumber {
            pixelWidth = w.doubleValue
            pixelHeight = h.doubleValue
            let orientation = (props[kCGImagePropertyOrientation]
                as? NSNumber)?.intValue ?? 1
            if (5...8).contains(orientation) {
                swap(&pixelWidth, &pixelHeight)
            }
        }
        return PagePaginator.imageHeight(
            pixelWidth: pixelWidth, pixelHeight: pixelHeight,
            textWidth: Double(textWidth),
            maxHeight: Double(curlImageMaxHeight))
    }

    /// 卷页窗口内嵌图预热（D-69 图片缓存）：±1 章图限尺寸
    /// 解码进 preloadedImages，渲染/高亮刷新不再同步全解码；
    /// 缓存有界只留窗口图（与 D-52 预加载同口径）
    private func ensureCurlImages(window: ClosedRange<Int>) {
        var keepNames: Set<String> = []
        for ci in window {
            for image in chapters[ci].inlineImages {
                keepNames.insert(image.fileName)
                if preloadedImages[image.fileName] == nil,
                   let decoded = LibraryStore.downsampledImage(
                       at: inlineImageURL(image), maxDimension: 1200) {
                    preloadedImages[image.fileName] = decoded
                }
            }
        }
        if preloadedImages.count > keepNames.count {
            preloadedImages = preloadedImages.filter {
                keepNames.contains($0.key) }
        }
    }

    /// 正文显式行高（D-79）：渲染与测高共用，见
    /// PagePaginator.linePitch
    private var bodyLinePitch: Double {
        let font = uiFont()
        return PagePaginator.linePitch(
            ascender: Double(font.ascender),
            descender: Double(font.descender),
            lineSpacing: settings.lineSpacing)
    }

    /// 测高与 paragraphText 渲染同口径（对齐/缩进/字距/
    /// 行高）；长段后续切块不缩进（段中续排，D-69）。
    /// 不带 .usesFontLeading（D-79）：SwiftUI Text 自然
    /// 行高不含字体 leading，带上每行多算楷体约
    /// 0.35em，页底空四分之一
    private func measureHeight(_ text: String, width: CGFloat,
                               indent: Bool = true) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = CGFloat(bodyLinePitch)
        style.maximumLineHeight = CGFloat(bodyLinePitch)
        style.alignment = settings.alignment == .justified
            ? .justified : .left
        style.firstLineHeadIndent = indent
            ? CGFloat(settings.firstLineIndent)
                * CGFloat(settings.fontSize) : 0
        var attrs: [NSAttributedString.Key: Any] = [
            .font: uiFont(), .paragraphStyle: style]
        if settings.letterSpacing != 0 { attrs[.kern] = settings.letterSpacing }
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: attrs, context: nil)
        return ceil(rect.height)
    }

    private func curlItemsColumn(_ items: [CurlPageItem]) -> some View {
        // 跳过朗读段淡化（D-73）；隐藏段分页时已剔除
        let skipSet: Set<Int> = items.first.flatMap {
            chapters.indices.contains($0.chapterIndex)
                ? skipInfo(chapters[$0.chapterIndex]).skip : nil
        } ?? []
        // 段距逐项（D-77）：新段加段距、跨页续块不加，
        // 与分页测高同口径；页首项不加
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                Group {
                if item.isChapterTitle {
                    Text(item.text).font(.title3.bold())
                        .foregroundStyle(displaySettings.effectiveText)
                        .multilineTextAlignment(titleTextAlignment)
                        .frame(maxWidth: .infinity,
                               alignment: titleFrameAlignment)
                        .padding(.top, settings.titleTopMargin)
                        .padding(.bottom, settings.titleBodySpacing)
                } else if let name = item.imageFileName,
                          chapters.indices.contains(item.chapterIndex),
                          let image = chapters[item.chapterIndex]
                              .inlineImages.first(where: {
                                  $0.fileName == name }) {
                    inlineImageView(image,
                                    maxHeight: curlImageMaxHeight)
                } else {
                    paragraphText(item.text, index: item.paragraphIndex,
                                  chapter: item.chapterIndex,
                                  indent: item.chunkIndex == 0,
                                  alreadyDisplayed: true)
                        .opacity(skipSet.contains(item.paragraphIndex)
                                 ? 0.35 : 1)
                }
                }
                .padding(.top, offset == 0 ? 0 : item.spacingBefore)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
    }

    private func curlPageView(_ page: CurlPage, back: Bool) -> some View {
        ZStack {
            displaySettings.effectiveBackground
            backgroundImageLayer
            Group {
                if doublePageActive {
                    // 双页卷页（D-110）：按分页配对的栏界
                    // 分左右栏，每栏高不超可用高不截行；
                    // 无栏界（旧缓存形态）回退字数对半
                    let left = page.columnBreak
                        ?? ReaderPageLayoutPolicy.leftColumnCount(
                            paragraphLengths: page.items.map {
                                max($0.text.count, 1) })
                    HStack(alignment: .top,
                           spacing: settings.doublePageGap) {
                        curlItemsColumn(Array(page.items.prefix(left)))
                        curlItemsColumn(Array(page.items.dropFirst(left)))
                    }
                    .overlay { doublePageDivider }
                } else {
                    curlItemsColumn(page.items)
                }
            }
            .padding(.horizontal, settings.horizontalMargin)
            .padding(.vertical, settings.verticalMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .topLeading)
            // 背面只留纸色不透字（D-80）：镜像透字与
            // 正面文字叠成乱码（录屏实证），真纸透字
            // 也远淡于可读，宁干净不乱码
            .opacity(back ? 0 : 1)
        }
        .clipped()
    }

    private var curlContent: some View {
        PageCurlReader(
            pages: curlPages, version: curlVersion,
            currentPage: currentCurlPage,
            makePageView: { i in
                AnyView(curlPageView(curlPages[i], back: false))
            },
            makeBackView: { i in
                AnyView(curlPageView(curlPages[i], back: true))
            },
            onPageChanged: { i in
                guard curlPages.indices.contains(i) else { return }
                readingAccumulator.interact(at: Date())
                let page = curlPages[i]
                // 锚点记页首项身份（段+切块，标题页段 -1）：
                // 重分页/主题刷新后派生当前页不回跳（D-69）
                if page.chapterIndex != chapterIndex {
                    pendingAnchor = max(page.firstParagraph, 0)
                    pendingCurlPara = page.items.first?.paragraphIndex
                    pendingCurlChunk = page.items.first?.chunkIndex
                    chapterIndex = page.chapterIndex
                } else {
                    if page.firstParagraph >= 0 {
                        anchorParagraph = page.firstParagraph
                    }
                    curlAnchorPara = page.items.first?.paragraphIndex
                        ?? curlAnchorPara
                    curlAnchorChunk = page.items.first?.chunkIndex ?? 0
                    // 同段切块翻页锚点段不变、onChange 不
                    // 触发，切块位置在此落盘（D-96）
                    saveReadingPosition()
                }
            },
            onCenterTap: {
                // 卷页中央点按同口径（D-153）：选字
                // 工具条打开时只取消选区不显隐菜单
                if selectionToolbar != nil {
                    dismissSelectionToolbar()
                } else if showAa { closeAaPanel() }
                else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showBars.toggle()
                    }
                }
            })
    }

    // MARK: - 正文

    @ViewBuilder
    private var content: some View {
        if let chapter {
            if chapter.isImageChapter, chapter.paragraphs.isEmpty || showPageImage {
                imageContent(chapter)
            } else if useCurl {
                curlContent
            } else {
                textContent(chapter)
            }
        } else {
            ProgressView()
        }
    }

    /// 大标题块（D-71）：显示开关/对齐/上边距/正文距/
    /// 段间距（与字数行距）真接渲染
    @ViewBuilder
    private func chapterTitleBlock(_ chapter: Chapter) -> some View {
        if settings.showChapterTitle {
            VStack(alignment: titleStackAlignment, spacing: 0) {
                Text(display(chapter.title))
                    .font(.title3.bold())
                    .foregroundStyle(displaySettings.effectiveText)
                    .multilineTextAlignment(titleTextAlignment)
                    .frame(maxWidth: .infinity,
                           alignment: titleFrameAlignment)
                // 本章字数/预计时长（D-55）
                Text(ChapterReadingEstimate.text(
                    characters: chapter.paragraphs.reduce(0) {
                        $0 + $1.count },
                    readCharacters: book.readCharacters,
                    readingSeconds: book.readingSeconds))
                    .font(.caption2)
                    .foregroundStyle(displaySettings.theme.secondary)
                    .frame(maxWidth: .infinity,
                           alignment: titleFrameAlignment)
                    .padding(.top, settings.titleParagraphSpacing)
            }
            .padding(.top, settings.titleTopMargin)
            .padding(.bottom, settings.titleBodySpacing)
        }
    }

    private var titleStackAlignment: HorizontalAlignment {
        switch settings.titleAlignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
    private var titleTextAlignment: TextAlignment {
        switch settings.titleAlignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
    private var titleFrameAlignment: Alignment {
        switch settings.titleAlignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    /// 单栏段落列（双页时左右各一栏，左栏含大标题先读）
    private func paragraphColumn(_ chapter: Chapter,
                                 range: Range<Int>,
                                 showTitle: Bool) -> some View {
        LazyVStack(alignment: .leading,
                   spacing: settings.paragraphSpacing
                       + (settings.paragraphBlankLine
                          ? settings.fontSize : 0)) {
            if showTitle { chapterTitleBlock(chapter) }
            let skip = skipInfo(chapter)
            ForEach(Array(range), id: \.self) { index in
                ForEach(inlineImages(chapter, before: index),
                        id: \.fileName) { image in
                    inlineImageView(image)
                }
                if skip.hide.contains(index) {
                    // 阅读隐藏（D-73）：留零高锚点，跳段/
                    // 书签定位不丢
                    Color.clear.frame(height: 0).id(index)
                } else {
                paragraphText(chapter.paragraphs[index], index: index)
                    .id(index)
                    // 跳过朗读段淡化+标记（D-73），不隐藏
                    // 时一眼可见哪段不读
                    .opacity(skip.skip.contains(index) ? 0.35 : 1)
                    .overlay(alignment: .topLeading) {
                        if skip.skip.contains(index) {
                            Text("跳过朗读")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary,
                                            in: Capsule())
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if store.note(
                            bookID: book.id,
                            chapterIndex: chapterIndex,
                            paragraphIndex: index)?
                            .isFavorite == true {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.orange)
                                .padding(.top, 2)
                        }
                    }
                    .onAppear { visibleParagraphs.insert(index) }
                    .onDisappear { visibleParagraphs.remove(index) }
                }
            }
            if range.upperBound == chapter.paragraphs.count {
                ForEach(inlineImages(chapter,
                                     before: chapter.paragraphs.count),
                        id: \.fileName) { image in
                    inlineImageView(image)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func textContent(_ chapter: Chapter) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if doublePageActive {
                        // 双页两栏（D-71）：按字数对半分栏，
                        // 页间距+双页线按设置
                        let left = ReaderPageLayoutPolicy
                            .leftColumnCount(
                                paragraphLengths: chapter.paragraphs
                                    .map(\.count))
                        HStack(alignment: .top,
                               spacing: settings.doublePageGap) {
                            paragraphColumn(chapter,
                                            range: 0..<left,
                                            showTitle: true)
                            paragraphColumn(
                                chapter,
                                range: left..<chapter.paragraphs.count,
                                showTitle: false)
                        }
                        .overlay { doublePageDivider }
                    } else {
                        paragraphColumn(
                            chapter,
                            range: 0..<chapter.paragraphs.count,
                            showTitle: true)
                    }
                }
                .padding(.horizontal, settings.horizontalMargin)
                .padding(.vertical, settings.verticalMargin)
            }
            .onAppear {
                proxy.scrollTo(scrollRequestPara ?? anchorParagraph,
                               anchor: .top)
                // 请求消费后清掉，防后续换章误滚旧段
                scrollRequestPara = nil
            }
            .onChange(of: anchorParagraph) { _, target in
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            // 定位请求令牌（D-103）：锚点同值/章节异步
            // 加载后强制滚到命中段
            .onChange(of: scrollRequestToken) { _, _ in
                if let para = scrollRequestPara {
                    proxy.scrollTo(para, anchor: .top)
                    scrollRequestPara = nil
                }
            }
            .onChange(of: chapterIndex) { _, _ in
                // pending 未消费时用它，已消费时 anchor
                // 已是目标段，两序都落命中段
                proxy.scrollTo(pendingAnchor ?? anchorParagraph,
                               anchor: .top)
            }
            .background(GeometryReader { geo in
                Color.clear.onAppear { viewWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in viewWidth = w }
            })
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                handleTap(x: value.location.x)
            })
            .simultaneousGesture(DragGesture(minimumDistance: 60).onEnded { value in
                handleSwipe(translation: value.translation)
            })
        }
    }

    @ViewBuilder
    private var backgroundImageLayer: some View {
        if let name = settings.backgroundImageName,
           let image = UIImage(contentsOfFile: store.backgroundImageURL(name: name).path) {
            Image(uiImage: image).resizable().scaledToFill()
                .opacity(settings.backgroundImageOpacity)
                .allowsHitTesting(false)
        }
    }

    /// 小部件小标题（D-71）：六方位+偏移，菜单隐藏或
    /// Aa 打开时显示（改设置当场可见），不截点击
    @ViewBuilder
    private var widgetTitleLayer: some View {
        if settings.widgetTitleEnabled, !showBars || showAa,
           let text = WidgetTitlePolicy.text(
               content: settings.widgetTitleContent,
               bookTitle: display(book.title),
               chapterTitle: display(chapter?.title ?? ""),
               isFirstPage: effectiveAnchor == 0
                   && curlAnchorPara <= 0) {
            Text(text)
                .font(.system(size: settings.widgetFontSize))
                .foregroundStyle(displaySettings.theme.secondary)
                .lineLimit(1)
                .padding(.horizontal, settings.horizontalMargin)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: settings.widgetTitlePosition.alignment)
                .offset(x: settings.widgetOffsetX,
                        y: settings.widgetOffsetY)
                .padding(.bottom, showAa
                         && settings.widgetTitlePosition.isTop == false
                         ? aaPanelHeightResolved + 16 : 0)
                .allowsHitTesting(false)
        }
    }

    /// 双页线（D-71）：居中竖线，宽/高比/深浅按设置
    @ViewBuilder
    private var doublePageDivider: some View {
        if doublePageActive, settings.doublePageLineEnabled {
            Rectangle()
                .fill(displaySettings.effectiveText
                    .opacity(settings.doublePageLineOpacity))
                .frame(width: max(settings.doublePageLineWidth, 0.5),
                       height: viewHeight
                           * settings.doublePageLineHeightRatio)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }

    private var headerFooterLayer: some View {
        VStack {
            // Aa 面板打开时菜单栏隐藏，页眉页脚照常显示，改相关
            // 设置当场可见（D-38）；页脚抬到面板上方不被卡片盖住
            if settings.headerEnabled, !showBars || showAa {
                HStack {
                    if settings.headerAlignment != .leading { Spacer() }
                    Text(headerFooterText(settings.headerContent))
                    if settings.headerAlignment != .trailing { Spacer() }
                }
                .font(.caption2).foregroundStyle(displaySettings.theme.secondary)
                .padding(.horizontal, settings.horizontalMargin).padding(.top, 8)
            }
            Spacer()
            if settings.footerEnabled, !showBars || showAa {
                HStack(spacing: 6) {
                    if settings.footerAlignment != .leading { Spacer() }
                    footerProgress
                    // D-66 去重：内容=进度且样式含百分比时
                    // 只显示一个百分比，不再并排重复
                    if FooterProgressDedup.showsContentText(
                        content: settings.footerContent,
                        style: settings.progressStyle) {
                        Text(headerFooterText(settings.footerContent))
                    }
                    if settings.footerAlignment != .trailing { Spacer() }
                }
                .font(.caption2).foregroundStyle(displaySettings.theme.secondary)
                .padding(.horizontal, settings.horizontalMargin).padding(.bottom, 8)
            }
        }
        .padding(.bottom, showAa ? aaPanelHeightResolved + 16 : 0)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var footerProgress: some View {
        switch settings.progressStyle {
        case .percent:
            Text(progressPercentText).monospacedDigit()
        case .bar:
            ProgressView(value: progressFraction).frame(width: 90)
        case .ring:
            ZStack {
                Circle().stroke(displaySettings.theme.secondary.opacity(0.3),
                                lineWidth: 2.5)
                Circle().trim(from: 0, to: progressFraction)
                    .stroke(displaySettings.theme.secondary,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16)
        case .percentAndBar:
            HStack(spacing: 4) {
                ProgressView(value: progressFraction).frame(width: 70)
                Text(progressPercentText).monospacedDigit()
            }
        case .none:
            EmptyView()
        }
    }

    private var progressFraction: Double {
        ReaderProgress.fraction(chapterIndex: chapterIndex,
                                chapterCount: chapters.count,
                                anchor: effectiveAnchor,
                                paragraphCount: chapter?.paragraphs.count ?? 0)
    }
    private var progressPercentText: String {
        ReaderProgress.percentText(progressFraction)
    }

    /// 页眉/页脚任一开启且内容含时间/电量才需要时钟刷新
    private var needsClockRefresh: Bool {
        (settings.headerEnabled && settings.headerContent.needsClockRefresh)
            || (settings.footerEnabled
                && settings.footerContent.needsClockRefresh)
    }
    private var clockRefreshKey: String {
        "\(settings.headerEnabled)-\(settings.headerContent.rawValue)"
            + "-\(settings.footerEnabled)-\(settings.footerContent.rawValue)"
    }

    private func headerFooterText(_ content: HeaderFooterContent) -> String {
        switch content {
        case .bookTitle: return display(book.title)
        case .chapterTitle: return display(chapter?.title ?? "")
        case .time:
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            return f.string(from: clockTick)
        case .progress: return progressPercentText
        case .battery:
            return batteryText
        case .bookAndChapter:
            return display(book.title) + " · " + display(chapter?.title ?? "")
        case .chapterCount:
            return "第\(chapterIndex + 1)/\(max(chapters.count, 1))章"
        case .chapterProgress:
            let total = max(chapter?.paragraphs.count ?? 1, 1)
            return "章内\(Int(Double(effectiveAnchor) / Double(total) * 100))%"
        case .timeAndBattery:
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            return f.string(from: clockTick) + " · " + batteryText
        }
    }

    private var batteryText: String {
        let level = UIDevice.current.batteryLevel
        return level >= 0 ? "\(Int(level * 100))%" : "电量—"
    }

    // MARK: - 朗读悬浮球（第十一波 D-49；缓存进度
    // 在展开面板内，D-84 取消顶部缓存条）

    /// 悬浮球（D-74 srv 定）：点球=开始/暂停朗读，长按展开
    /// 小面板（上下句/停止/语速/收藏音色/进入配置），拖动
    /// 跟手、松手贴最近左右边，三手势不冲突（拖动最小
    /// 距离 8pt，长按 0.45s，点按不被长按吞）。
    private var ballVisible: Bool {
        !ballDismissed && (ttsPlayer.isActive || ballEverListened
            || store.listeningHistory.contains {
                $0.bookID == book.id
            })
    }

    private var ttsFloatingBall: some View {
        // D-100 抄参考样式：左侧圆形封面球 + 胶囊条（D-101 跟随主题）
        // （上一句/蓝色圆形暂停/下一句）+ × 关闭。
        // 点封面球展开全屏听书页；长按展开旧小面板
        // （收藏音色/缓存/进入配置）；拖动跟手松手贴边。
        ZStack {
            if ballExpanded {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) {
                            ballExpanded = false
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                if ballExpanded {
                    // 面板独立夹回屏内（D-108）：球贴右/
                    // 靠顶展开不超屏，球本身位置不变
                    ballPanel
                        .offset(ReaderLayoutPolicy.ballPanelShift(
                            totalOffset: CGSize(
                                width: ballOffset.width
                                    + ballDragOffset.width,
                                height: ballOffset.height
                                    + ballDragOffset.height),
                            panelWidth: ReaderLayoutPolicy
                                .ballPanelWidth(viewWidth: viewWidth),
                            panelHeight: ballPanelRenderedHeight,
                            viewWidth: viewWidth,
                            viewHeight: viewHeight,
                            bottomPadding: ReaderLayoutPolicy
                                .ballBottomPadding(
                                    viewHeight: viewHeight,
                                    expanded: true)))
                        .transition(.opacity)
                }
                HStack(spacing: 10) {
                    CoverBallView(
                        book: book,
                        dark: ListeningPalette.readerDark(
                            settings: displaySettings))
                        .contentShape(Circle())
                        .onTapGesture {
                            ballExpanded = false
                            showFullscreenListening = true
                        }
                        .onLongPressGesture(minimumDuration: 0.45) {
                            ListeningBallHaptics.expand()
                            withAnimation(.easeOut(duration: 0.18)) {
                                ballExpanded.toggle()
                            }
                        }
                        .simultaneousGesture(DragGesture(
                            minimumDistance: 8,
                            coordinateSpace: .global)
                            .onChanged {
                                ballDragOffset = $0.translation
                            }
                            .onEnded { value in
                                let maxRight = max(
                                    viewWidth - 56 - 32, 0)
                                let proposedX = ballOffset.width
                                    + value.translation.width
                                ballOffset = ReaderLayoutPolicy
                                    .clampedBallOffset(
                                        CGSize(
                                            width: proposedX
                                                > maxRight / 2
                                                ? maxRight : 0,
                                            height: ballOffset.height
                                                + value.translation
                                                    .height),
                                        viewWidth: viewWidth,
                                        viewHeight: viewHeight)
                                ballDragOffset = .zero
                            })
                        .accessibilityLabel(
                            "封面球：点按展开全屏听书，长按展开控制面板")
                    if ListeningControlPolicy.capsuleVisible(
                        isActive: ttsPlayer.isActive) {
                        ListeningCapsuleBar(
                            dark: ListeningPalette.readerDark(
                                settings: displaySettings),
                            isPlaying: ttsPlayer.state != .paused,
                            canPrevious:
                                ttsPlayer.currentSentenceIndex > 0,
                            canNext: ttsPlayer.currentSentenceIndex + 1
                                < ttsPlayer.sentences.count,
                            onPrevious: {
                                ttsPlayer.jumpToSentence(
                                    ttsPlayer.currentSentenceIndex - 1)
                            },
                            onToggle: { toggleBallPlayback() },
                            onNext: {
                                ttsPlayer.jumpToSentence(
                                    ttsPlayer.currentSentenceIndex + 1)
                            },
                            onClose: {
                                // × 关闭朗读并收球（本次阅读；
                                // 下次开始朗读自动再出现 D-61）
                                ballExpanded = false
                                stopPlayback()
                                ballDismissed = true
                            })
                    }
                }
            }
            .padding(.leading, 16)
            .padding(.bottom, ReaderLayoutPolicy.ballBottomPadding(
                viewHeight: viewHeight, expanded: ballExpanded))
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .bottomLeading)
            .offset(x: ballOffset.width + ballDragOffset.width,
                    y: ballOffset.height + ballDragOffset.height)
        }
    }

    /// 面板高确定估算（D-80）：旧 GeometryReader 实测
    /// 回写 frame 高形成反馈环，句位/缓存文案变化即
    /// 改高抖动；按行构成估算，横屏封顶滚动
    private var ballPanelRenderedHeight: CGFloat {
        ReaderLayoutPolicy.ballPanelHeight(
            contentHeight: ReaderLayoutPolicy
                .ballPanelContentEstimate(
                    hasFavorites: !store.ttsSettings
                        .favoriteVoices.isEmpty,
                    isFallbackOffline:
                        ttsPlayer.isNetworkFallbackOffline),
            viewHeight: viewHeight)
    }

    private var ballPanel: some View {
        // 面板加收藏音色/定时后变高（D-74）：横屏可滚动，
        // 高度按屏高封顶（与 ballBottomPadding 同口径，
        // ballPanelMaxHeight），不顶出屏
        ScrollView(showsIndicators: false) {
        VStack(spacing: 5) {
            Text("第 \(max(ttsPlayer.currentSentenceIndex + 1, 1))/\(ttsPlayer.sentences.count) 句 · 已缓存 \(ttsPlayer.cacheProgress.cachedSentences)/\(ttsPlayer.cacheProgress.plannedSentences) 句")
                .font(.caption2).monospacedDigit().lineLimit(1)
            // 降级状态可点立即重试（D-157）
            FallbackRetryStatusView(player: ttsPlayer)
            // 缓存进度条（D-84）：顶部条取消后只在展开
            // 面板内显示，口径同旧顶部条 aheadFraction
            ProgressView(value: ttsPlayer.cacheProgress.aheadFraction)
                .scaleEffect(y: 0.6)
                .frame(maxWidth: 252)
            HStack(spacing: 10) {
                ballButton("上一句", icon: "backward.fill") {
                    ttsPlayer.jumpToSentence(ttsPlayer.currentSentenceIndex - 1)
                }
                ballButton(ttsPlayer.isActive
                           && ttsPlayer.state != .paused
                           ? "暂停" : "朗读",
                           icon: ttsPlayer.isActive
                               && ttsPlayer.state != .paused
                               ? "pause.fill" : "play.fill") {
                    toggleBallPlayback()
                }
                ballButton("下一句", icon: "forward.fill") {
                    ttsPlayer.jumpToSentence(ttsPlayer.currentSentenceIndex + 1)
                }
                ballButton("停止", icon: "stop.fill") {
                    ballExpanded = false
                    stopPlayback()
                }
                ballButton("关闭", icon: "xmark") {
                    // 手动关闭悬浮球：本次阅读不再显示，
                    // 下次开始朗读自动再出现（D-61）
                    ballExpanded = false
                    ballDismissed = true
                }
            }
            HStack(spacing: 10) {
                Text("语速").font(.caption2)
                Button("-5%") { adjustRate(-5) }.font(.caption)
                Text("\(Int(store.ttsSettings.effectiveRate(fallbackOffline: ttsPlayer.isNetworkFallbackOffline)))%")
                    .font(.caption).monospacedDigit().frame(width: 44)
                Button("+5%") { adjustRate(5) }.font(.caption)
            }
            // 倍速快捷档（D-55）：一键设语速，当前档高亮
            HStack(spacing: 6) {
                ForEach(SpeechRatePreset.all, id: \.label) { preset in
                    Button(preset.label) { setRate(preset.rate) }
                        .font(.caption2)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(
                            SpeechRatePreset.isSelected(
                                rate: store.ttsSettings.effectiveRate(
                                    fallbackOffline:
                                        ttsPlayer.isNetworkFallbackOffline),
                                preset: preset.rate)
                                ? displaySettings.effectiveText
                                    .opacity(0.18) : Color.clear,
                            in: Capsule())
                }
            }
            ballFavoriteVoices
            // 进入配置（D-114）：面板删定时区，
            // 直达听书配置页（定时在底栏睡眠/听书页）
            Button {
                ballExpanded = false
                showTTS = true
            } label: {
                Label("进入配置", systemImage: "gearshape")
                    .font(.caption)
                    .frame(maxWidth: 252)
                    .padding(.vertical, 6)
                    .background(displaySettings.effectiveText
                        .opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(9)
        }
        .frame(width: ReaderLayoutPolicy.ballPanelWidth(
                    viewWidth: viewWidth),
               height: ballPanelRenderedHeight)
        .foregroundStyle(displaySettings.effectiveText)
        // 不透明底、无阴影（D-78）：半透明+阴影展开
        // 动画中合成残影，与 Aa 面板同因同修
        .background(displaySettings.effectiveBackground,
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(barDivider, lineWidth: 0.5))
    }

    private func ballButton(_ title: String, icon: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption2)
            }
        }
        .buttonStyle(.plain)
    }

    /// 点球/面板朗读钮共用（D-74）：未朗读从待播句开始，
    /// 暂停中继续，朗读中暂停
    private func toggleBallPlayback() {
        if !ttsPlayer.isActive {
            playFromResumeSentence()
        } else if ttsPlayer.state == .paused {
            ttsPlayer.resume()
        } else { ttsPlayer.pause() }
    }

    /// 收藏音色横滑（D-74）：点选即时切换，朗读中后续句
    /// 按新音色合成（updateSettings 指纹失效旧缓存）；
    /// 导入配置已被删除的收藏项点选时明确提示不静默失败
    @State private var ballVoiceHint: String?
    private var ballFavoriteVoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("收藏音色").font(.caption2)
            if store.ttsSettings.favoriteVoices.isEmpty {
                Text("在听书页音色列表点星标收藏后，这里可快捷切换")
                    .font(.caption2).opacity(0.7)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.ttsSettings.favoriteVoices) { fav in
                            Button(fav.display) {
                                applyFavoriteVoice(fav)
                            }
                            .font(.caption2).lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                store.ttsSettings.isCurrentFavorite(fav)
                                    ? displaySettings.effectiveText
                                        .opacity(0.18) : Color.clear,
                                in: Capsule())
                            .overlay(Capsule().stroke(
                                barDivider, lineWidth: 0.5))
                        }
                    }
                }
                .frame(maxWidth: 252)
            }
            if let ballVoiceHint {
                Text(ballVoiceHint).font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: 252, alignment: .leading)
    }

    private func applyFavoriteVoice(_ favorite: FavoriteVoice) {
        if favorite.engine == .nrs,
           !store.nrsConfigs.contains(where: {
               $0.id == favorite.configID
           }) {
            ballVoiceHint = "收藏的导入配置已删除，请在听书页重新收藏"
            return
        }
        ballVoiceHint = nil
        store.ttsSettings.applyFavoriteVoice(favorite)
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    private func sleepRemainingText(now: Date) -> String {
        var parts: [String] = []
        if let deadline = ttsPlayer.sleepDeadline {
            parts.append(SleepTimerPreset.remainingText(
                deadline: deadline, now: now))
        } else if store.ttsSettings.sleepMinutes > 0 {
            parts.append("\(store.ttsSettings.sleepMinutes) 分钟（开始朗读后计时）")
        }
        if let remaining = sleepChaptersRemaining, ttsPlayer.isActive {
            parts.append("还剩 \(remaining) 章")
        } else if store.ttsSettings.sleepChapters > 0 {
            parts.append("\(store.ttsSettings.sleepChapters) 章")
        }
        return parts.isEmpty ? "未设定" : parts.joined(separator: " · ")
    }

    private func setSleepTimer(minutes: Int, chapters: Int) {
        store.ttsSettings.sleepMinutes = minutes
        store.ttsSettings.sleepChapters = chapters
        // 分钟档朗读中立即重排/取消（播放器 updateSettings）
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    /// 底栏睡眠直达（D-92/D-106 紧凑重排）：芯片
    /// 横排+定高 detent，不用 Form/.medium 留大空白；
    /// 与悬浮窗/听书页同一设置字段，分钟档朗读中
    /// 立即重排，章数档当前章重计数。
    private var sleepTimerSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("睡眠").font(.headline)
                Spacer()
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    Text(sleepRemainingText(now: context.date))
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button("完成") { showSleepTimer = false }
                    .font(.subheadline.bold())
            }
            sleepChipRow(title: "按分钟",
                         options: [(0, "不定时")]
                            + SleepTimerPreset.minutes.map { ($0, "\($0) 分") },
                         selected: store.ttsSettings.sleepMinutes) { m in
                setSleepTimer(minutes: m,
                              chapters: store.ttsSettings.sleepChapters)
            }
            sleepChipRow(title: "按章数",
                         options: [(0, "不按章")]
                            + SleepTimerPreset.chapters.map { ($0, "\($0) 章") },
                         selected: store.ttsSettings.sleepChapters) { c in
                setSleepTimer(minutes: store.ttsSettings.sleepMinutes,
                              chapters: c)
            }
            HStack(spacing: 12) {
                Toggle("到时渐弱淡出", isOn: Binding(
                    get: { store.ttsSettings.sleepFadeEnabled },
                    set: { store.ttsSettings.sleepFadeEnabled = $0
                           ttsPlayer.updateSettings(
                               store.ttsSettings,
                               nrsConfig: store.selectedNRSConfig) }))
                    .font(.subheadline)
                if store.ttsSettings.sleepMinutes > 0
                    || store.ttsSettings.sleepChapters > 0 {
                    Button("取消定时", role: .destructive) {
                        setSleepTimer(minutes: 0, chapters: 0)
                    }
                    .font(.subheadline)
                }
            }
            Text("分钟与章数任一先到先停；未朗读时下次开始生效，朗读中改分钟立即重排。")
                .font(.caption2).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .readerMenuSurface(menuPalette)
        .presentationBackground { menuPalette.gradient }
        .presentationDetents([.height(
            ReaderLayoutPolicy.bottomMenuCompactHeight)])
        .presentationDragIndicator(.visible)
    }

    private func sleepChipRow(
        title: String, options: [(Int, String)],
        selected: Int, onPick: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(options, id: \.0) { option in
                    Button { onPick(option.0) } label: {
                        Text(option.1)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(selected == option.0
                                        ? Color.accentColor
                                        : menuPalette.chip,
                                        in: Capsule())
                            .foregroundStyle(selected == option.0
                                             ? Color.white
                                             : menuPalette.foreground)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func setRate(_ rate: Double) {
        store.ttsSettings.setEffectiveRate(
            rate, fallbackOffline: ttsPlayer.isNetworkFallbackOffline)
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    private func adjustRate(_ delta: Double) {
        let current = store.ttsSettings.effectiveRate(
            fallbackOffline: ttsPlayer.isNetworkFallbackOffline)
        store.ttsSettings.setEffectiveRate(
            current + delta,
            fallbackOffline: ttsPlayer.isNetworkFallbackOffline)
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    private func imageContent(_ chapter: Chapter) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(chapter.imageNames, id: \.self) { name in
                    let url = store.bookDir(book)
                        .appendingPathComponent("pages")
                        .appendingPathComponent(LibraryStore.safeBasename(name) ?? "invalid-page")
                    if let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
            }
            .padding(.vertical, settings.verticalMargin)
        }
        .simultaneousGesture(SpatialTapGesture().onEnded { value in
            handleTap(x: value.location.x)
        })
        // 图片页与文本页同手势（D-67）：滑动换章此前只挂
        // 文本页，图片章在滑动模式下无法换章
        .simultaneousGesture(DragGesture(minimumDistance: 60).onEnded { value in
            handleSwipe(translation: value.translation)
        })
        .background(GeometryReader { geo in
            Color.clear.onAppear { viewWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, w in viewWidth = w }
        })
    }

    /// 段落渲染：NSAttributedString 承载字重/字距/首行缩进/两端对齐，
    /// 当前朗读句高亮（按句文本匹配）
    private func paragraphText(_ paragraph: String, index: Int,
                               chapter: Int? = nil,
                               indent: Bool = true,
                               alreadyDisplayed: Bool = false) -> some View {
        let displayText = alreadyDisplayed ? paragraph : display(paragraph)
        let attributed = NSMutableAttributedString(string: displayText)
        let full = NSRange(location: 0, length: attributed.length)
        attributed.addAttribute(.font, value: uiFont(), range: full)
        attributed.addAttribute(.foregroundColor,
                                value: UIColor(displaySettings.effectiveText), range: full)
        if settings.letterSpacing != 0 {
            attributed.addAttribute(.kern, value: settings.letterSpacing, range: full)
        }
        // 加粗量（D-71）：负描边宽加粗字形，导入字体同样生效
        if settings.boldAmount > 0 {
            attributed.addAttribute(
                .strokeWidth, value: -settings.boldAmount * 2.5,
                range: full)
            attributed.addAttribute(
                .strokeColor,
                value: UIColor(displaySettings.effectiveText),
                range: full)
        }
        let style = NSMutableParagraphStyle()
        // 显式行高含行距（D-79），与测高同口径；
        // 不再另设 lineSpacing 防双算
        style.minimumLineHeight = CGFloat(bodyLinePitch)
        style.maximumLineHeight = CGFloat(bodyLinePitch)
        style.alignment = settings.alignment == .justified ? .justified : .left
        style.firstLineHeadIndent = indent
            ? CGFloat(settings.firstLineIndent) * CGFloat(settings.fontSize) : 0
        attributed.addAttribute(.paragraphStyle, value: style, range: full)
        if ttsPlayer.isActive,
           ttsPlayer.sentences.indices.contains(ttsPlayer.currentSentenceIndex) {
            let current = display(ttsPlayer.sentences[ttsPlayer.currentSentenceIndex])
            let range = (displayText as NSString).range(of: current)
            if range.location != NSNotFound {
                attributed.addAttribute(.backgroundColor,
                                        value: UIColor.systemBlue.withAlphaComponent(0.45), // D-100 当前句蓝底高亮（截图1）
                                        range: range)
            }
        }
        // 划线（D-119）：选字划线只画选中范围，旧整段
        // 划线整段；样式下划线/波浪线/高亮/虚线，
        // 朗读/搜索高亮在其后叠加覆盖对应范围
        if let note = store.note(bookID: book.id,
                                 chapterIndex: chapter ?? chapterIndex,
                                 paragraphIndex: index),
           note.hasHighlight {
            let range = SelectionToolbarPolicy.styleRange(
                selectedText: note.selectedText, in: displayText)
            let color = UIColor(note.color.uiColor)
            switch note.style {
            case .highlight:
                attributed.addAttribute(
                    .backgroundColor,
                    value: color.withAlphaComponent(0.35), range: range)
            case .underline, .wavy, .dashed:
                // 波浪线系统无线型：单线+品红区分（DESIGN 明说）
                let lineColor = note.style == .wavy
                    ? UIColor.systemPink : color
                attributed.addAttribute(
                    .underlineStyle,
                    value: note.style == .dashed
                        ? NSUnderlineStyle.patternDash.rawValue
                            | NSUnderlineStyle.single.rawValue
                        : NSUnderlineStyle.single.rawValue,
                    range: range)
                attributed.addAttribute(
                    .underlineColor, value: lineColor, range: range)
            }
        }
        // 搜索高亮按简繁变体逐个匹配显示文本（D-52），
        // 与 BookSearch 按显示文本搜索的命中同坐标
        for term in searchHighlightTerms where !term.isEmpty {
            var searchStart = displayText.startIndex
            while searchStart < displayText.endIndex,
                  let range = displayText.range(
                    of: term, options: .caseInsensitive,
                    range: searchStart..<displayText.endIndex) {
                attributed.addAttribute(
                    .backgroundColor,
                    value: UIColor.orange.withAlphaComponent(0.45),
                    range: NSRange(range, in: displayText))
                searchStart = range.upperBound > range.lowerBound
                    ? range.upperBound
                    : displayText.index(after: range.lowerBound)
            }
        }
        // 长按选字（D-72/D-119）：UITextView 真选区+
        // 自绘浮动工具条，卷页同口径，不再整段菜单
        // 正文一律 UITextView 渲染（D-80）：SwiftUI Text
        // 忽略 NSParagraphStyle（行高/首行缩进/对齐/
        // 行距全不生效），旧渲染行距是字体自然行高、
        // 测高却按显式行高+行距算，每页多算约三成，
        // 页底空三成两修不愈即此。UITextView 与
        // boundingRect 同 TextKit 引擎，测高=渲染。
        let selectionChapter = chapter ?? chapterIndex
        return SelectableParagraphView(
            attributedText: attributed,
            // 卷页也真选字（D-119）：旧 alreadyDisplayed
            // 禁选字+整段长按菜单，srv 要选字不要整段
            selectable: settings.textSelectionEnabled,
            clearToken: clearSelectionToken,
            onSelectionChange: { selected, rect in
                if let selected {
                    selectionToolbar = SelectionToolbarState(
                        text: selected, paragraphIndex: index,
                        chapterIndex: selectionChapter, rect: rect)
                } else if selectionToolbar?.paragraphIndex == index,
                          selectionToolbar?.chapterIndex
                              == selectionChapter {
                    selectionToolbar = nil
                }
            })
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func uiFont() -> UIFont {
        // 纯取字体无副作用（D-87）：激活由启动预激活+
        // 阅读页 onAppear 触发，未就绪时 fontGateLayer
        // 门控正文，不画回退字体再闪变
        ReaderFontResolver.uiFont(settings: settings)
    }

    private func display(_ text: String) -> String {
        // 正文替换（D-72）在简繁转换后应用，规则原文与
        // 屏幕所见一致；阅读与卷页分页同口径
        TextRuleEngine.applyReplacements(
            ChineseConverter.convert(text,
                                     traditional: settings.traditional),
            rules: store.replacementRules, bookID: book.id)
    }

    /// 朗读句计划用替换后章节（D-72）：标题/段落先替换
    /// 再过滤切句，指纹吃替换后文本，规则改动自动失效
    private func replacedChapter(_ chapter: Chapter) -> Chapter {
        var copy = chapter
        copy.title = TextRuleEngine.applyReplacements(
            chapter.title, rules: store.replacementRules,
            bookID: book.id)
        copy.paragraphs = chapter.paragraphs.map {
            TextRuleEngine.applyReplacements(
                $0, rules: store.replacementRules, bookID: book.id)
        }
        return copy
    }

    /// 按段跳过判定（D-73）：按显示文本（简繁+替换后）
    /// 匹配，阅读标记/隐藏与朗读句计划消费同一集合，
    /// 两处口径一致不打架
    private func skipInfo(_ chapter: Chapter)
        -> (skip: Set<Int>, hide: Set<Int>) {
        // 无适用规则直接空集，不逐段算显示文本
        guard store.paragraphSkipRules.contains(
            where: { $0.applies(to: book.id) })
        else { return ([], []) }
        return ParagraphSkipEngine.skippedIndices(
            paragraphs: chapter.paragraphs.map { display($0) },
            rules: store.paragraphSkipRules, bookID: book.id)
    }

    // MARK: - 菜单条

    /// 栏内次级色：主题文字色 65% 透明度叠栏底，六主题与自定义色下
    /// 对比度均跟随正文（主题 secondary 的系统绿/棕在浅底上偏弱，D-35）
    private var barSecondary: Color { displaySettings.effectiveText.opacity(0.65) }
    private var barDivider: Color { displaySettings.effectiveText.opacity(0.14) }

    /// 顶栏：底色取主题 effectiveBackground（自定义色/背景图时同为近似底），
    /// 文字/图标取 effectiveText，纯黑夜间即黑底浅字（D-35）
    private var topBar: some View {
        HStack(spacing: 14) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.headline)
            }
            .accessibilityLabel("返回书架")
            VStack(alignment: .leading, spacing: 1) {
                Text(book.title).font(.subheadline.bold()).lineLimit(1)
                Text(chapter?.title ?? "").font(.caption)
                    .foregroundStyle(barSecondary).lineLimit(1)
            }
            Spacer()
            if let chapter, chapter.isImageChapter, !chapter.paragraphs.isEmpty {
                Button { showPageImage.toggle() } label: {
                    Image(systemName: showPageImage ? "text.alignleft" : "photo")
                }
                .accessibilityLabel(showPageImage ? "看文本" : "看页面图")
            }
            Button {
                if let chapter {
                    store.toggleBookmark(bookID: book.id, chapter: chapter,
                                         paragraphIndex: effectiveAnchor)
                }
            } label: {
                Image(systemName: store.hasBookmark(
                    bookID: book.id, chapterIndex: chapterIndex,
                    paragraphIndex: effectiveAnchor)
                    ? "bookmark.fill" : "bookmark")
            }
            .accessibilityLabel("书签")
            Button { showSearch = true } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("全文搜索")
            Button { showFullscreenListening = true } label: {
                Image(systemName: "headphones")
            }
            .accessibilityLabel("全屏听书")
            Button { showTTS = true } label: {
                Image(systemName: ttsPlayer.isActive ? "speaker.wave.2.fill" : "speaker.wave.2")
            }
            .accessibilityLabel("朗读")
        }
        .foregroundStyle(displaySettings.effectiveText)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(displaySettings.effectiveBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(barDivider).frame(height: 0.5)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("\(chapterIndex + 1)").font(.caption).monospacedDigit()
                    .foregroundStyle(barSecondary)
                Slider(value: $sliderValue, in: 0...1) { editing in
                    if !editing, chapters.count > 1 {
                        goChapter(Int((sliderValue * Double(chapters.count - 1)).rounded()))
                    }
                }
                .tint(displaySettings.effectiveText)
                Text("\(chapters.count)").font(.caption).monospacedDigit()
                    .foregroundStyle(barSecondary)
                // 底部菜单百分比常显，与页脚进度样式解耦
                // （第十三波 D-52：页脚关时样式开关不摆死开关）
                Text(progressPercentText)
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(barSecondary)
            }
            HStack {
                // D-93/D-99 底栏：目录/睡眠/布局/多音字
                // （与布局重复）。睡眠直达定时关闭设置，
                // 布局进 Aa 面板「页面」区，面板内可切
                // 常规/主题等分区；翻章走滑杆/点按/滑动，
                // 朗读走悬浮球与顶栏，不丢功能
                barButton(ReaderBottomBarAction.toc.rawValue,
                          icon: ReaderBottomBarAction.toc.icon) {
                    showTOC = true
                }
                Spacer()
                barButton(ReaderBottomBarAction.sleep.rawValue,
                          icon: ReaderBottomBarAction.sleep.icon) {
                    showSleepTimer = true
                }
                .accessibilityLabel("睡眠定时关闭")
                Spacer()
                barButton(ReaderBottomBarAction.layout.rawValue,
                          icon: ReaderBottomBarAction.layout.icon) {
                    openAaPanel(tab: .page)
                }
                .accessibilityLabel("布局设置")
                Spacer()
                barButton(
                    ReaderBottomBarAction.polyphone.rawValue,
                    icon: ReaderBottomBarAction.polyphone.icon) {
                    pronunciationManagerState.reset()
                    showPronunciationManager = true
                }
                .accessibilityLabel("多音字管理")
            }
        }
        .foregroundStyle(displaySettings.effectiveText)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(displaySettings.effectiveBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(barDivider).frame(height: 0.5)
        }
    }

    private func barButton(_ title: String, icon: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption2)
            }
        }
    }

    // MARK: - Aa 悬浮面板（D-38）

    /// 面板高：打开统一紧凑高 308（同睡眠，D-115），
    /// 拖拽临时上拉至屏高 85%，下甩收起
    private var aaPanelHeightResolved: CGFloat {
        ReaderLayoutPolicy.aaPanelHeight(stored: aaPanelHeight,
                                         viewHeight: viewHeight)
    }

    /// 底部悬浮卡片：主题配色底、圆角描边，内部 Aa 表单
    /// 自行滚动；卡片外正文可见，点按由捕获层吞掉只收起
    /// 面板不翻页（D-116）。面板内手势不触发翻页。
    private var aaPanel: some View {
        VStack(spacing: 0) {
            aaPanelHeader
            Divider().overlay(barDivider)
            AaView(book: book, initialTab: aaInitialTab,
                   palette: menuPalette,
                   draft: Binding(
                       get: { aaDraftState?.draft ?? settings },
                       set: { aaDraftState?.draft = $0 }),
                   original: aaDraftState?.original ?? settings,
                   perBookEnabled: aaEnabledDraft,
                   onTogglePerBook: { toggleAaPerBook($0) },
                   onSave: { saveAaPanel() },
                   onCancel: { closeAaPanel() })
                // 表单行/文字按面板底色明暗取色（D-41）：自动夜间
                // 纯黑面板配深色表单，浅主题配浅色表单，不混搭
                .environment(\.colorScheme,
                             (displaySettings.theme.isDark
                              || (displaySettings.useCustomColors && colorScheme == .dark))
                                 ? .dark : .light)
        }
        .frame(height: aaPanelHeightResolved)
        .animation(nil, value: aaPanelHeightResolved)
        // 底色不透明、无阴影（D-78）：半透明 0.97 +
        // radius 18 阴影在 frame 高逐帧变化时合成残影，
        // D-77 只禁动画未去合成源；不透明+描边同系统 sheet
        .background(menuPalette.gradient)
        .clipShape(UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 20,
            bottomTrailingRadius: 20, topTrailingRadius: 20,
            style: .continuous))
        .overlay(UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 20,
            bottomTrailingRadius: 20, topTrailingRadius: 20,
            style: .continuous)
            .stroke(barDivider, lineWidth: 0.5))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var aaPanelHeader: some View {
        VStack(spacing: 6) {
            Capsule()
                .fill(barSecondary.opacity(0.5))
                .frame(width: 40, height: 5)
            HStack {
                Text("阅读设置").font(.subheadline.bold())
                Spacer()
                Button {
                    closeAaPanel()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(barSecondary)
                }
                .accessibilityLabel("关闭阅读设置")
            }
        }
        .foregroundStyle(displaySettings.effectiveText)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        // 拖拽条区域上下拖调高；拖到很低或快速下甩松手即收起
        .gesture(DragGesture(minimumDistance: 4,
                                 coordinateSpace: .global)
            .onChanged { value in
                if aaDragStartHeight == nil {
                    aaDragStartHeight = aaPanelHeightResolved
                }
                // 逐帧直达不动画（D-77）：高度带 spring 时
                // Form 行布局追赶帧高，拖拽中行重叠残影错位
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) {
                    aaPanelHeight = (aaDragStartHeight
                                     ?? aaPanelHeightResolved)
                        - value.translation.height
                }
            }
            .onEnded { value in
                aaDragStartHeight = nil
                if aaPanelHeight < 180 || value.predictedEndTranslation.height > 180 {
                    closeAaPanel()
                } else {
                    // 钳制回合法高同样不动画，与拖拽同口径
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        aaPanelHeight = aaPanelHeightResolved
                    }
                }
            })
    }

    private func openAaPanel(tab: AaView.AaTab = .general) {
        // 每次打开回统一紧凑高（D-115）：上拉展开
        // 只是临时，不记住上次拖高
        aaPanelHeight = 0
        aaInitialTab = tab
        aaDraftState = ReaderSettingsDraft(
            original: store.effectiveSettings(bookID: book.id))
        aaEnabledDraft = store.settingsResolver.isEnabled(bookID: book.id)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            showAa = true
        }
    }

    /// 保存生效（D-71）：先定独立开关口径再写草稿，
    /// 关独立时草稿已切回全局口径，不把本书设置写进全局
    private func saveAaPanel() {
        if let draft = aaDraftState?.savedSettings {
            store.settingsResolver.setEnabled(aaEnabledDraft,
                                             bookID: book.id)
            store.setSettings(draft, bookID: book.id)
        }
        aaDraftState = nil
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            showAa = false
        }
    }

    /// 取消/关闭（D-71）：丢弃草稿，正文恢复打开前原样
    private func closeAaPanel() {
        aaDraftState = nil
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            showAa = false
        }
    }

    private func toggleAaPerBook(_ enabled: Bool) {
        aaEnabledDraft = enabled
        let base = enabled
            ? (store.settingsResolver.perBook[book.id.uuidString]
               ?? store.settingsResolver.global)
            : store.settingsResolver.global
        aaDraftState?.draft = base
    }

    private var tocSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tocTab) {
                    Text("目录").tag(0)
                    Text("书签（\(store.bookmarks(for: book.id).count)）").tag(1)
                    Text("笔记（\(store.notes(for: book.id).count)）").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.vertical, 8)
                tocTabContent
            }
            .navigationTitle("目录（\(chapters.count) 章）")
            .navigationBarTitleDisplayMode(.inline)
        }
        .readerMenuSheet(menuPalette)
        .readerMenuDetents()
        .fileExporter(
            isPresented: $showNotesExporter,
            document: MarkdownFileDocument(text: NotesMarkdownExporter
                .markdown(bookTitle: book.title, author: book.author,
                          notes: store.notes(for: book.id))),
            contentType: UTType(filenameExtension: "md") ?? .plainText,
            defaultFilename: String(NotesMarkdownExporter
                .fileName(bookTitle: book.title).dropLast(3))) { result in
            if case .failure(let error) = result {
                notesExportError = "导出失败：\(error.localizedDescription)"
            }
        }
        .alert("笔记导出", isPresented: Binding(
            get: { notesExportError != nil },
            set: { if !$0 { notesExportError = nil } })) {
            Button("好", role: .cancel) { notesExportError = nil }
        } message: {
            Text(notesExportError ?? "")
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
        .alert("删除已下载章节？", isPresented: Binding(
            get: { pendingDeleteDownloadChapter != nil },
            set: { if !$0 {
                pendingDeleteDownloadChapter = nil
            } })) {
            Button("删除下载", role: .destructive) {
                if let index = pendingDeleteDownloadChapter {
                    downloads.delete(id:
                        ChapterDownloadRecord.makeID(
                            bookID: book.id,
                            chapterIndex: index))
                }
                pendingDeleteDownloadChapter = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteDownloadChapter = nil
            }
        } message: {
            Text("删除后该章音频释放占用，离线听需重新合成；与其它已下载章共用的句子音频保留。")
        }
        // 章节修正（D-132）：改名/合并/恢复确认/错误/拆分选段
        .alert("改章节名", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("章节名", text: $renameDraft)
            Button("保存") {
                if let index = renameTarget {
                    performChapterEdit(.rename(
                        index: index, title: renameDraft))
                }
                renameTarget = nil
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        } message: {
            Text("只改目录显示名，正文与原始分章不动，可恢复自动分章找回原名。")
        }
        .alert("与下一章合并？", isPresented: Binding(
            get: { mergeTarget != nil },
            set: { if !$0 { mergeTarget = nil } })) {
            Button("合并") {
                if let index = mergeTarget {
                    performChapterEdit(
                        .mergeWithNext(index: index))
                }
                mergeTarget = nil
            }
            Button("取消", role: .cancel) { mergeTarget = nil }
        } message: {
            Text(mergeConfirmMessage)
        }
        .alert("恢复自动分章？", isPresented: $showRestoreOverride) {
            Button("恢复", role: .destructive) {
                performChapterEdit(.restoreOriginal)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除全部人工修正（改名/拆分/合并），回到导入时的自动分章。阅读进度、书签、笔记按段落跟随；被修正波及章的已下载记录删除、需重下，听书历史句位置回章首。恢复后仍可撤销本次恢复。")
        }
        .alert("章节修正", isPresented: Binding(
            get: { chapterEditError != nil },
            set: { if !$0 { chapterEditError = nil } })) {
            Button("好", role: .cancel) {
                chapterEditError = nil
            }
        } message: {
            Text(chapterEditError ?? "")
        }
        .sheet(isPresented: Binding(
            get: { splitTarget != nil },
            set: { if !$0 { splitTarget = nil } })) {
            splitChapterSheet
        }
    }

    private var mergeConfirmMessage: String {
        guard let index = mergeTarget,
              chapters.indices.contains(index),
              chapters.indices.contains(index + 1)
        else { return "" }
        return "「\(chapters[index + 1].title)」并入「\(chapters[index].title)」：正文全保留，下一章标题从目录消失（可撤销/恢复找回）。"
            + "阅读进度、书签、笔记按段落跟随；这两章的已下载记录删除、需重下；听书历史若在这两章，句位置回合并章开头。正在朗读会停止。"
    }

    // MARK: - 章节目录人工修正（D-132）

    private var tocChapterEditBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Label("章节修正", systemImage: "list.bullet.indent")
                    .font(.subheadline.bold())
                Spacer()
                if hasUndoOverride {
                    Button("撤销上次修正") {
                        performChapterEdit(
                            .replace(undoOverrideSnapshot))
                    }
                    .font(.caption)
                }
                if overrideState.hasFile {
                    Button("恢复自动分章") {
                        showRestoreOverride = true
                    }
                    .font(.caption)
                }
            }
            Text(chapterEditBarSummary)
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chapterEditBarSummary: String {
        if overrideState.isInvalid {
            return "已有修正与当前原书对不上，已按自动分章显示；点「恢复自动分章」删除失效修正，或重新修正覆盖它。"
        }
        if overrideState.hasOverride {
            return "已人工修正（原始分章保留，可撤销或恢复自动分章）；点每章右侧 ⋯ 继续改名/拆分/合并。修正随备份一起导出。"
        }
        return "自动分章不对时，点每章右侧 ⋯ 改名、拆分或与下一章合并；修正重启保留、随备份导出，可恢复自动分章。"
    }

    @ViewBuilder
    private var splitChapterSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let index = splitTarget,
                   chapters.indices.contains(index) {
                    let chapter = chapters[index]
                    VStack(alignment: .leading, spacing: 8) {
                        Text("在所选段落之前拆出新章，前半保留「\(chapter.title)」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("新章名（空为「\(chapter.title)（续）」）",
                                  text: $splitTitleDraft)
                            .textFieldStyle(.roundedBorder)
                        Text("阅读进度、书签、笔记按段落跟随；本章已下载记录删除、需重下；听书历史若在本章，句位置回所在半章开头。正在朗读会停止。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if hasActiveDownloads {
                            Text("本书有章节正在下载/排队，先在目录取消下载再拆分。")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(16)
                    List {
                        ForEach(Array(chapter.paragraphs
                            .enumerated()), id: \.offset) { para, text in
                            Button {
                                splitParagraph = para
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(para + 1)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 36,
                                               alignment: .trailing)
                                    Text(display(text))
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(3)
                                        .frame(maxWidth: .infinity,
                                               alignment: .leading)
                                    if splitParagraph == para {
                                        Image(systemName:
                                            "scissors")
                                            .foregroundStyle(
                                                Color.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(para == 0)
                            .opacity(para == 0 ? 0.45 : 1)
                            .listRowBackground(
                                splitParagraph == para
                                    ? Color.accentColor
                                        .opacity(0.12)
                                    : Color.clear)
                        }
                    }
                }
            }
            .navigationTitle("拆分章节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { splitTarget = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("拆分") {
                        if let index = splitTarget,
                           let para = splitParagraph {
                            performChapterEdit(.split(
                                index: index,
                                atParagraph: para,
                                newTitle: splitTitleDraft))
                        }
                        splitTarget = nil
                    }
                    .disabled(splitParagraph == nil
                              || splitParagraph == 0
                              || hasActiveDownloads)
                }
            }
        }
        .readerMenuSheet(menuPalette)
        .presentationDetents([.medium, .large])
    }

    private var hasActiveDownloads: Bool {
        downloads.records.values.contains {
            $0.bookID == book.id
                && ($0.state == .queued
                    || $0.state == .downloading)
        }
    }

    /// 执行目录修正并把阅读页切到修正后形态：当前
    /// 位置按段跟随，预加载/搜索/卷页缓存作废重建；
    /// 结构修正先停本页朗读（旧句坐标不再成立）。
    private func performChapterEdit(
        _ operation: ChapterEditOperation) {
        if operation.isStructural {
            if hasActiveDownloads {
                chapterEditError = LibraryStore
                    .ChapterEditError.downloadsActive
                    .errorDescription
                return
            }
            // 本书朗读中（含首页起播、续章闭包持旧章节
            // 坐标）先停，防播完按旧下标续章/记历史
            if listeningChapterIndex != nil
                || (ttsPlayer.isActive
                    && ttsPlayer.currentBookID == book.id) {
                stopPlayback()
            }
            pendingResumeSentence = nil
        }
        do {
            let outcome = try store.applyChapterEdit(
                bookID: book.id, operation: operation,
                currentChapter: chapterIndex,
                currentParagraph: effectiveAnchor,
                currentChunk: curlAnchorChunk)
            undoOverrideSnapshot = outcome.previousOverride
            hasUndoOverride = true
            overrideState = outcome.state
            chapters = outcome.chapters
            searchHits = []
            searchHighlightTerms = []
            for task in preloadTasks.values { task.cancel() }
            preloadTasks = [:]
            preloadInFlight = []
            preloadTokens = [:]
            preloadedPlans = [:]
            curlChapterCache = [:]
            curlPages = []
            visibleParagraphs = []
            selectionToolbar = nil
            pendingAnchor = outcome.paragraphIndex
            pendingCurlPara = outcome.paragraphIndex
            pendingCurlChunk = outcome.paragraphChunk
            if outcome.chapterIndex != chapterIndex {
                // chapterIndex 变更消费 pending 锚点并
                // 落盘位置（onChange 统一处理）
                chapterIndex = outcome.chapterIndex
            } else {
                anchorParagraph = outcome.paragraphIndex
                curlAnchorPara = outcome.paragraphIndex
                curlAnchorChunk = outcome.paragraphChunk
                pendingAnchor = nil
                pendingCurlPara = nil
                pendingCurlChunk = nil
                saveReadingPosition()
            }
            sliderValue = chapters.count > 1
                ? Double(outcome.chapterIndex)
                    / Double(chapters.count - 1) : 0
            refreshCurlPages()
            updateCharacterStats()
        } catch {
            chapterEditError = error.localizedDescription
        }
    }

    // MARK: - 整章预下载（D-131）

    /// 当前音色/引擎/读音指纹：目录行判「音色已变」
    private var currentDownloadFingerprint: String {
        AzureTTSPlayer.synthesisContextFingerprint(
            settings: store.ttsSettings,
            nrsConfig: store.selectedNRSConfig,
            pronunciation: TextRuleEngine
                .applicablePronunciations(
                    store.pronunciationRules, bookID: book.id))
    }

    private var tocDownloadBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Label("听书下载", systemImage: "arrow.down.circle")
                    .font(.subheadline.bold())
                Spacer()
                if downloads.records.values.contains(where: {
                    $0.bookID == book.id
                        && ($0.state == .queued
                            || $0.state == .downloading)
                }) {
                    Button("取消本书下载") {
                        downloads.cancelBook(bookID: book.id)
                    }
                    .font(.caption)
                }
            }
            HStack(spacing: 8) {
                downloadCountButton("下载本章", count: 1)
                downloadCountButton("本章起 5 章", count: 5)
                downloadCountButton("本章起 10 章", count: 10)
                if isPreparingDownloads {
                    ProgressView().controlSize(.small)
                }
            }
            Text(downloadBarSummary)
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var downloadBarSummary: String {
        if store.ttsSettings.engine == .offline {
            return ChapterDownloadPolicy.offlineMessage
        }
        let downloaded = downloads
            .downloadedChapterCount(bookID: book.id)
        let bytes = downloads.bytesByBook[book.id] ?? 0
        var parts = ["本书已下载 \(downloaded) 章 · 占用 "
            + ByteCountFormatter.string(
                fromByteCount: bytes, countStyle: .file)]
        if store.ttsSettings.wifiOnlySynthesis {
            parts.append("仅 WiFi 合成已开，非 WiFi 时下载等待 WiFi")
        }
        parts.append("下载音频豁免缓存保留/容量/清除，删除下载才释放")
        return parts.joined(separator: "；")
    }

    private func downloadCountButton(_ title: String,
                                     count: Int) -> some View {
        Button(title) {
            Task {
                downloadMessage = await prepareDownloads(
                    from: chapterIndex, count: count)
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .disabled(isPreparingDownloads
                  || store.ttsSettings.engine == .offline
                  || chapters.isEmpty)
    }

    @ViewBuilder
    private func tocChapterRow(_ item: Chapter,
                               volume: String? = nil)
        -> some View {
        let status = downloads.status(
            bookID: book.id, chapterIndex: item.index,
            currentFingerprint: currentDownloadFingerprint)
        HStack(spacing: 8) {
            Button {
                goChapter(item.index)
                showTOC = false
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(tocTitleText(item, volume: volume))
                            .lineLimit(1)
                            .foregroundStyle(
                                item.index == chapterIndex
                                    ? Color.accentColor : .primary)
                        if item.index == chapterIndex {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                                .font(.caption)
                        }
                    }
                    if status != .notDownloaded {
                        Text(status.label)
                            .font(.caption2)
                            .foregroundStyle(
                                downloadStatusColor(status))
                            .lineLimit(1)
                    }
                    if case .failed(let message, _, _) = status {
                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                    if case .downloading(let done, let total, _)
                        = status {
                        ProgressView(
                            value: ChapterDownloadPolicy
                                .progressFraction(
                                    done: done, total: total))
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            chapterEditMenu(item)
            downloadRowButton(item: item, status: status)
        }
        .swipeActions(edge: .trailing) {
            if status.isActive {
                Button("取消下载", role: .destructive) {
                    downloads.cancel(id:
                        ChapterDownloadRecord.makeID(
                            bookID: book.id,
                            chapterIndex: item.index))
                }
            } else {
                if case .failed = status {
                    Button("继续下载") {
                        Task {
                            downloadMessage =
                                await prepareDownloads(
                                    from: item.index, count: 1)
                        }
                    }
                } else if status == .notDownloaded {
                    Button("下载本章") {
                        Task {
                            downloadMessage =
                                await prepareDownloads(
                                    from: item.index, count: 1)
                        }
                    }
                }
                if downloads.record(bookID: book.id,
                                    chapterIndex: item.index)
                    != nil {
                    Button("删除下载", role: .destructive) {
                        pendingDeleteDownloadChapter = item.index
                    }
                }
            }
        }
    }

    /// 每章修正入口（D-132）：改名 / 拆分 / 与下一章
    /// 合并。图片章页面图无法拆分拼接、末章无下一章，
    /// 对应项禁用并在标题里说明，不静默消失。
    @ViewBuilder
    private func chapterEditMenu(_ item: Chapter) -> some View {
        let isImage = !item.imageNames.isEmpty
        let nextIsImage = chapters.indices
            .contains(item.index + 1)
            && !chapters[item.index + 1].imageNames.isEmpty
        Menu {
            Button {
                renameDraft = item.title
                renameTarget = item.index
            } label: {
                Label("改章节名", systemImage: "pencil")
            }
            Button {
                splitParagraph = nil
                splitTitleDraft = ""
                splitTarget = item.index
            } label: {
                Label(isImage ? "拆分章节（图片章不支持）"
                              : "拆分章节",
                      systemImage: "scissors")
            }
            .disabled(isImage || item.paragraphs.count < 2)
            Button {
                mergeTarget = item.index
            } label: {
                Label(isImage || nextIsImage
                        ? "与下一章合并（图片章不支持）"
                        : "与下一章合并",
                      systemImage: "arrow.triangle.merge")
            }
            .disabled(isImage || nextIsImage
                      || item.index >= chapters.count - 1)
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
        }
        .accessibilityLabel("章节修正")
    }

    private func downloadStatusColor(
        _ status: ChapterDownloadStatus) -> Color {
        switch status {
        case .downloaded(_, let stale):
            return stale ? .orange : .green
        case .failed: return .red
        case .downloading, .queued: return .accentColor
        default: return .secondary
        }
    }

    @ViewBuilder
    private func downloadRowButton(
        item: Chapter,
        status: ChapterDownloadStatus) -> some View {
        switch status {
        case .notDownloaded:
            Button {
                Task {
                    downloadMessage = await prepareDownloads(
                        from: item.index, count: 1)
                }
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下载本章")
            .disabled(store.ttsSettings.engine == .offline)
        case .queued, .downloading:
            Button {
                downloads.cancel(id:
                    ChapterDownloadRecord.makeID(
                        bookID: book.id,
                        chapterIndex: item.index))
            } label: {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消下载")
        case .downloaded(_, let stale):
            Button {
                if stale {
                    Task {
                        downloadMessage =
                            await prepareDownloads(
                                from: item.index, count: 1)
                    }
                } else {
                    pendingDeleteDownloadChapter = item.index
                }
            } label: {
                Image(systemName: stale
                      ? "exclamationmark.circle.fill"
                      : "checkmark.circle.fill")
                    .foregroundStyle(stale ? .orange : .green)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(stale
                                ? "按当前音色重新下载"
                                : "已下载，删除下载")
        case .failed:
            Button {
                Task {
                    downloadMessage = await prepareDownloads(
                        from: item.index, count: 1)
                }
            } label: {
                Image(systemName: "arrow.clockwise.circle")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("继续下载")
        case .deleting:
            ProgressView().controlSize(.small)
        }
    }

    /// 构造所选章节句计划并入队（与 playChapter 同
    /// 口径：正文替换/按段跳过/过滤/韵律/对话标记）。
    /// 返回整批未入队原因文案，入队成功返回 nil。
    private func prepareDownloads(from start: Int,
                                  count: Int) async -> String? {
        let indices = ChapterDownloadPolicy.chapterIndices(
            start: start, count: count,
            totalChapters: chapters.count)
        guard !indices.isEmpty else {
            return "没有可下载的章节"
        }
        guard !isPreparingDownloads else {
            return "正在准备下载，请稍候"
        }
        isPreparingDownloads = true
        defer { isPreparingDownloads = false }
        downloads.wifiOnlyOverride =
            store.ttsSettings.wifiOnlySynthesis
        let settingsSnapshot = store.ttsSettings
        let rulesSnapshot = store.filterRules
        let prepared = indices.map { index in
            (index: index, title: chapters[index].title,
             chapter: replacedChapter(chapters[index]),
             skipped: skipInfo(chapters[index]).skip)
        }
        let plans = await Task.detached(priority: .utility) {
            prepared.map { entry in
                ChapterSentencePlanner.plan(
                    chapter: entry.chapter,
                    settings: settingsSnapshot,
                    rules: rulesSnapshot,
                    skippedParagraphs: entry.skipped)
            }
        }.value
        let requests = zip(prepared, plans).map { entry, plan in
            ChapterDownloadRequest(
                bookID: book.id, bookTitle: book.title,
                chapterIndex: entry.index,
                chapterTitle: entry.title,
                sentences: plan.sentences,
                dialogueFlags: plan.dialogueFlags)
        }
        return downloads.enqueue(
            requests: requests, settings: settingsSnapshot,
            nrsConfig: store.selectedNRSConfig,
            pronunciation: TextRuleEngine
                .applicablePronunciations(
                    store.pronunciationRules, bookID: book.id))
    }

    /// 目录分卷分组（D-135）：无卷书只有一个无标题
    /// 组平铺，与旧目录一致；搜索在原分组内过滤，
    /// 跨卷结果保留卷头
    private var tocGroups: [ChapterVolumeGroup] {
        ChapterVolumeGrouping.filteredGroups(
            groups: ChapterVolumeGrouping.groups(
                chapters: chapters),
            chapters: chapters,
            displayTitles: chapters.map { display($0.title) },
            query: tocSearchQuery)
    }

    private var tocFilteredCount: Int {
        tocGroups.reduce(0) { $0 + $1.chapters.count }
    }

    /// 卷是否展开：搜索中全展开（跨卷结果都要看得
    /// 见）；未手动操作过默认只展开当前章所在卷
    private func tocGroupExpanded(
        _ group: ChapterVolumeGroup) -> Bool {
        if ChapterTitleSearch.isActive(tocSearchQuery) {
            return true
        }
        if let expanded = tocExpandedGroupIDs {
            return expanded.contains(group.id)
        }
        return group.contains(chapterIndex: chapterIndex)
    }

    private func toggleTOCGroup(_ group: ChapterVolumeGroup) {
        var expanded = tocExpandedGroupIDs ?? Set(
            tocGroups.filter {
                $0.contains(chapterIndex: chapterIndex)
            }.map(\.id))
        if expanded.contains(group.id) {
            expanded.remove(group.id)
        } else {
            expanded.insert(group.id)
        }
        tocExpandedGroupIDs = expanded
    }

    private var tocSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索章节标题或章号", text: $tocSearchQuery)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if ChapterTitleSearch.isActive(tocSearchQuery) {
                Text("找到 \(tocFilteredCount) 章")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                Button {
                    tocSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(menuPalette.chip,
                    in: RoundedRectangle(cornerRadius: 9))
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// 目录行标题：组内只显示章名（卷名在卷头），
    /// 搜索中命中片段高亮（D-135）
    private func tocTitleText(_ item: Chapter,
                              volume: String? = nil)
        -> AttributedString {
        let title = display(ChapterVolumeGrouping.ownTitle(
            item.title, volume: volume))
        var attributed = AttributedString(title)
        guard ChapterTitleSearch.isActive(tocSearchQuery)
        else { return attributed }
        for match in ChapterTitleSearch.matchRanges(
            in: title, query: tocSearchQuery) {
            let lower = attributed.index(
                attributed.startIndex,
                offsetByCharacters: match.offset)
            let upper = attributed.index(
                lower, offsetByCharacters: match.length)
            attributed[lower..<upper].foregroundColor =
                Color.accentColor
            attributed[lower..<upper].backgroundColor =
                Color.accentColor.opacity(0.18)
        }
        return attributed
    }

    /// 分卷目录列表（D-135）：卷头点按展开/收起，
    /// 当前卷默认展开、无卷组平铺；行仍是原目录行
    /// （下载/修正入口都在），点行跳章关目录。
    /// D-152：进目录自动滚到当前章行（居中），
    /// 划走后右下浮「回到当前章」一键滚回目录行，
    /// 只滚目录不跳正文
    private var tocGroupedList: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(tocGroups) { group in
                    Section {
                        if group.title == nil
                            || tocGroupExpanded(group) {
                            ForEach(group.chapters) { item in
                                tocChapterRow(item,
                                              volume: group.title)
                                    .id(TOCLocatePolicy.rowID(
                                        chapterIndex: item.index))
                                    .onAppear {
                                        if item.index
                                            == chapterIndex {
                                            tocCurrentRowVisible
                                                = true
                                        }
                                    }
                                    .onDisappear {
                                        if item.index
                                            == chapterIndex {
                                            tocCurrentRowVisible
                                                = false
                                        }
                                    }
                            }
                        }
                    } header: {
                        if let volume = group.title {
                            tocGroupHeader(group, volume: volume)
                        }
                    }
                    .readerMenuRow(menuPalette)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if TOCLocatePolicy.shouldShowReturnButton(
                    currentRowVisible: tocCurrentRowVisible,
                    searching: ChapterTitleSearch
                        .isActive(tocSearchQuery)) {
                    Button {
                        // 当前卷被手动收起时先展开，
                        // 令牌滚动在下一 runloop 执行，
                        // 等行进层级再滚（D-152）
                        tocExpandedGroupIDs = TOCLocatePolicy
                            .expandedGroupIDsForLocate(
                                groups: tocGroups,
                                chapterIndex: chapterIndex,
                                expanded: tocExpandedGroupIDs)
                        tocLocateToken += 1
                    } label: {
                        Label("回到当前章",
                              systemImage: "scope")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.accentColor,
                                        in: Capsule())
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.25),
                                    radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(16)
                    .accessibilityLabel("回到当前章目录行")
                }
            }
            .onAppear {
                // 进目录/切回目录页签/清搜索回完整
                // 目录：无动画直达当前章行居中。
                // 搜索中不定位（进搜索会重建列表，
                // 不把搜索结果拽到当前章行）
                guard !ChapterTitleSearch
                    .isActive(tocSearchQuery) else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo(
                        TOCLocatePolicy.rowID(
                            chapterIndex: chapterIndex),
                        anchor: .center)
                }
            }
            .onChange(of: tocLocateToken) { _, _ in
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(
                            TOCLocatePolicy.rowID(
                                chapterIndex: chapterIndex),
                            anchor: .center)
                    }
                }
            }
        }
    }

    private func tocGroupHeader(_ group: ChapterVolumeGroup,
                                volume: String) -> some View {
        let searching = ChapterTitleSearch
            .isActive(tocSearchQuery)
        return Button {
            if !searching { toggleTOCGroup(group) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: tocGroupExpanded(group)
                      ? "chevron.down" : "chevron.right")
                    .font(.caption.bold())
                Text(display(volume))
                    .font(.subheadline.bold())
                    .lineLimit(1)
                if group.contains(chapterIndex: chapterIndex) {
                    Text("当前卷")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Text("\(group.chapters.count) 章")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityLabel(
            "\(volume)，\(group.chapters.count) 章，"
            + (tocGroupExpanded(group) ? "已展开" : "已收起"))
    }

    @ViewBuilder
    private var tocTabContent: some View {
        if tocTab == 0 {
            VStack(spacing: 0) {
                tocSearchBar
                if ChapterTitleSearch.isActive(tocSearchQuery) {
                    // 搜索中隐藏修正/下载整栏：整栏动作按
                    // 当前章起算，过滤列表里易误读；每行
                    // 的修正/下载入口仍在
                    if tocFilteredCount == 0 {
                        ContentUnavailableView(
                            "没有匹配的章节",
                            systemImage: "text.magnifyingglass",
                            description: Text(
                                "换个关键词，或点搜索框右侧 × 看完整目录。"))
                            .frame(maxHeight: .infinity)
                    } else {
                        tocGroupedList
                    }
                } else {
                    tocChapterEditBar
                    tocDownloadBar
                    tocGroupedList
                }
            }
        } else if tocTab == 2 {
            notesList
        } else if store.bookmarks(for: book.id).isEmpty {
            ContentUnavailableView(
                "暂无书签", systemImage: "bookmark",
                description: Text("阅读时点顶栏书签图标，在当前段落加书签。"))
                .frame(maxHeight: .infinity)
        } else {
            List {
                ForEach(store.bookmarks(for: book.id)) { bookmark in
                    Button {
                        jumpTo(chapter: bookmark.chapterIndex,
                               paragraph: bookmark.paragraphIndex)
                        showTOC = false
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(display(bookmark.chapterTitle))
                                .font(.subheadline).lineLimit(1)
                                .foregroundStyle(.primary)
                            Text(display(bookmark.excerpt))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                            Text(bookmark.createdAt.formatted(
                                date: .abbreviated, time: .shortened))
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                .onDelete { offsets in
                    let list = store.bookmarks(for: book.id)
                    for offset in offsets {
                        store.deleteBookmark(id: list[offset].id)
                    }
                }
                .readerMenuRow(menuPalette)
            }
        }
    }

    private var searchSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索本书全文", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(menuPalette.chip,
                                    in: RoundedRectangle(
                                        cornerRadius: 9))
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                    if isSearching {
                        ProgressView().controlSize(.small)
                    }
                    Button("搜索") { runSearch() }
                        .disabled(searchQuery.trimmingCharacters(
                            in: .whitespaces).isEmpty)
                }
                .padding(12)
                if isSearching, searchHits.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索全书…")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searchHits.isEmpty {
                    ContentUnavailableView(
                        "全文搜索", systemImage: "text.magnifyingglass",
                        description: Text("输入关键词搜索全部章节，点结果跳到对应段落。"))
                        .frame(maxHeight: .infinity)
                } else {
                    List(searchHits) { hit in
                        Button {
                            searchHighlightTerms = BookSearch
                                .queryVariants(searchUsedQuery)
                            jumpTo(chapter: hit.chapterIndex,
                                   paragraph: hit.paragraphIndex)
                            showSearch = false
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                // 命中摘录/章名已是显示形态（D-52
                                // 按显示文本搜索），不再二次转换
                                Text(hit.chapterTitle)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(hit.excerpt)
                                    .font(.subheadline).foregroundStyle(.primary)
                                    .lineLimit(3)
                            }
                        }
                        .readerMenuRow(menuPalette)
                    }
                    if searchHits.count >= BookSearch.defaultLimit {
                        Text("只显示前 \(BookSearch.defaultLimit) 条，请缩小关键词。")
                            .font(.caption2).foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    }
                }
            }
            .navigationTitle("全文搜索")
            .navigationBarTitleDisplayMode(.inline)
        }
        .readerMenuSheet(menuPalette)
        .presentationDetents([.medium, .large])
    }

    private func runSearch() {
        // 后台搜索（第十四波 D-53）：大书全章扫描不卡 UI；
        // 新搜索取消旧任务，旧结果不回填。按当前显示形态
        // 搜索（繁体开时搜繁体文本），简繁变体都认（D-52）
        searchTask?.cancel()
        searchWorkTask?.cancel()
        let snapshot = chapters
        let query = searchQuery
        searchUsedQuery = query
        let traditional = settings.traditional
        isSearching = true
        let work = Task.detached(priority: .userInitiated) {
            BookSearch.search(
                chapters: snapshot, query: query,
                traditional: traditional,
                shouldContinue: { !Task.isCancelled })
        }
        searchWorkTask = work
        searchTask = Task {
            let hits = await work.value
            guard !Task.isCancelled else { return }
            searchHits = hits
            isSearching = false
        }
    }

    /// 跳章跳段（D-103）：同章同步卷页锚点（旧版只写
    /// anchorParagraph，卷页当前页不走，点搜索结果
    /// 不定位）；跨章 pending 三件套在 chapterIndex
    /// 变更时消费。滚动模式另发定位请求令牌。
    private func jumpTo(chapter targetChapter: Int, paragraph: Int) {
        guard chapters.indices.contains(targetChapter) else { return }
        let clamped = ReadingPositionPolicy.clampedParagraph(
            saved: paragraph,
            paragraphCount: chapters[targetChapter].paragraphs.count)
        let plan = ReaderJumpPlan.make(
            currentChapter: chapterIndex,
            targetChapter: targetChapter, paragraph: clamped)
        if let anchor = plan.anchorParagraph {
            anchorParagraph = anchor
        }
        if let para = plan.curlAnchorPara { curlAnchorPara = para }
        if let chunk = plan.curlAnchorChunk {
            curlAnchorChunk = chunk
        }
        pendingAnchor = plan.pendingAnchor
        pendingCurlPara = plan.pendingCurlPara
        pendingCurlChunk = plan.pendingCurlChunk
        scrollRequestPara = clamped
        scrollRequestToken += 1
        if targetChapter != chapterIndex {
            chapterIndex = targetChapter
        }
    }

    // MARK: - 内嵌图（第九波 D-46）

    private func inlineImages(_ chapter: Chapter,
                              before paragraphIndex: Int) -> [InlineImage] {
        chapter.inlineImages.filter { $0.paragraphIndex == paragraphIndex }
    }

    private func inlineImageURL(_ image: InlineImage) -> URL {
        store.bookDir(book).appendingPathComponent("images")
            .appendingPathComponent(
                LibraryStore.safeBasename(image.fileName) ?? "invalid-image")
    }

    @ViewBuilder
    private func inlineImageView(_ image: InlineImage,
                                 maxHeight: CGFloat? = nil) -> some View {
        // 预加载过的内嵌图直接用（D-52/D-69），未预热限尺寸
        // 解码不全量载入（大图同步全解码卡翻页/高亮刷新）
        if let uiImage = preloadedImages[image.fileName]
            ?? LibraryStore.downsampledImage(
                at: inlineImageURL(image), maxDimension: 1200) {
            Image(uiImage: uiImage)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: maxHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .onTapGesture { zoomImageName = image.fileName }
                .accessibilityLabel("内嵌图片，点按放大")
        }
    }

    private func zoomSheet(fileName: String) -> some View {
        // 文件名过 safeBasename（D-54 审计：旧实现直拼，
        // 含 ../ 的内嵌图名可读到书目录外图片）
        ZoomableImageView(url: store.bookDir(book)
            .appendingPathComponent("images")
            .appendingPathComponent(
                LibraryStore.safeBasename(fileName) ?? "invalid-image"))
    }

    // MARK: - 阅读统计（第九波 D-46）

    private func flushReadingSeconds() {
        guard pendingReadingSeconds > 0 else { return }
        store.addReadingSeconds(bookID: book.id, seconds: pendingReadingSeconds)
        pendingReadingSeconds = 0
    }

    private func updateCharacterStats() {
        guard !chapters.isEmpty else { return }
        var total = 0
        var read = 0
        for chapter in chapters {
            let chars = chapter.paragraphs.reduce(0) { $0 + $1.count }
            total += chars
            if chapter.index < chapterIndex {
                read += chars
            } else if chapter.index == chapterIndex {
                read += chapter.paragraphs.prefix(effectiveAnchor)
                    .reduce(0) { $0 + $1.count }
            }
        }
        store.updateCharacterStats(bookID: book.id, total: total, read: read)
    }

    // MARK: - 动作

    /// 单点入口：即时执行翻页/菜单，无消歧延迟
    /// （D-54 更正：双击收藏去掉后单点恢复即时）。
    private func handleTap(x: CGFloat) {
        readingAccumulator.interact(at: Date())
        performTap(x: x)
    }

    private func performTap(x: CGFloat) {
        let zone = viewWidth * CGFloat(settings.tapZoneRatio)
        // Aa 面板打开时（D-116，取代 D-38 面板外左右
        // 翻页）：面板外点按只收起面板，该次点击不翻页
        // 不触发正文，与目录/睡眠/多音字 sheet 点外
        // 收起统一；捕获层已吞点击，此处同口径兜底
        if ReaderLayoutPolicy.bottomMenuOutsideTap(
            menuOpen: showAa) == .dismissOnly {
            closeAaPanel()
            return
        }
        // 选字工具条打开时正文点按只取消选区（D-153
        // 兜底：捕获洞内点选区文字走此路），不翻页
        // 不显隐菜单，与 Aa 点外收起同口径
        if ReaderLayoutPolicy.bottomMenuOutsideTap(
            menuOpen: selectionToolbar != nil) == .dismissOnly {
            dismissSelectionToolbar()
            return
        }
        guard settings.pageTurnMode == .tapStep else {
            withAnimation(.easeInOut(duration: 0.2)) { showBars.toggle() }
            return
        }
        // 点按动作自定义（第十一波）：默认左上页/中菜单/右下页
        let action = x < zone ? settings.leftTapAction
            : (x > viewWidth - zone ? settings.rightTapAction
               : settings.centerTapAction)
        switch action {
        case .previousPage: pageStep(-1)
        case .nextPage: pageStep(1)
        case .toggleBars:
            withAnimation(.easeInOut(duration: 0.2)) { showBars.toggle() }
        case .none: break
        }
    }

    private func handleSwipe(translation: CGSize) {
        readingAccumulator.interact(at: Date())
        guard settings.pageTurnMode == .swipeChapter else { return }
        guard abs(translation.width) > 70,
              abs(translation.width) > abs(translation.height) * 1.5 else { return }
        let direction = translation.width < 0 ? 1 : -1
        turnPage(direction: direction) { goChapter(chapterIndex + direction) }
    }

    /// 翻页：段落步进约一屏（8 段）；到界换章
    private func pageStep(_ direction: Int) {
        if useCurl {
            let target = currentCurlPage + direction
            guard curlPages.indices.contains(target) else {
                goChapter(chapterIndex + direction); return
            }
            let page = curlPages[target]
            if page.chapterIndex != chapterIndex {
                pendingAnchor = max(page.firstParagraph, 0)
                chapterIndex = page.chapterIndex
            } else {
                anchorParagraph = max(page.firstParagraph, 0)
            }
            return
        }
        turnPage(direction: direction) {
            guard let chapter, !chapter.paragraphs.isEmpty, !showPageImage else {
                goChapter(chapterIndex + direction)
                return
            }
            let step = 8
            let target = anchorParagraph + direction * step
            if target < 0 {
                goChapter(chapterIndex - 1)
            } else if target >= chapter.paragraphs.count {
                goChapter(chapterIndex + 1)
            } else {
                anchorParagraph = target
            }
        }
    }

    private func goChapter(_ index: Int) {
        guard chapters.indices.contains(index) else { return }
        pendingResumeSentence = nil
        chapterIndex = index
    }

    /// 朗读本章：标题+段落逐段过滤切句，逐句合成播放；
    /// 标题末句后用标题档停顿、每段末句后用段落档停顿（D-40 接线，
    /// 此前两档只进缓存键、逐句管线从未生效）
    /// 全屏听书当前段（D-100）：朗读章当前句所在段
    /// 全文 + 句级已读比例；未朗读/段不可得为空，
    /// 全屏页退化当前句显示
    private var listeningChapterTitle: String {
        if let listeningChapterIndex,
           chapters.indices.contains(listeningChapterIndex) {
            return chapters[listeningChapterIndex].title
        }
        return chapter?.title ?? ""
    }

    private var listeningParagraphIndex: Int? {
        let index = ttsPlayer.currentSentenceIndex
        guard currentPlanParagraphIndices.indices.contains(index)
        else { return nil }
        return currentPlanParagraphIndices[index]
    }

    private var listeningParagraphText: String {
        guard let listeningChapterIndex,
              chapters.indices.contains(listeningChapterIndex),
              let paragraph = listeningParagraphIndex,
              chapters[listeningChapterIndex].paragraphs.indices
                  .contains(paragraph)
        else { return "" }
        return chapters[listeningChapterIndex].paragraphs[paragraph]
    }

    private var listeningParagraphReadFraction: Double {
        ListeningControlPolicy.paragraphReadFraction(
            sentenceLengths: ttsPlayer.sentences.map(\.count),
            paragraphIndices: currentPlanParagraphIndices,
            currentIndex: ttsPlayer.currentSentenceIndex)
    }

    /// 全屏右上角定位当前朗读句（D-150）：旧实现
    /// 书本图标只 dismiss，落点是进全屏前的阅读
    /// 位置——滚动/点按模式本无朗读跟随、跨章续播
    /// 后阅读章更与朗读章不同，点完找不到当前句。
    /// 现按朗读章+实时段下标定位：跨章先切章
    /// （pending 锚点防 onChange 清零），锚点/卷页
    /// 锚点/滚动请求令牌一并写（D-103 同口径，
    /// 锚点同值也强制滚到该段）；当前句蓝底高亮
    /// 本就按句文本匹配渲染，落段即见。只定位
    /// 不重播：目标即朗读章当前段，翻页自动播放
    /// 的同段/同章守卫不触发重播，朗读不中断。
    private func locateCurrentSentence() {
        let planIndices = currentPlanParagraphIndices.isEmpty
            ? ttsPlayer.paragraphIndices
            : currentPlanParagraphIndices
        guard let target = FullscreenLocatePolicy.target(
            listeningChapter: listeningChapterIndex
                ?? (ttsPlayer.currentChapterIndex >= 0
                    ? ttsPlayer.currentChapterIndex : nil),
            paragraphIndices: planIndices,
            sentenceIndex: ttsPlayer.currentSentenceIndex),
            chapters.indices.contains(target.chapter)
        else { return }
        let para = ReadingPositionPolicy.clampedParagraph(
            saved: target.paragraph,
            paragraphCount: chapters[target.chapter]
                .paragraphs.count)
        if target.chapter != chapterIndex {
            pendingAnchor = para
            pendingCurlPara = para
            pendingCurlChunk = 0
            chapterIndex = target.chapter
        }
        anchorParagraph = para
        curlAnchorPara = para
        curlAnchorChunk = 0
        scrollRequestPara = para
        scrollRequestToken += 1
    }

    /// 停止后恢复起播（D-160）：待播句位优先，
    /// 无待播回落听书历史同书同章句位。悬浮球/
    /// 全屏/听书页三个闲置播放入口同口径，旧
    /// 实现各写 pending ?? 0，停止后恒回章首。
    private func playFromResumeSentence() {
        let sentence = ListeningPositionPolicy.resumeSentence(
            pending: pendingResumeSentence,
            history: store.listeningHistory,
            bookID: book.id, chapterIndex: chapterIndex)
        pendingResumeSentence = nil
        playChapter(fromSentence: sentence)
    }

    private func stopPlayback() {
        // 停止前捕获当前句作待播句位（D-160）：
        // stop() 清播放器句位，捕获必须在停之前；
        // 结构修正停播后调用方显式清待播，不受影响
        if let captured = ListeningPositionPolicy
            .capturedPendingOnStop(
                playerBookID: ttsPlayer.currentBookID,
                playerChapterIndex:
                    ttsPlayer.currentChapterIndex,
                playerSentenceIndex:
                    ttsPlayer.currentSentenceIndex,
                bookID: book.id,
                chapterIndex: chapterIndex) {
            pendingResumeSentence = captured
        }
        sleepChaptersRemaining = nil
        listeningChapterIndex = nil
        ttsPlayer.stopAndClearCallbacks()
    }

    /// 章节预加载触发（第十三波 D-52）：接近章末后台预热
    /// 下一章句计划+内嵌图，接近章首预热上一章；缓存只留
    /// 当前+相邻章。不预合成音频（提前缓存管那件事）。
    private func checkChapterPreload() {
        guard let chapter, !chapters.isEmpty else { return }
        preloadedPlans = ChapterPreloadPolicy.trimming(
            preloadedPlans, current: chapterIndex,
            chapterCount: chapters.count)
        // 内嵌图缓存随计划一并有界（当前章图保留）
        let keepImageNames = Set(preloadedPlans.values
            .flatMap(\.inlineImageFileNames))
            .union(chapter.inlineImages.map(\.fileName))
        if preloadedImages.count > keepImageNames.count {
            preloadedImages = preloadedImages.filter {
                keepImageNames.contains($0.key)
            }
        }
        let sentenceIndex = listeningChapterIndex == chapterIndex
            ? ttsPlayer.currentSentenceIndex : -1
        let sentenceCount = listeningChapterIndex == chapterIndex
            ? ttsPlayer.sentences.count : 0
        if ChapterPreloadPolicy.shouldPreloadNext(
            anchorParagraph: effectiveAnchor,
            paragraphCount: chapter.paragraphs.count,
            sentenceIndex: sentenceIndex,
            sentenceCount: sentenceCount) {
            preloadChapter(chapterIndex + 1)
        }
        if ChapterPreloadPolicy.shouldPreloadPrevious(
            anchorParagraph: effectiveAnchor) {
            preloadChapter(chapterIndex - 1)
        }
    }

    private func preloadChapter(_ index: Int) {
        guard chapters.indices.contains(index),
              !preloadInFlight.contains(index) else { return }
        let target = replacedChapter(chapters[index])
        let settingsSnapshot = store.ttsSettings
        let rulesSnapshot = store.filterRules
        let skippedSnapshot = skipInfo(chapters[index]).skip
        // 已有计划指纹仍匹配才跳过；设置/规则变了重新预热
        if let existing = preloadedPlans[index],
           existing.fingerprint == ChapterSentencePlanner.fingerprint(
               chapter: target, settings: settingsSnapshot,
               rules: rulesSnapshot,
               skippedParagraphs: skippedSnapshot) {
            return
        }
        let bookDir = store.bookDir(book)
        preloadInFlight.insert(index)
        let token = UUID()
        preloadTokens[index] = token
        preloadTasks[index] = Task { @MainActor in
            // 句计划构造放后台（过滤/韵律分段是纯计算），
            // 内嵌图只读数据预热、解码回主线程限尺寸
            let plan = await Task.detached(priority: .utility) {
                ChapterSentencePlanner.plan(
                    chapter: target, settings: settingsSnapshot,
                    rules: rulesSnapshot,
                    skippedParagraphs: skippedSnapshot)
            }.value
            // 令牌校验（D-54 审计）：取消后同章已重开
            // 新预加载时，旧任务不写计划、不删新记账
            guard !Task.isCancelled,
                  preloadTokens[index] == token else {
                if preloadTokens[index] == token {
                    preloadInFlight.remove(index)
                    preloadTasks[index] = nil
                    preloadTokens[index] = nil
                }
                return
            }
            // 切远了就不再留（有界：当前+相邻章）
            if ChapterPreloadPolicy.retainedIndices(
                current: chapterIndex,
                chapterCount: chapters.count).contains(index) {
                preloadedPlans[index] = plan
                for fileName in plan.inlineImageFileNames
                where preloadedImages[fileName] == nil {
                    let url = bookDir.appendingPathComponent("images")
                        .appendingPathComponent(
                            LibraryStore.safeBasename(fileName)
                                ?? "invalid-image")
                    if let image = LibraryStore.downsampledImage(
                        at: url, maxDimension: 1200) {
                        preloadedImages[fileName] = image
                    }
                }
                // 图片缓存同样有界：只留保留章的内嵌图
                let keepNames = Set(preloadedPlans.values
                    .flatMap(\.inlineImageFileNames))
                preloadedImages = preloadedImages.filter {
                    keepNames.contains($0.key)
                }
            }
            if preloadTokens[index] == token {
                preloadInFlight.remove(index)
                preloadTasks[index] = nil
                preloadTokens[index] = nil
            }
        }
    }

    /// remaining 为按章睡眠剩余章数（含本章）；手动开始朗读时
    /// 按设置初始化，自动续章时传入递减后的值（第十波 D-48）
    private func playChapter(remaining: Int?? = nil,
                             isAutoContinue: Bool = false,
                             fromSentence: Int = 0,
                             fromParagraph: Int? = nil,
                             selectedText: String? = nil) {
        guard let chapter, !chapter.paragraphs.isEmpty else { return }
        ballEverListened = true
        ballDismissed = false
        sleepChaptersRemaining = remaining
            ?? SleepChapterPolicy.initialRemaining(
                sleepChapters: store.ttsSettings.sleepChapters)
        // 句计划：预加载计划指纹匹配直接消费（切章不卡），
        // 否则现场构造（同一 ChapterSentencePlanner，D-52）
        let planChapter = replacedChapter(chapter)
        let skipped = skipInfo(chapter).skip
        let fingerprint = ChapterSentencePlanner.fingerprint(
            chapter: planChapter, settings: store.ttsSettings,
            rules: store.filterRules, skippedParagraphs: skipped)
        let plan: ChapterSentencePlan
        if let preloaded = preloadedPlans[chapterIndex],
           preloaded.fingerprint == fingerprint {
            plan = preloaded
        } else {
            plan = ChapterSentencePlanner.plan(
                chapter: planChapter, settings: store.ttsSettings,
                rules: store.filterRules,
                skippedParagraphs: skipped)
        }
        listeningChapterIndex = chapterIndex
        currentPlanParagraphIndices = plan.paragraphIndices
        // 翻页自动播放（D-79）/从此处朗读（D-109）：
        // 从目标段第一句开始，选字时取选中文本所在句，
        // 该段无句（跳过/空）取其后第一句
        let paragraphSentence = fromParagraph.flatMap { para in
            ReadFromHerePolicy.sentenceIndex(
                sentences: plan.sentences,
                paragraphIndices: plan.paragraphIndices,
                paragraph: para, selectedText: selectedText)
        }
        let startSentence = plan.sentences.isEmpty ? 0
            : min(max(paragraphSentence ?? fromSentence, 0),
                  plan.sentences.count - 1)
        // 听书进全屏（D-79）：手动开始朗读时进，
        // 自动续章不重复弹；朗读面板开着先关面板
        if store.ttsSettings.enterFullscreenOnPlay,
           !isAutoContinue, !showFullscreenListening {
            showTTS = false
            showFullscreenListening = true
        }
        ttsPlayer.play(sentences: plan.sentences, from: startSentence,
                       settings: store.ttsSettings,
                       title: book.title, chapterTitle: chapter.title,
                       pauseOverrides: plan.pauseOverrides,
                       dialogueFlags: plan.dialogueFlags,
                       nrsConfig: store.selectedNRSConfig,
                       pronunciationRules: TextRuleEngine
                           .applicablePronunciations(
                               store.pronunciationRules, bookID: book.id),
                       resetSleepTimer: !isAutoContinue,
                       isFinalSleepChapter:
                           sleepChaptersRemaining == 1,
                       bookID: book.id, chapterIndex: chapterIndex,
                       paragraphIndices: plan.paragraphIndices)
        // 跨章续读交 App 层协调器（D-159）
        continuousCoordinator.arm(
            bookID: book.id, chapterIndex: chapterIndex,
            sleepRemaining: sleepChaptersRemaining)
    }
}

extension HighlightColor {
    var uiColor: Color {
        switch self {
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .pink: return .pink
        }
    }
}

extension ReaderView {
    /// 从此处朗读（D-109）：段落长按从该段首句、
    /// 选字从选中文本所在句开始；卷页相邻章页先切到
    /// 该章再播，锚点落目标段。手动开始口径同悬浮球
    /// （睡眠按设置初始化、听书进全屏设置照常生效）。
    fileprivate func readFromHere(paragraphIndex: Int,
                                  chapter targetChapter: Int? = nil,
                                  selectedText: String? = nil) {
        if let targetChapter, targetChapter != chapterIndex,
           chapters.indices.contains(targetChapter) {
            pendingAnchor = paragraphIndex
            pendingCurlPara = paragraphIndex
            pendingCurlChunk = 0
            suppressPageAutoPlay = true
            chapterIndex = targetChapter
        }
        playChapter(fromParagraph: paragraphIndex,
                    selectedText: selectedText)
    }

    fileprivate var editingNoteChapterObject: Chapter? {
        if let editingNoteChapter,
           chapters.indices.contains(editingNoteChapter) {
            return chapters[editingNoteChapter]
        }
        return chapter
    }

    fileprivate var noteEditorSheet: some View {
        NavigationStack {
            Form {
                if let paragraph = editingNoteParagraph,
                   let chapter = editingNoteChapterObject,
                   chapter.paragraphs.indices.contains(paragraph) {
                    Section("原文") {
                        Text(display(chapter.paragraphs[paragraph]))
                            .font(.subheadline)
                    }
                    .readerMenuRow(menuPalette)
                }
                Section("划线颜色") {
                    HStack(spacing: 16) {
                        ForEach(HighlightColor.allCases) { color in
                            Button {
                                noteDraftColor = color
                            } label: {
                                Circle().fill(color.uiColor.opacity(0.55))
                                    .frame(width: 34, height: 34)
                                    .overlay(Circle().stroke(
                                        noteDraftColor == color
                                            ? Color.primary : .clear,
                                        lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(color.rawValue)色")
                        }
                    }
                }
                .readerMenuRow(menuPalette)
                Section("笔记") {
                    TextEditor(text: $noteDraftText)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 110)
                }
                .readerMenuRow(menuPalette)
            }
            .readerMenuList(menuPalette)
            .navigationTitle("划线笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingNoteParagraph = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let paragraph = editingNoteParagraph,
                           let chapter = editingNoteChapterObject {
                            store.upsertNote(
                                bookID: book.id, chapter: chapter,
                                paragraphIndex: paragraph,
                                color: noteDraftColor,
                                noteText: noteDraftText.trimmingCharacters(
                                    in: .whitespacesAndNewlines))
                        }
                        editingNoteParagraph = nil
                    }
                }
            }
        }
        .readerMenuSheet(menuPalette)
        .presentationDetents([.medium, .large])
    }

    /// 笔记列表（目录页签，第十波）：点跳原文、左滑删、长按编辑
    @ViewBuilder
    fileprivate var notesList: some View {
        if store.notes(for: book.id).isEmpty {
            ContentUnavailableView(
                "暂无笔记", systemImage: "highlighter",
                description: Text("长按选字可划线、收藏、写笔记。"))
                .frame(maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("共 \(store.notes(for: book.id).count) 条")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        showNotesExporter = true
                    } label: {
                        Label("导出 Markdown",
                              systemImage: "square.and.arrow.up")
                            .font(.caption)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            List {
                ForEach(store.notes(for: book.id)) { note in
                    Button {
                        jumpTo(chapter: note.chapterIndex,
                               paragraph: note.paragraphIndex)
                        showTOC = false
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            // 纯收藏星标无颜色条；收藏+划线
                            // 颜色条与星标并列（D-54）
                            if note.hasHighlight {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(note.color.uiColor
                                        .opacity(0.7))
                                    .frame(width: 4)
                            }
                            if note.isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.orange)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(display(note.chapterTitle))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(display(note.excerpt))
                                    .font(.subheadline).foregroundStyle(.primary)
                                    .lineLimit(2)
                                if !note.note.isEmpty {
                                    Text(note.note)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(3)
                                }
                                Text((note.isFavorite
                                      ? "收藏 · " : "")
                                     + note.updatedAt.formatted(
                                        date: .abbreviated,
                                        time: .shortened))
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .contextMenu {
                        Button {
                            noteDraftColor = note.color
                            noteDraftText = note.note
                            // 编辑需先跳到该章，编辑器按当前章段保存
                            jumpTo(chapter: note.chapterIndex,
                                   paragraph: note.paragraphIndex)
                            showTOC = false
                            editingNoteChapter = note.chapterIndex
                            editingNoteParagraph = note.paragraphIndex
                        } label: {
                            Label("编辑笔记", systemImage: "square.and.pencil")
                        }
                        Button(role: .destructive) {
                            store.deleteNote(id: note.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
                .onDelete { offsets in
                    let list = store.notes(for: book.id)
                    for offset in offsets {
                        store.deleteNote(id: list[offset].id)
                    }
                }
                .readerMenuRow(menuPalette)
            }
            }
        }
    }
}

/// Markdown 文本文件文档（第十四波 D-53 笔记导出）
struct MarkdownFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// 全书进度（D-65）：章进度 + 章内段进度合成，千章书
/// 前几章也不再长时间显示 0% 后跳 1%；百分比保留一位
/// 小数（>=10% 取整），纯逻辑可单测
enum ReaderProgress {
    static func fraction(chapterIndex: Int, chapterCount: Int,
                         anchor: Int, paragraphCount: Int) -> Double {
        guard chapterCount > 0 else { return 0 }
        let within = paragraphCount > 0
            ? min(max(Double(anchor) / Double(paragraphCount), 0), 1) : 0
        let raw = (Double(min(max(chapterIndex, 0), chapterCount - 1))
                   + within) / Double(chapterCount)
        return min(max(raw, 0), 1)
    }
    static func percentText(_ fraction: Double) -> String {
        let pct = min(max(fraction, 0), 1) * 100
        if pct >= 10 || pct == 0 {
            return "\(Int(pct.rounded()))%"
        }
        return String(format: "%.1f%%", pct)
    }
}

/// 仿真卷曲近似：绕页边缘 rotation3D + 阴影（非真纸张物理，D-31）
struct PageCurlModifier: ViewModifier {
    var angle: Double
    var anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0),
                              anchor: anchor, perspective: 0.4)
            .opacity(1) // 不透明（D-65）：半透明会透出旧页文字
    }
}


/// 内嵌图放大查看：双指缩放 + 拖动平移，双击复位。
private struct ZoomableImageView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            Group {
                if let uiImage = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: uiImage)
                        .resizable().scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                        .gesture(MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 5)
                            }
                            .onEnded { _ in lastScale = scale })
                        .simultaneousGesture(DragGesture()
                            .onChanged { value in
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height)
                            }
                            .onEnded { _ in lastOffset = offset })
                        .onTapGesture(count: 2) {
                            withAnimation {
                                scale = 1; lastScale = 1
                                offset = .zero; lastOffset = .zero
                            }
                        }
                } else {
                    ContentUnavailableView("图片文件缺失",
                                           systemImage: "photo")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

extension ReaderView {
    /// 选字菜单动作（D-72）：选中文本直达弹窗/词典
    fileprivate func handleSelectionAction(
        _ action: ParagraphSelectionAction, selected: String,
        paragraphIndex: Int, chapter selectionChapter: Int) {
        // 动作后收工具条+清选区（划线样式走 applyStyle
        // 单独保留口径，见工具条第二行）
        dismissSelectionToolbar()
        switch action {
        case .copy:
            UIPasteboard.general.string = selected
        case .search:
            searchQuery = selected
            showSearch = true
            runSearch()
        case .translate:
            translateText = selected
        case .ruleManager:
            ruleManagerState.reset()
            showRuleManager = true
        case .readFromHere:
            readFromHere(paragraphIndex: paragraphIndex,
                         chapter: selectionChapter,
                         selectedText: selected)
        case .replace:
            ruleSource = selected; ruleReplacement = ""
            ruleScope = .book; ruleSheetKind = .replace
        case .pronounce:
            // 选一字填多音字，选词填词条件待指定字
            if selected.count == 1 {
                ruleSource = selected; ruleContext = ""
            } else {
                ruleSource = ""; ruleContext = selected
            }
            rulePinyin = ""; ruleHomophone = ""
            editingPronunciationRuleID = nil
            ruleScope = .book; ruleSheetKind = .pronounce
        case .dictionary:
            lookupDictionary(selected)
        case .note:
            let existing = store.note(
                bookID: book.id, chapterIndex: selectionChapter,
                paragraphIndex: paragraphIndex)
            noteDraftColor = existing?.color ?? .yellow
            noteDraftText = existing?.note ?? ""
            editingNoteChapter = selectionChapter
            editingNoteParagraph = paragraphIndex
        case .filter:
            // 净化=按段过滤（D-73）：选中文本预填段前字句
            skipPrefix = selected; skipSuffix = ""
            skipIsRegex = false; skipHideInReading = false
            editingSkipRuleID = nil
            ruleScope = .book; ruleSheetKind = .filter
        case .favorite:
            if chapters.indices.contains(selectionChapter) {
                store.toggleFavoriteNote(
                    bookID: book.id,
                    chapter: chapters[selectionChapter],
                    paragraphIndex: paragraphIndex)
            }
        }
    }

    /// 选字划线样式（D-119 第二行）：只画选中范围，
    /// 同段已有记录原位改样式/选中串保留笔记收藏
    fileprivate func applySelectionStyle(
        _ style: HighlightStyle, state: SelectionToolbarState) {
        guard chapters.indices.contains(state.chapterIndex) else { return }
        let existing = store.note(
            bookID: book.id, chapterIndex: state.chapterIndex,
            paragraphIndex: state.paragraphIndex)
        store.upsertNote(
            bookID: book.id, chapter: chapters[state.chapterIndex],
            paragraphIndex: state.paragraphIndex,
            color: existing?.color ?? .yellow,
            noteText: existing?.note ?? "",
            style: style, selectedText: state.text)
        dismissSelectionToolbar()
    }

    fileprivate func lookupDictionary(_ term: String) {
        let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        if UIReferenceLibraryViewController
            .dictionaryHasDefinition(forTerm: word) {
            dictionaryTerm = word
        } else {
            dictionaryMissTerm = word
        }
    }

    /// 独立编辑 sheet（选字入口）：与管理页同
    /// 308 紧凑高 + 上拉展开（D-120，旧 .medium
    /// 比管理页高一截）
    fileprivate func ruleEditorSheet(_ kind: RuleSheetKind) -> some View {
        NavigationStack {
            ruleEditorForm(kind) { ruleSheetKind = nil }
        }
        .readerMenuSheet(menuPalette)
        .readerMenuDetents()
    }

    /// 编辑表单（D-120）：独立 sheet 与管理页内
    /// 切换共用；onFinish 在保存/取消后调用——
    /// 独立时关 sheet，管理页内时回列表页，
    /// sheet 不收起重弹
    @ViewBuilder
    fileprivate func ruleEditorForm(
        _ kind: RuleSheetKind,
        onFinish: @escaping () -> Void) -> some View {
        Form {
            switch kind {
            case .replace:
                replaceRuleSection
            case .pronounce:
                pronounceRuleSection
            case .filter:
                filterRuleSection
            case .dictionary:
                dictionaryRuleSection
            }
        }
        .readerMenuList(menuPalette)
        .navigationTitle(kind == .replace ? "替换"
                         : kind == .pronounce
                             ? (editingPronunciationRuleID == nil
                                ? "读音校正" : "修改读音")
                         : kind == .filter ? "按段过滤" : "词典")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") {
                    editingPronunciationRuleID = nil
                    editingSkipRuleID = nil
                    onFinish()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(kind == .dictionary ? "查询" : "保存") {
                    saveRule(kind, onFinish: onFinish)
                }
                .disabled(!ruleInputValid(kind))
            }
        }
    }

    fileprivate var replaceRuleSection: some View {
        Section("正文替换") {
            TextField("原文", text: $ruleSource)
            TextField("替换为", text: $ruleReplacement)
            Picker("作用域", selection: $ruleScope) {
                ForEach(TextRuleScope.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
            Text("阅读显示与朗读都生效；与听书关键词过滤不同，这是正文替换。全文=所有书。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .readerMenuRow(menuPalette)
    }

    fileprivate var pronounceRuleSection: some View {
        Section("多音字读音校正") {
            TextField("多音字（单个字）", text: $ruleSource)
            TextField("词条件（可空，须含该字）",
                      text: $ruleContext)
            TextField("拼音五调 āáǎàa（如 chóng、轻声 de）",
                      text: $rulePinyin)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            TextField("同音字（导入引擎用，可空）",
                      text: $ruleHomophone)
            Picker("作用域", selection: $ruleScope) {
                ForEach(TextRuleScope.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
            Text("先填多音字，再填词条件：字在词前/中/后都可以，如「重」在「重复」中读 chóng、「行」在「银行」中读 háng。拼音五调 āáǎàa，轻声不标调，如「的」de。词条件空时该字全书统一读音。Azure 按拼音注音；导入引擎有同音字换同音字。显示文本不变。")
                .font(.caption2).foregroundStyle(.secondary)
            if !ruleContext.isEmpty, !ruleSource.isEmpty,
               !ruleContext.contains(
                   ruleSource.trimmingCharacters(
                       in: .whitespaces)) {
                Text("词条件里没有这个多音字。")
                    .font(.caption2).foregroundStyle(.red)
            }
            if !rulePinyin.isEmpty,
               PinyinTone.marked(rulePinyin) == nil {
                Text("拼音格式不对：五调 āáǎàa，轻声不标调，如 chóng、lǜ、de。")
                    .font(.caption2).foregroundStyle(.red)
            }
        }
        .readerMenuRow(menuPalette)
    }

    fileprivate var filterRuleSection: some View {
        Section("按段跳过合成") {
            TextField("段前字句（段落开头，可空）",
                      text: $skipPrefix)
            TextField("段后字句（段落结尾，可空）",
                      text: $skipSuffix)
            Toggle("正则匹配", isOn: $skipIsRegex)
            Toggle("阅读时隐藏该段",
                   isOn: $skipHideInReading)
            Picker("作用域", selection: $ruleScope) {
                ForEach(TextRuleScope.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
            Text("段前/段后可单填或同填（同填须都符合），符合的整段跳过朗读合成；默认阅读淡化标记，开「隐藏」才不显示。与关键词过滤（句内处理）、正文替换（改文本）不同。全文=所有书。")
                .font(.caption2).foregroundStyle(.secondary)
            if skipIsRegex, !draftSkipRule.isValid,
               !(skipPrefix.isEmpty && skipSuffix.isEmpty) {
                Text("正则写错了，检查括号与转义。")
                    .font(.caption2).foregroundStyle(.red)
            }
            // 试匹配预览：当前章命中段数
            if let chapter {
                let hits = ParagraphSkipEngine.trialCount(
                    paragraphs: chapter.paragraphs.map {
                        display($0) },
                    rule: draftSkipRule)
                Text("本章试匹配：命中 \(hits) 段（共 \(chapter.paragraphs.count) 段）")
                    .font(.caption2)
                    .foregroundStyle(hits > 0
                        ? .primary : .secondary)
            }
        }
        .readerMenuRow(menuPalette)
    }

    fileprivate var dictionaryRuleSection: some View {
        Section("查词典") {
            TextField("词语", text: $ruleSource)
            Text("用系统词典查询，无词条会明确提示。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .readerMenuRow(menuPalette)
    }

    fileprivate func ruleInputValid(_ kind: RuleSheetKind) -> Bool {
        let source = ruleSource
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .replace, .dictionary:
            return !source.isEmpty
        case .pronounce:
            let context = ruleContext.trimmingCharacters(
                in: .whitespacesAndNewlines)
            return source.count == 1
                && (context.isEmpty || context.contains(source))
                && PinyinTone.marked(rulePinyin) != nil
        case .filter:
            return draftSkipRule.isValid
        }
    }

    /// 过滤编辑草稿（试匹配/校验/保存共用）
    fileprivate var draftSkipRule: ParagraphSkipRule {
        ParagraphSkipRule(
            prefix: skipPrefix.trimmingCharacters(
                in: .whitespacesAndNewlines),
            suffix: skipSuffix.trimmingCharacters(
                in: .whitespacesAndNewlines),
            isRegex: skipIsRegex, scope: ruleScope,
            bookID: ruleScope == .book ? book.id : nil,
            hideInReading: skipHideInReading)
    }

    fileprivate func saveRule(_ kind: RuleSheetKind,
                              onFinish: () -> Void) {
        let source = ruleSource
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .replace:
            store.replacementRules.append(TextReplacementRule(
                source: source, replacement: ruleReplacement,
                scope: ruleScope,
                bookID: ruleScope == .book ? book.id : nil))
            preloadedPlans = [:]
            refreshCurlPages()
        case .pronounce:
            let context = ruleContext.trimmingCharacters(
                in: .whitespacesAndNewlines)
            let pinyin = PinyinTone.marked(rulePinyin)
                ?? rulePinyin
            let homophone = ruleHomophone
                .trimmingCharacters(in: .whitespaces)
            if let editingPronunciationRuleID,
               let i = store.pronunciationRules.firstIndex(
                   where: {
                       $0.id == editingPronunciationRuleID }) {
                // 原位修改保留 ID/启停/本书归属；
                // onChange 同步播放器失效缓存，
                // 后续句按新读音合成
                store.pronunciationRules[i] =
                    store.pronunciationRules[i].edited(
                        character: source,
                        contextWord: context,
                        pinyin: pinyin,
                        homophone: homophone,
                        scope: ruleScope,
                        currentBookID: book.id)
            } else {
                store.pronunciationRules.append(
                    PronunciationRule(
                        character: source,
                        contextWord: context,
                        pinyin: pinyin,
                        homophone: homophone,
                        scope: ruleScope,
                        bookID: ruleScope == .book
                            ? book.id : nil))
            }
            editingPronunciationRuleID = nil
        case .filter:
            var rule = draftSkipRule
            if let editingSkipRuleID,
               let i = store.paragraphSkipRules.firstIndex(
                   where: { $0.id == editingSkipRuleID }) {
                // 编辑保留原 ID 与启停状态
                rule.id = editingSkipRuleID
                rule.enabled = store.paragraphSkipRules[i].enabled
                store.paragraphSkipRules[i] = rule
            } else {
                store.paragraphSkipRules.append(rule)
            }
            editingSkipRuleID = nil
            preloadedPlans = [:]
            curlChapterCache = [:]
            refreshCurlPages()
        case .dictionary:
            onFinish()
            // 先关弹窗再查，避免词典 sheet 与弹窗叠加串开
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                lookupDictionary(source)
            }
            return
        }
        onFinish()
    }

    /// 规则管理（D-72/D-120）：启停/删除，本书与
    /// 全文分开标；点行编辑在同一 sheet 内切换，
    /// 保存/取消回列表，不收起重弹、高度不变
    fileprivate var ruleManagerSheet: some View {
        NavigationStack {
            if let kind = ruleManagerState.editor {
                ruleEditorForm(kind) {
                    ruleManagerState.finishEditor()
                }
            } else {
                List {
                    replacementRulesSection
                    pronunciationRulesSection {
                        ruleManagerState.openEditor(.pronounce)
                    }
                    paragraphSkipRulesSection {
                        ruleManagerState.openEditor(.filter)
                    }
                }
                .readerMenuList(menuPalette)
                .navigationTitle("替换/读音/过滤规则")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showRuleManager = false }
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2),
                   value: ruleManagerState.editor)
        .readerMenuSheet(menuPalette)
        .readerMenuDetents()
    }

    /// 多音字管理（D-99/D-117/D-120）：底栏直达，
    /// 点行修改/添加在同一 sheet 内切编辑页，
    /// 保存/取消回列表；308 紧凑高全程不变，
    /// 上拉展开后编辑同高不跳
    fileprivate var pronunciationManagerSheet: some View {
        NavigationStack {
            if let kind = pronunciationManagerState.editor {
                ruleEditorForm(kind) {
                    pronunciationManagerState.finishEditor()
                }
            } else {
                List {
                    pronunciationRulesSection {
                        pronunciationManagerState
                            .openEditor(.pronounce)
                    }
                    Section {
                        Button {
                            ruleSource = ""; ruleContext = ""
                            rulePinyin = ""; ruleHomophone = ""
                            editingPronunciationRuleID = nil
                            ruleScope = .book
                            pronunciationManagerState
                                .openEditor(.pronounce)
                        } label: {
                            Label("添加多音字",
                                  systemImage: "plus.circle")
                        }
                    }
                    .readerMenuRow(menuPalette)
                }
                .readerMenuList(menuPalette)
                .navigationTitle("多音字管理")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            showPronunciationManager = false
                        }
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2),
                   value: pronunciationManagerState.editor)
        .readerMenuSheet(menuPalette)
        .readerMenuDetents()
    }

    fileprivate var replacementRulesSection: some View {
        Section("正文替换") {
            if store.replacementRules.isEmpty {
                Text("暂无。长按选字选「替换」添加。")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.replacementRules) { rule in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(rule.source) → \(rule.replacement)")
                        Text(rule.scope == .allBooks
                             ? "全文（所有书）"
                             : rule.bookID == book.id
                                 ? "本书" : "其它书")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { rule.enabled },
                        set: { on in
                            if let i = store.replacementRules
                                .firstIndex(where: {
                                    $0.id == rule.id }) {
                                store.replacementRules[i]
                                    .enabled = on
                            }
                            preloadedPlans = [:]
                            refreshCurlPages()
                        }))
                        .labelsHidden()
                }
            }
            .onDelete { offsets in
                store.replacementRules
                    .remove(atOffsets: offsets)
                preloadedPlans = [:]
                refreshCurlPages()
            }
        }
        .readerMenuRow(menuPalette)
    }

    fileprivate func pronunciationRulesSection(
        onEdit: @escaping () -> Void) -> some View {
        Section("多音字读音") {
            if store.pronunciationRules.isEmpty {
                Text("暂无。长按选字选「读音」添加。")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.pronunciationRules) { rule in
                HStack {
                    Button {
                        // 点行修改（D-117/D-120）：预填
                        // 字/词条件/拼音/同音字/范围，
                        // 同一 sheet 内切编辑页
                        ruleSource = rule.character
                        ruleContext = rule.contextWord
                        rulePinyin = rule.pinyin
                        ruleHomophone = rule.homophone
                        ruleScope = rule.scope
                        editingPronunciationRuleID = rule.id
                        onEdit()
                    } label: {
                        VStack(alignment: .leading,
                               spacing: 2) {
                            Text(rule.summary
                                 + (rule.homophone.isEmpty
                                    ? ""
                                    : " · 同音 \(rule.homophone)"))
                                .foregroundStyle(.primary)
                            Text(rule.scope == .allBooks
                                 ? "全文（所有书）"
                                 : rule.bookID == book.id
                                     ? "本书" : "其它书")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { rule.enabled },
                        set: { on in
                            if let i = store.pronunciationRules
                                .firstIndex(where: {
                                    $0.id == rule.id }) {
                                store.pronunciationRules[i]
                                    .enabled = on
                            }
                        }))
                        .labelsHidden()
                }
            }
            .onDelete { offsets in
                store.pronunciationRules
                    .remove(atOffsets: offsets)
            }
        }
        .readerMenuRow(menuPalette)
    }

    fileprivate func paragraphSkipRulesSection(
        onEdit: @escaping () -> Void) -> some View {
        Section("按段跳过合成") {
            if store.paragraphSkipRules.isEmpty {
                Text("暂无。长按选字选「净化」添加按段过滤。")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.paragraphSkipRules) { rule in
                HStack {
                    Button {
                        // 同一 sheet 内切编辑页（D-120）
                        skipPrefix = rule.prefix
                        skipSuffix = rule.suffix
                        skipIsRegex = rule.isRegex
                        skipHideInReading = rule.hideInReading
                        ruleScope = rule.scope
                        editingSkipRuleID = rule.id
                        onEdit()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.summary)
                                .foregroundStyle(.primary)
                            Text((rule.scope == .allBooks
                                 ? "全文（所有书）"
                                 : rule.bookID == book.id
                                     ? "本书" : "其它书")
                                 + (rule.hideInReading
                                    ? " · 阅读隐藏" : ""))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { rule.enabled },
                        set: { on in
                            if let i = store.paragraphSkipRules
                                .firstIndex(where: {
                                    $0.id == rule.id }) {
                                store.paragraphSkipRules[i]
                                    .enabled = on
                            }
                            preloadedPlans = [:]
                            curlChapterCache = [:]
                            refreshCurlPages()
                        }))
                        .labelsHidden()
                }
            }
            .onDelete { offsets in
                store.paragraphSkipRules
                    .remove(atOffsets: offsets)
                preloadedPlans = [:]
                curlChapterCache = [:]
                refreshCurlPages()
            }
        }
        .readerMenuRow(menuPalette)
    }
}
