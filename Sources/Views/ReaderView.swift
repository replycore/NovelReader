import SwiftUI
import UIKit

/// 阅读页：左右点按翻页、中央点按显隐菜单、目录跳章、进度条、
/// Aa 悬浮面板（D-38，不挡正文、改设置实时可见）与朗读面板。
struct ReaderView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var fontDownloads = FontDownloadManager.shared
    let book: Book

    @State private var chapters: [Chapter] = []
    @State private var chapterIndex: Int
    @State private var anchorParagraph = 0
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

    init(book: Book) {
        self.book = book
        _chapterIndex = State(initialValue: book.currentChapter)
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
            if chapters.isEmpty {
                chapters = store.chapters(for: book)
                chapterIndex = min(max(book.currentChapter, 0), max(chapters.count - 1, 0))
                sliderValue = chapters.isEmpty ? 0 : Double(chapterIndex) / Double(max(chapters.count - 1, 1))
            }
        }
        .onChange(of: chapterIndex) { _, newValue in
            anchorParagraph = 0
            store.updateProgress(bookID: book.id, chapter: newValue)
            sliderValue = chapters.count > 1 ? Double(newValue) / Double(chapters.count - 1) : 0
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
        .sheet(isPresented: $showTOC) { tocSheet }
        .sheet(isPresented: $showTTS) {
            TTSView(chapter: chapter) { playChapter() }
        }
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
                VStack(alignment: .leading, spacing: settings.paragraphSpacing + (settings.paragraphBlankLine ? settings.fontSize : 0)) {
                    Text(display(chapter.title))
                        .font(.title3.bold())
                        .foregroundStyle(displaySettings.effectiveText)
                        .padding(.bottom, 6)
                    ForEach(Array(chapter.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                        paragraphText(paragraph)
                            .id(index)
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
                proxy.scrollTo(0, anchor: .top)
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
                    Text(headerFooterText(settings.headerContent))
                    Spacer()
                }
                .font(.caption2).foregroundStyle(displaySettings.theme.secondary)
                .padding(.horizontal, settings.horizontalMargin).padding(.top, 8)
            }
            Spacer()
            if settings.footerEnabled, !showBars || showAa {
                HStack {
                    Spacer()
                    footerProgress
                    Text(headerFooterText(settings.footerContent))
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
        case .none:
            EmptyView()
        }
    }

    private var progressFraction: Double {
        chapters.count > 1 ? Double(chapterIndex) / Double(chapters.count - 1) : 0
    }

    private func headerFooterText(_ content: HeaderFooterContent) -> String {
        switch content {
        case .bookTitle: return display(book.title)
        case .chapterTitle: return display(chapter?.title ?? "")
        case .time:
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            return f.string(from: Date())
        case .progress: return "\(Int(progressFraction * 100))%"
        case .battery:
            let level = UIDevice.current.batteryLevel
            return level >= 0 ? "\(Int(level * 100))%" : "电量—"
        }
    }

    private func imageContent(_ chapter: Chapter) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(chapter.imageNames, id: \.self) { name in
                    let url = store.bookDir(book)
                        .appendingPathComponent("pages").appendingPathComponent(name)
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
    private func paragraphText(_ paragraph: String) -> some View {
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
        return Text(AttributedString(attributed))
            .frame(maxWidth: .infinity, alignment: .leading)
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
                if settings.progressStyle == .percent {
                    Text("\(Int(progressFraction * 100))%")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(barSecondary)
                }
            }
            HStack {
                barButton("目录", icon: "list.bullet") { showTOC = true }
                Spacer()
                barButton("上一章", icon: "chevron.left") { goChapter(chapterIndex - 1) }
                    .disabled(chapterIndex <= 0)
                Spacer()
                barButton(ttsPlayer.isActive ? "停止" : "朗读",
                          icon: ttsPlayer.isActive ? "stop.fill" : "play.fill") {
                    if ttsPlayer.isActive { ttsPlayer.stop() } else { playChapter() }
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
            .navigationTitle("目录（\(chapters.count) 章）")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 动作

    private func handleTap(x: CGFloat) {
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
        if x < zone {
            pageStep(-1)
        } else if x > viewWidth - zone {
            pageStep(1)
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { showBars.toggle() }
        }
    }

    private func handleSwipe(translation: CGSize) {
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
    private func playChapter() {
        guard let chapter, !chapter.paragraphs.isEmpty else { return }
        var sentences: [String] = []
        var pauseOverrides: [Int: Int] = [:]
        if store.ttsSettings.prosody.enabled {
            // 自然听书（D-45）：逐段过滤（不改原文）后交韵律引擎
            // 分段并计算段后停顿，播放器按计算值静音间隔
            let filteredTitle = FilterPipeline.apply(
                chapter.title, rules: store.filterRules).text
            let filteredParagraphs = chapter.paragraphs.map {
                FilterPipeline.apply($0, rules: store.filterRules).text
            }
            let plan = ProsodyController.plan(
                title: filteredTitle, paragraphs: filteredParagraphs,
                settings: store.ttsSettings.prosody,
                capabilities: TTSProviderCapabilities.forEngine(
                    store.ttsSettings.engine))
            sentences = plan.map(\.text)
            for (index, segment) in plan.enumerated() {
                pauseOverrides[index] = segment.pauseAfterMs
            }
        } else {
            let segments = [chapter.title] + chapter.paragraphs
            for (segmentIndex, segment) in segments.enumerated() {
                let filtered = FilterPipeline.apply(segment, rules: store.filterRules).text
                let segmentSentences = filtered.components(separatedBy: "\n")
                    .flatMap { SentenceSplitter.split($0) }
                guard !segmentSentences.isEmpty else { continue }
                sentences.append(contentsOf: segmentSentences)
                pauseOverrides[sentences.count - 1] = segmentIndex == 0
                    ? store.ttsSettings.pauses.title
                    : store.ttsSettings.pauses.paragraph
            }
        }
        ttsPlayer.play(sentences: sentences, settings: store.ttsSettings,
                       title: book.title, chapterTitle: chapter.title,
                       pauseOverrides: pauseOverrides,
                       nrsConfig: store.selectedNRSConfig)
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
