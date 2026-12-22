import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 阅读页：左右点按翻页、中央点按显隐菜单、目录跳章、进度条、
/// Aa 悬浮面板（D-38，不挡正文、改设置实时可见）与朗读面板。
struct ReaderView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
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
    @State private var showTTS = false
    @State private var showPageImage = false
    @State private var viewWidth: CGFloat = 390
    @State private var sliderValue: Double = 0
    // 翻页动画状态：方向/防重复触发/新页 z 序
    @State private var pageDirection = 1
    @State private var isPageAnimating = false
    // 仅动画期间为 1（新页盖旧页），动画毕归零；绝不递增累积，
    // 否则正文层级终将压过菜单栏截走点击（D-37）
    @State private var pageToken = 0
    // 菜单栏实测高度：正文以等高占位内缩，栏本体在独立层（D-37）
    @State private var topBarHeight: CGFloat = 56
    @State private var bottomBarHeight: CGFloat = 96
    // Aa 悬浮面板（D-38）：viewHeight 算默认 45% 高，aaPanelHeight
    // 为用户拖拽后的高度（0=未拖过，用默认），拖拽中记起始高
    @State private var viewHeight: CGFloat = 800
    @State private var aaPanelHeight: CGFloat = 0
    @State private var aaDragStartHeight: CGFloat?
    // 第九波 D-46：目录/书签页签、全文搜索、内嵌图放大、
    // 跨章连续等待、阅读计时、跳段定位
    @State private var tocTab = 0 // 0 目录 1 书签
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
    @State private var continuousToken = 0
    @State private var continuousTask: Task<Void, Never>?
    @State private var readingAccumulator = ReadingTimeAccumulator()
    // 第十波 D-48：划线笔记编辑、按章睡眠剩余章数
    @State private var editingNoteParagraph: Int?
    @State private var noteDraftText = ""
    @State private var noteDraftColor: HighlightColor = .yellow
    @State private var sleepChaptersRemaining: Int?
    @State private var pendingReadingSeconds: Double = 0
    // 第十一波朗读悬浮球：位置（相对右下默认位偏移）、展开态、拖拽中偏移
    @State private var ballOffset = CGSize.zero
    @State private var ballDragOffset = CGSize.zero
    @State private var ballExpanded = false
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
    @State private var didResume = false
    /// 章节后台加载中（D-53 大书打开不卡）
    @State private var isLoadingChapters = false

    init(book: Book, resumeEntry: ListeningHistoryEntry? = nil) {
        self.book = book
        self.resumeEntry = resumeEntry
        _chapterIndex = State(initialValue: resumeEntry?.chapterIndex
                              ?? book.currentChapter)
    }

    private var settings: ReaderSettings { store.effectiveSettings(bookID: book.id) }
    /// 渲染用设置（D-41 自动夜间）：颜色类一律读它，其余读 settings
    private var displaySettings: ReaderSettings {
        settings.displaySettings(colorScheme: colorScheme)
    }
    private var chapter: Chapter? {
        chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
    }

    var body: some View {
        ZStack {
            displaySettings.effectiveBackground.ignoresSafeArea()
            backgroundImageLayer
            content
                .id(pageIdentity)
                .transition(pageTransition)
                // 固定层级（D-37，D-38 加 Aa 面板）：正文 0、动画中
                // 新页 1、页眉页脚与菜单栏 2、亮度遮罩 3（不截点击）、
                // Aa 悬浮面板 4。菜单栏是正文的兄弟层而非其
                // safeAreaInset 子树，翻页 transition 的新旧正文副本
                // 都不可能盖住它，点击永远先到按钮。
                .zIndex(Double(pageToken))
                // 正文以菜单栏等高占位内缩：显示时首行/末行不被遮，
                // 隐藏时恢复全屏（D-35 占位语义，D-37 改占位实现）。
                // Aa 面板打开时菜单栏隐藏、占位撤掉，正文全屏铺在
                // 面板后，面板外文字可见可滚动（D-38）
                .safeAreaInset(edge: .top, spacing: 0) {
                    if showBars, !showAa { Color.clear.frame(height: topBarHeight) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if showBars, !showAa { Color.clear.frame(height: bottomBarHeight) }
                }
                .animation(.easeInOut(duration: 0.2), value: showBars)
            headerFooterLayer
                .zIndex(2)
            if showBars, !showAa {
                VStack(spacing: 0) {
                    topBar
                        .background(GeometryReader { geo in
                            Color.clear
                                .onAppear { topBarHeight = geo.size.height }
                                .onChange(of: geo.size.height) { _, h in topBarHeight = h }
                        })
                    Spacer()
                    bottomBar
                        .background(GeometryReader { geo in
                            Color.clear
                                .onAppear { bottomBarHeight = geo.size.height }
                                .onChange(of: geo.size.height) { _, h in bottomBarHeight = h }
                        })
                }
                .zIndex(2)
                .animation(.easeInOut(duration: 0.2), value: showBars)
            }
            if settings.brightness < 1 {
                // 亮度用黑色遮罩实现，不改系统亮度（D-26）。
                // Aa 面板在遮罩之上（z4）：调亮度时面板本身不被压暗，
                // 面板外正文变暗当场可见（D-38）
                Color.black.opacity((1 - settings.brightness) * 0.75)
                    .ignoresSafeArea().allowsHitTesting(false)
                    .zIndex(3)
            }
            if showAa {
                aaPanel
                    .zIndex(4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // 合成缓存进度小条（第十一波）：朗读时顶部细条，不挡正文
            if ttsPlayer.isActive {
                cacheProgressBar.zIndex(5)
            }
            // 朗读悬浮球（第十一波）：朗读时显示，可拖贴边，点按展开
            if ttsPlayer.isActive {
                ttsFloatingBall.zIndex(6)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: showAa)
        .background(GeometryReader { geo in
            Color.clear.onAppear { viewHeight = geo.size.height }
                .onChange(of: geo.size.height) { _, h in viewHeight = h }
        })
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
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
                    chapterIndex = min(max(book.currentChapter, 0),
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

        .onDisappear {
            // 离开阅读页：落盘计时、作废跨章等待（朗读本身不停，
            // 但无阅读页同步翻章时不自动跨章，见 D-46）；
            // 预加载任务与缓存一并释放（切书不留，D-52）
            flushReadingSeconds()
            chaptersLoadToken += 1
            isLoadingChapters = false
            continuousToken += 1
            continuousTask?.cancel()
            continuousTask = nil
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
        // 听书历史记录（D-52）：本视图朗读中句下标变化即记，
        // 试听与别书播放不记
        .onChange(of: ttsPlayer.currentSentenceIndex) { _, sentence in
            recordListeningHistory(sentenceIndex: sentence)
            checkChapterPreload()
        }
        // 朗读中改按章睡眠立即生效（D-54 审计）：remaining
        // 以当前章为第一章重新计数，淡出最后一章标记同步
        .onChange(of: store.ttsSettings.sleepChapters) { _, chapters in
            guard listeningChapterIndex != nil,
                  ttsPlayer.isActive,
                  !ttsPlayer.isPreviewPlayback else { return }
            sleepChaptersRemaining = SleepChapterPolicy
                .initialRemaining(sleepChapters: chapters)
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
        .onChange(of: chapterIndex) { _, newValue in
            visibleParagraphs = []
            anchorParagraph = pendingAnchor ?? 0
            pendingAnchor = nil
            readingAccumulator.interact(at: Date())
            store.updateProgress(bookID: book.id, chapter: newValue)
            sliderValue = chapters.count > 1 ? Double(newValue) / Double(chapters.count - 1) : 0
            updateCharacterStats()
            // 预加载缓存只留当前+相邻章（D-52 有界）
            preloadedPlans = ChapterPreloadPolicy.trimming(
                preloadedPlans, current: newValue,
                chapterCount: chapters.count)
            checkChapterPreload()
        }
        .onChange(of: anchorParagraph) { _, _ in
            readingAccumulator.interact(at: Date())
            updateCharacterStats()
            checkChapterPreload()
        }
        .onChange(of: visibleParagraphs) { _, _ in
            if settings.pageTurnMode == .scroll {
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
        .sheet(isPresented: $showTOC) { tocSheet.appAppearance() }
        .sheet(isPresented: $showTTS) {
            TTSView(chapter: chapter) { playChapter() }.appAppearance()
        }
        .sheet(isPresented: $showSearch) { searchSheet.appAppearance() }
        .sheet(isPresented: Binding(
            get: { editingNoteParagraph != nil },
            set: { if !$0 { editingNoteParagraph = nil } })) {
            noteEditorSheet.appAppearance()
        }
        .sheet(isPresented: Binding(
            get: { zoomImageName != nil },
            set: { if !$0 { zoomImageName = nil } })) {
            if let zoomImageName { zoomSheet(fileName: zoomImageName).appAppearance() }
        }
    }

    /// 章节就绪后（首次后台加载或重进页面）：统计/续播/预加载
    private func afterChaptersLoaded() {
            updateCharacterStats()
            // 听书历史一键续播（D-52）：跳到记录章、从记录句开始
            if let resumeEntry, !didResume,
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
                    anchorParagraph = paragraph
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
                playChapter(fromSentence: resumeEntry.sentenceIndex)
            }
            checkChapterPreload()
    }

    // MARK: - 翻页动画

    /// 页身份：换章/步进换页时变化触发 transition；自动滚动时只认章节，
    /// 避免每步重建 ScrollView。朗读高亮/进度不进身份，不受影响。
    private var pageIdentity: String {
        settings.autoScroll
            ? "ch\(chapterIndex)-img\(showPageImage)"
            : "ch\(chapterIndex)-p\(anchorParagraph)-img\(showPageImage)"
    }

    private var pageTransition: AnyTransition {
        switch settings.pageAnimation {
        case .none:
            return .identity
        case .fade:
            return .opacity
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

    // MARK: - 正文

    @ViewBuilder
    private var content: some View {
        if let chapter {
            if chapter.isImageChapter, chapter.paragraphs.isEmpty || showPageImage {
                imageContent(chapter)
            } else {
                textContent(chapter)
            }
        } else {
            ProgressView()
        }
    }

    private func textContent(_ chapter: Chapter) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: settings.paragraphSpacing + (settings.paragraphBlankLine ? settings.fontSize : 0)) {
                    Text(display(chapter.title))
                        .font(.title3.bold())
                        .foregroundStyle(displaySettings.effectiveText)
                    // 本章字数/预计时长（D-55）：速度按本书
                    // 实际阅读推算，无样本 400 字/分
                    Text(ChapterReadingEstimate.text(
                        characters: chapter.paragraphs.reduce(0) {
                            $0 + $1.count },
                        readCharacters: book.readCharacters,
                        readingSeconds: book.readingSeconds))
                        .font(.caption2)
                        .foregroundStyle(displaySettings.theme.secondary)
                        .padding(.bottom, 6)
                    ForEach(Array(chapter.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                        ForEach(inlineImages(chapter, before: index),
                                id: \.fileName) { image in
                            inlineImageView(image)
                        }
                        paragraphText(paragraph, index: index)
                            .id(index)
                            // 收藏入口只有长按菜单（D-54 更正：
                            // 双击收藏已去掉，单点翻页即时无延迟）
                            .overlay(alignment: .topTrailing) {
                                if store.note(
                                    bookID: book.id,
                                    chapterIndex: chapterIndex,
                                    paragraphIndex: index)?
                                    .isFavorite == true {
                                    Image(systemName: "star.fill")
                                        .font(.caption2)
                                        .foregroundStyle(
                                            Color.orange)
                                        .padding(.top, 2)
                                }
                            }
                            .contextMenu { paragraphMenu(index: index) }
                            .onAppear { visibleParagraphs.insert(index) }
                            .onDisappear { visibleParagraphs.remove(index) }
                    }
                    ForEach(inlineImages(chapter, before: chapter.paragraphs.count),
                            id: \.fileName) { image in
                        inlineImageView(image)
                    }
                    chapterNavButtons
                        .padding(.top, 24)
                }
                .padding(.horizontal, settings.horizontalMargin)
                .padding(.vertical, settings.verticalMargin)
            }
            .onAppear { proxy.scrollTo(anchorParagraph, anchor: .top) }
            .onChange(of: anchorParagraph) { _, target in
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            .onChange(of: chapterIndex) { _, _ in
                proxy.scrollTo(anchorParagraph, anchor: .top)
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
                .ignoresSafeArea().allowsHitTesting(false)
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
                    Text(headerFooterText(settings.footerContent))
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
            Text("\(Int(progressFraction * 100))%").monospacedDigit()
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
                Text("\(Int(progressFraction * 100))%").monospacedDigit()
            }
        case .none:
            EmptyView()
        }
    }

    private var progressFraction: Double {
        chapters.count > 1 ? Double(chapterIndex) / Double(chapters.count - 1) : 0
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
        case .progress: return "\(Int(progressFraction * 100))%"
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

    // MARK: - 合成缓存进度 + 朗读悬浮球（第十一波 D-49）

    /// 顶部细条：已缓存句/总句 + 提前缓存字数进度，实时更新；
    /// 高度小、半透明底，不截点击不挡正文
    private var cacheProgressBar: some View {
        let p = ttsPlayer.cacheProgress
        return VStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                // 窗口口径（D-52）：分母是实际规划窗口，
                // 不是整章句数/原始目标字数
                Text("已缓存 \(p.cachedSentences)/\(p.plannedSentences) 句")
                    .monospacedDigit()
                if p.plannedChars > 0 {
                    Text("已备 \(p.cachedAheadChars)/\(p.plannedChars) 字")
                        .monospacedDigit()
                }
                if p.synthesizingCount > 0 {
                    Text("合成中 \(p.synthesizingCount)")
                }
                Spacer()
                Text("第 \(max(ttsPlayer.currentSentenceIndex + 1, 1)) 句")
                    .monospacedDigit()
            }
            .font(.caption2)
            ProgressView(value: p.aheadFraction).scaleEffect(y: 0.6)
        }
        .foregroundStyle(displaySettings.effectiveText)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(displaySettings.effectiveBackground.opacity(0.88))
        .overlay(alignment: .bottom) {
            Rectangle().fill(barDivider).frame(height: 0.5)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }

    /// 悬浮球：进度环=本章句进度，图标=播放/暂停；拖动跟手、
    /// 松手贴最近左右边；点按展开小面板（暂停/上下句/停止/语速）。
    /// 与朗读面板共存：面板管配置，悬浮球管播放控制。
    private var ttsFloatingBall: some View {
        let total = max(ttsPlayer.sentences.count, 1)
        let fraction = Double(max(ttsPlayer.currentSentenceIndex + 1, 0))
            / Double(total)
        return VStack(alignment: .trailing, spacing: 8) {
            if ballExpanded { ballPanel }
            ZStack {
                Circle().fill(displaySettings.effectiveBackground.opacity(0.92))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                Circle().stroke(barDivider, lineWidth: 0.5)
                Circle().trim(from: 0, to: fraction)
                    .stroke(Color.accentColor,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(2)
                Image(systemName: ttsPlayer.state == .paused
                      ? "play.fill" : "pause.fill")
                    .font(.headline)
                    .foregroundStyle(displaySettings.effectiveText)
            }
            .frame(width: 52, height: 52)
            .contentShape(Circle())
            .onTapGesture {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    ballExpanded.toggle()
                }
            }
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { ballDragOffset = $0.translation }
                .onEnded { value in
                    // 松手贴边：横向吸附到最近一侧（默认位在右下，
                    // 偏移下限 -(屏宽-球径-边距)），纵向夹在屏内
                    let maxLeft = -(viewWidth - 52 - 32)
                    let proposedX = ballOffset.width + value.translation.width
                    ballOffset.width = proposedX < maxLeft / 2 ? maxLeft : 0
                    ballOffset.height = min(max(
                        ballOffset.height + value.translation.height,
                        -(viewHeight - 220)), 0)
                    ballDragOffset = .zero
                })
            .accessibilityLabel("朗读控制")
        }
        .padding(.trailing, 16).padding(.bottom, 110)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .bottomTrailing)
        .offset(x: ballOffset.width + ballDragOffset.width,
                y: ballOffset.height + ballDragOffset.height)
    }

    private var ballPanel: some View {
        VStack(spacing: 10) {
            Text("第 \(max(ttsPlayer.currentSentenceIndex + 1, 1))/\(ttsPlayer.sentences.count) 句 · 已缓存 \(ttsPlayer.cacheProgress.cachedSentences)/\(ttsPlayer.cacheProgress.plannedSentences) 句")
                .font(.caption2).monospacedDigit()
            HStack(spacing: 18) {
                ballButton("上一句", icon: "backward.fill") {
                    ttsPlayer.jumpToSentence(ttsPlayer.currentSentenceIndex - 1)
                }
                ballButton(ttsPlayer.state == .paused ? "继续" : "暂停",
                           icon: ttsPlayer.state == .paused
                               ? "play.fill" : "pause.fill") {
                    if ttsPlayer.state == .paused {
                        ttsPlayer.resume()
                    } else { ttsPlayer.pause() }
                }
                ballButton("下一句", icon: "forward.fill") {
                    ttsPlayer.jumpToSentence(ttsPlayer.currentSentenceIndex + 1)
                }
                ballButton("停止", icon: "stop.fill") {
                    ballExpanded = false
                    stopPlayback()
                }
            }
            HStack(spacing: 10) {
                Text("语速").font(.caption2)
                Button("-5%") { adjustRate(-5) }.font(.caption)
                Text("\(Int(store.ttsSettings.rate))%")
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
                                rate: store.ttsSettings.rate,
                                preset: preset.rate)
                                ? displaySettings.effectiveText
                                    .opacity(0.18) : Color.clear,
                            in: Capsule())
                }
            }
        }
        .foregroundStyle(displaySettings.effectiveText)
        .padding(12)
        .background(displaySettings.effectiveBackground.opacity(0.95),
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(barDivider, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 3)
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

    private func setRate(_ rate: Double) {
        store.ttsSettings.rate = min(max(rate, -50), 100)
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    private func adjustRate(_ delta: Double) {
        store.ttsSettings.rate = min(max(store.ttsSettings.rate + delta, -50), 100)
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
        .background(GeometryReader { geo in
            Color.clear.onAppear { viewWidth = geo.size.width }
        })
    }

    /// 段落渲染：NSAttributedString 承载字重/字距/首行缩进/两端对齐，
    /// 当前朗读句高亮（按句文本匹配）
    private func paragraphText(_ paragraph: String, index: Int) -> some View {
        let displayText = display(paragraph)
        let attributed = NSMutableAttributedString(string: displayText)
        let full = NSRange(location: 0, length: attributed.length)
        attributed.addAttribute(.font, value: uiFont(), range: full)
        attributed.addAttribute(.foregroundColor,
                                value: UIColor(displaySettings.effectiveText), range: full)
        if settings.letterSpacing != 0 {
            attributed.addAttribute(.kern, value: settings.letterSpacing, range: full)
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = settings.lineSpacing
        style.alignment = settings.alignment == .justified ? .justified : .left
        style.firstLineHeadIndent = CGFloat(settings.firstLineIndent) * CGFloat(settings.fontSize)
        attributed.addAttribute(.paragraphStyle, value: style, range: full)
        if ttsPlayer.isActive,
           ttsPlayer.sentences.indices.contains(ttsPlayer.currentSentenceIndex) {
            let current = display(ttsPlayer.sentences[ttsPlayer.currentSentenceIndex])
            let range = (displayText as NSString).range(of: current)
            if range.location != NSNotFound {
                attributed.addAttribute(.backgroundColor,
                                        value: UIColor.yellow.withAlphaComponent(0.45),
                                        range: range)
            }
        }
        // 划线底色（第十波）：整段按划线颜色淡底，朗读/搜索高亮
        // 在其后叠加覆盖对应范围
        if let note = store.note(bookID: book.id, chapterIndex: chapterIndex,
                                 paragraphIndex: index),
           note.hasHighlight {
            attributed.addAttribute(
                .backgroundColor,
                value: UIColor(note.color.uiColor).withAlphaComponent(0.35),
                range: full)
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
        let text = Text(AttributedString(attributed))
            .frame(maxWidth: .infinity, alignment: .leading)
        // 长按选词开关（第十一波）；关时与划线长按菜单不冲突
        return Group {
            if settings.textSelectionEnabled {
                text.textSelection(.enabled)
            } else {
                text.textSelection(.disabled)
            }
        }
    }

    private func uiFont() -> UIFont {
        // 宋/楷/圆为可下载字体（D-41）：未下载时触发按需下载，
        // 下载完成 fontDownloads 状态变化触发重渲染换真字体；
        // 下载中暂回退系统字体，Aa 面板明示状态不冒充
        if let pending = ReaderFontResolver.pendingDownloadName(settings: settings) {
            Task { @MainActor in
                FontDownloadManager.shared.ensureDownloaded(postScriptName: pending)
            }
        }
        return ReaderFontResolver.uiFont(settings: settings)
    }

    private func display(_ text: String) -> String {
        ChineseConverter.convert(text, traditional: settings.traditional)
    }

    private var chapterNavButtons: some View {
        HStack {
            Button("上一章") { goChapter(chapterIndex - 1) }
                .disabled(chapterIndex <= 0)
            Spacer()
            Button("下一章") { goChapter(chapterIndex + 1) }
                .disabled(chapterIndex >= chapters.count - 1)
        }
        .font(.subheadline)
        .foregroundStyle(displaySettings.effectiveText)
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
                Text("\(Int(progressFraction * 100))%")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(barSecondary)
            }
            HStack {
                barButton("目录", icon: "list.bullet") { showTOC = true }
                Spacer()
                barButton("上一章", icon: "chevron.left") { goChapter(chapterIndex - 1) }
                    .disabled(chapterIndex <= 0)
                Spacer()
                barButton(ttsPlayer.isActive || continuousTask != nil ? "停止" : "朗读",
                          icon: ttsPlayer.isActive || continuousTask != nil ? "stop.fill" : "play.fill") {
                    if ttsPlayer.isActive || continuousTask != nil {
                        stopPlayback()
                    } else { playChapter() }
                }
                Spacer()
                barButton("下一章", icon: "chevron.right") { goChapter(chapterIndex + 1) }
                    .disabled(chapterIndex >= chapters.count - 1)
                Spacer()
                // 只留文字 Aa，不再叠 textformat.size 图标（D-35）
                barButton("Aa", icon: nil) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        showAa = true
                    }
                }
                    .accessibilityLabel("阅读设置")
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

    private func barButton(_ title: String, icon: String?,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let icon {
                VStack(spacing: 3) {
                    Image(systemName: icon)
                    Text(title).font(.caption2)
                }
            } else {
                Text(title).font(.headline)
                    .frame(minHeight: 34)
            }
        }
    }

    // MARK: - Aa 悬浮面板（D-38）

    /// 面板高：未拖过用屏高 45%，拖过用记住的高度；
    /// 夹在 120（拖拽收起判定下限）到屏高 85% 之间
    private var aaPanelHeightResolved: CGFloat {
        let base = aaPanelHeight > 0 ? aaPanelHeight : viewHeight * 0.45
        return min(max(base, 120), max(viewHeight * 0.85, 240))
    }

    /// 底部悬浮卡片：主题配色半透明底、圆角阴影，内部 Aa 表单
    /// 自行滚动；卡片外无遮罩层，正文可见且点按/滚动/滑动手势
    /// 照常到达正文（手势挂 ScrollView，卡片 frame 之外不截）。
    /// 面板内手势只落在卡片上，不触发翻页。
    private var aaPanel: some View {
        VStack(spacing: 0) {
            aaPanelHeader
            Divider().overlay(barDivider)
            AaView(book: book)
                // 表单行/文字按面板底色明暗取色（D-41）：自动夜间
                // 纯黑面板配深色表单，浅主题配浅色表单，不混搭
                .environment(\.colorScheme,
                             (displaySettings.theme.isDark
                              || (displaySettings.useCustomColors && colorScheme == .dark))
                                 ? .dark : .light)
        }
        .frame(height: aaPanelHeightResolved)
        .background(displaySettings.effectiveBackground.opacity(0.97))
        .clipShape(UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 20,
            bottomTrailingRadius: 20, topTrailingRadius: 20,
            style: .continuous))
        .overlay(UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 20,
            bottomTrailingRadius: 20, topTrailingRadius: 20,
            style: .continuous)
            .stroke(barDivider, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 18, y: -4)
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
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { value in
                if aaDragStartHeight == nil {
                    aaDragStartHeight = aaPanelHeightResolved
                }
                aaPanelHeight = (aaDragStartHeight ?? aaPanelHeightResolved)
                    - value.translation.height
            }
            .onEnded { value in
                aaDragStartHeight = nil
                if aaPanelHeight < 180 || value.predictedEndTranslation.height > 180 {
                    closeAaPanel()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        aaPanelHeight = aaPanelHeightResolved
                    }
                }
            })
    }

    private func closeAaPanel() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            showAa = false
        }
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
                if tocTab == 0 {
                    List(chapters) { item in
                        Button {
                            goChapter(item.index)
                            showTOC = false
                        } label: {
                            HStack {
                                Text(display(item.title)).lineLimit(1)
                                    .foregroundStyle(item.index == chapterIndex ? Color.accentColor : .primary)
                                Spacer()
                                if item.index == chapterIndex {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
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
                    }
                }
            }
            .navigationTitle("目录（\(chapters.count) 章）")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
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
    }

    private var searchSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索本书全文", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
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

    /// 跳章跳段：跨章时 pendingAnchor 在 chapterIndex 变更时消费，
    /// 避免被重置锚点的 onChange 覆盖。
    private func jumpTo(chapter targetChapter: Int, paragraph: Int) {
        guard chapters.indices.contains(targetChapter) else { return }
        if targetChapter == chapterIndex {
            anchorParagraph = paragraph
        } else {
            pendingAnchor = paragraph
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
    private func inlineImageView(_ image: InlineImage) -> some View {
        // 预加载过的内嵌图直接用（D-52），未预热才现场解码
        if let uiImage = preloadedImages[image.fileName]
            ?? UIImage(contentsOfFile: inlineImageURL(image).path) {
            Image(uiImage: uiImage)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity)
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
        // Aa 面板打开时（D-38）：面板外左右点按照常翻页（当场看
        // 新排版），中央点按收起面板、菜单栏恢复；非点按模式下
        // 面板外点按只收面板，不动菜单栏显隐状态
        if showAa {
            if settings.pageTurnMode == .tapStep, x < zone {
                pageStep(-1)
            } else if settings.pageTurnMode == .tapStep, x > viewWidth - zone {
                pageStep(1)
            } else {
                closeAaPanel()
            }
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
        chapterIndex = index
    }

    /// 朗读本章：标题+段落逐段过滤切句，逐句合成播放；
    /// 标题末句后用标题档停顿、每段末句后用段落档停顿（D-40 接线，
    /// 此前两档只进缓存键、逐句管线从未生效）
    private func stopPlayback() {
        sleepChaptersRemaining = nil
        continuousToken += 1
        continuousTask?.cancel()
        continuousTask = nil
        listeningChapterIndex = nil
        ttsPlayer.stopAndClearCallbacks()
    }

    /// 听书历史记录（第十三波 D-52）：只记本视图发起的
    /// 非试听朗读，句下标/摘录取播放器当前句。
    private func recordListeningHistory(sentenceIndex: Int) {
        guard let listeningChapterIndex,
              ttsPlayer.isActive, !ttsPlayer.isPreviewPlayback,
              sentenceIndex >= 0,
              ttsPlayer.sentences.indices.contains(sentenceIndex),
              chapters.indices.contains(listeningChapterIndex)
        else { return }
        store.recordListening(
            book: book, chapterIndex: listeningChapterIndex,
            chapterTitle: chapters[listeningChapterIndex].title,
            sentenceIndex: sentenceIndex,
            sentenceExcerpt: ttsPlayer.sentences[sentenceIndex],
            paragraphIndex: currentPlanParagraphIndices.indices
                .contains(sentenceIndex)
                && currentPlanParagraphIndices[sentenceIndex] >= 0
                ? currentPlanParagraphIndices[sentenceIndex] : nil)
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
        let target = chapters[index]
        let settingsSnapshot = store.ttsSettings
        let rulesSnapshot = store.filterRules
        // 已有计划指纹仍匹配才跳过；设置/规则变了重新预热
        if let existing = preloadedPlans[index],
           existing.fingerprint == ChapterSentencePlanner.fingerprint(
               chapter: target, settings: settingsSnapshot,
               rules: rulesSnapshot) {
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
                    rules: rulesSnapshot)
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
                             fromSentence: Int = 0) {
        guard let chapter, !chapter.paragraphs.isEmpty else { return }
        sleepChaptersRemaining = remaining
            ?? SleepChapterPolicy.initialRemaining(
                sleepChapters: store.ttsSettings.sleepChapters)
        continuousTask?.cancel()
        continuousTask = nil
        continuousToken += 1
        let token = continuousToken
        let finishedChapter = chapterIndex
        // 跨章连续（D-46）：自然播完才触发，等待章节停顿后
        // 同步翻章续读；等待中停止/离开/手动重播由 token 作废
        ttsPlayer.onNaturalFinish = {
            // 按章睡眠（第十波）：remaining 到 1 播完即停；
            // 未设按章停时跟随跨章连续开关
            let decision = SleepChapterPolicy.afterChapterFinished(
                remaining: sleepChaptersRemaining,
                continuousEnabled: store.ttsSettings.continuousChapter,
                hasNext: finishedChapter + 1 < chapters.count)
            guard token == continuousToken, decision.shouldContinue,
                  finishedChapter + 1 < chapters.count
            else { return }
            let next = finishedChapter + 1
            let nextRemaining = decision.remaining
            let pauseMs = ContinuousChapterPolicy.pauseMs(
                settings: store.ttsSettings)
            continuousTask = Task { @MainActor in
                if pauseMs > 0 {
                    try? await Task.sleep(
                        nanoseconds: UInt64(pauseMs) * 1_000_000)
                }
                guard !Task.isCancelled, token == continuousToken
                else { return }
                continuousTask = nil
                pendingAnchor = 0
                chapterIndex = next
                playChapter(remaining: nextRemaining, isAutoContinue: true)
            }
        }
        // 句计划：预加载计划指纹匹配直接消费（切章不卡），
        // 否则现场构造（同一 ChapterSentencePlanner，D-52）
        let fingerprint = ChapterSentencePlanner.fingerprint(
            chapter: chapter, settings: store.ttsSettings,
            rules: store.filterRules)
        let plan: ChapterSentencePlan
        if let preloaded = preloadedPlans[chapterIndex],
           preloaded.fingerprint == fingerprint {
            plan = preloaded
        } else {
            plan = ChapterSentencePlanner.plan(
                chapter: chapter, settings: store.ttsSettings,
                rules: store.filterRules)
        }
        listeningChapterIndex = chapterIndex
        currentPlanParagraphIndices = plan.paragraphIndices
        let startSentence = plan.sentences.isEmpty ? 0
            : min(max(fromSentence, 0), plan.sentences.count - 1)
        ttsPlayer.play(sentences: plan.sentences, from: startSentence,
                       settings: store.ttsSettings,
                       title: book.title, chapterTitle: chapter.title,
                       pauseOverrides: plan.pauseOverrides,
                       dialogueFlags: plan.dialogueFlags,
                       nrsConfig: store.selectedNRSConfig,
                       resetSleepTimer: !isAutoContinue,
                       isFinalSleepChapter:
                           sleepChaptersRemaining == 1)
        // 起播即记历史（句下标变化时再持续更新）
        if plan.sentences.indices.contains(startSentence) {
            store.recordListening(
                book: book, chapterIndex: chapterIndex,
                chapterTitle: chapter.title,
                sentenceIndex: startSentence,
                sentenceExcerpt: plan.sentences[startSentence],
                paragraphIndex: plan.paragraphIndices.indices
                    .contains(startSentence)
                    && plan.paragraphIndices[startSentence] >= 0
                    ? plan.paragraphIndices[startSentence] : nil)
        }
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
    /// 长按段落菜单（第十波）：划线选色/写笔记/取消划线
    @ViewBuilder
    fileprivate func paragraphMenu(index: Int) -> some View {
        let existing = store.note(bookID: book.id,
                                  chapterIndex: chapterIndex,
                                  paragraphIndex: index)
        Menu("划线") {
            ForEach(HighlightColor.allCases) { color in
                Button {
                    if let chapter {
                        store.upsertNote(
                            bookID: book.id, chapter: chapter,
                            paragraphIndex: index, color: color,
                            noteText: existing?.note ?? "")
                    }
                } label: {
                    Label("\(color.rawValue)色划线",
                          systemImage: existing?.color == color
                              ? "checkmark.circle.fill" : "circle.fill")
                }
            }
        }
        Button {
            noteDraftColor = existing?.color ?? .yellow
            noteDraftText = existing?.note ?? ""
            editingNoteParagraph = index
        } label: {
            Label(existing?.note.isEmpty == false ? "编辑笔记" : "写笔记",
                  systemImage: "square.and.pencil")
        }
        // 收藏入口（D-54 更正后唯一入口）：长按菜单
        Button {
            if let chapter {
                store.toggleFavoriteNote(
                    bookID: book.id, chapter: chapter,
                    paragraphIndex: index)
            }
        } label: {
            Label(existing?.isFavorite == true
                  ? "取消收藏" : "收藏段落",
                  systemImage: existing?.isFavorite == true
                      ? "star.slash" : "star")
        }
        if let existing, existing.hasHighlight {
            Button(role: .destructive) {
                // 只取消划线：有收藏/笔记时保留记录摘划线
                // 标记，纯划线整条删除（D-54）
                if existing.isFavorite || !existing.note.isEmpty {
                    store.unhighlightNote(id: existing.id)
                } else {
                    store.deleteNote(id: existing.id)
                }
            } label: {
                Label("取消划线", systemImage: "eraser")
            }
        }
    }

    fileprivate var noteEditorSheet: some View {
        NavigationStack {
            Form {
                if let paragraph = editingNoteParagraph,
                   let chapter,
                   chapter.paragraphs.indices.contains(paragraph) {
                    Section("原文") {
                        Text(display(chapter.paragraphs[paragraph]))
                            .font(.subheadline)
                    }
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
                Section("笔记") {
                    TextEditor(text: $noteDraftText)
                        .frame(minHeight: 110)
                }
            }
            .navigationTitle("划线笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingNoteParagraph = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let paragraph = editingNoteParagraph, let chapter {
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
        .presentationDetents([.medium, .large])
    }

    /// 笔记列表（目录页签，第十波）：点跳原文、左滑删、长按编辑
    @ViewBuilder
    fileprivate var notesList: some View {
        if store.notes(for: book.id).isEmpty {
            ContentUnavailableView(
                "暂无笔记", systemImage: "highlighter",
                description: Text("长按段落可收藏、划线、写笔记。"))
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

/// 仿真卷曲近似：绕页边缘 rotation3D + 阴影（非真纸张物理，D-31）
struct PageCurlModifier: ViewModifier {
    var angle: Double
    var anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0),
                              anchor: anchor, perspective: 0.4)
            .shadow(color: .black.opacity(angle == 0 ? 0 : 0.35),
                    radius: 12, x: angle > 0 ? -6 : 6, y: 0)
            .opacity(angle == 0 ? 1 : 0.92)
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
