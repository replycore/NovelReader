import Combine
import SwiftUI
import UIKit

/// 阅读页：左右点按翻页、中央点按显隐菜单、目录跳章、进度条、Aa 与朗读面板。
struct ReaderView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss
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
    @State private var pageToken = 0

    private let autoScrollTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    init(book: Book) {
        self.book = book
        _chapterIndex = State(initialValue: book.currentChapter)
    }

    private var settings: ReaderSettings { store.effectiveSettings(bookID: book.id) }
    private var chapter: Chapter? {
        chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
    }

    var body: some View {
        ZStack {
            settings.effectiveBackground.ignoresSafeArea()
            backgroundImageLayer
            content
                .id(pageIdentity)
                .transition(pageTransition)
                .zIndex(Double(pageToken))
            headerFooterLayer
            if settings.brightness < 1 {
                // 亮度用黑色遮罩实现，不改系统亮度（D-26）
                Color.black.opacity((1 - settings.brightness) * 0.75)
                    .ignoresSafeArea().allowsHitTesting(false)
            }
            if showBars { topBar; bottomBar }
        }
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
        .onReceive(autoScrollTimer) { _ in
            guard settings.autoScroll, let chapter, !chapter.paragraphs.isEmpty, !showPageImage else { return }
            if anchorParagraph < chapter.paragraphs.count - 1 {
                anchorParagraph += 1
            } else if chapterIndex < chapters.count - 1 {
                chapterIndex += 1
            }
        }
        .sheet(isPresented: $showTOC) { tocSheet }
        .sheet(isPresented: $showAa) { AaView(book: book) }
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
        pageToken += 1
        isPageAnimating = true
        withAnimation(.easeInOut(duration: 0.35)) { mutate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
            isPageAnimating = false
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
                        .foregroundStyle(settings.effectiveText)
                        .padding(.bottom, 6)
                    ForEach(Array(chapter.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                        paragraphText(paragraph)
                            .id(index)
                    }
                    chapterNavButtons
                        .padding(.top, 24)
                }
                .padding(.horizontal, settings.horizontalMargin)
                .padding(.top, settings.verticalMargin + 56)
                .padding(.bottom, settings.verticalMargin + 84)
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
            if settings.headerEnabled, !showBars {
                HStack {
                    Text(headerFooterText(settings.headerContent))
                    Spacer()
                }
                .font(.caption2).foregroundStyle(settings.theme.secondary)
                .padding(.horizontal, settings.horizontalMargin).padding(.top, 8)
            }
            Spacer()
            if settings.footerEnabled, !showBars {
                HStack {
                    Spacer()
                    footerProgress
                    Text(headerFooterText(settings.footerContent))
                }
                .font(.caption2).foregroundStyle(settings.theme.secondary)
                .padding(.horizontal, settings.horizontalMargin).padding(.bottom, 8)
            }
        }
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
            .padding(.vertical, 60)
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
                                value: UIColor(settings.effectiveText), range: full)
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
        let size = CGFloat(settings.fontSize)
        if let name = settings.customFontName, let font = UIFont(name: name, size: size) {
            return font
        }
        switch settings.font {
        case .song:
            return UIFont(name: "STSongti-SC-Regular", size: size)
                ?? .systemFont(ofSize: size, weight: uiWeight)
        case .kai:
            return UIFont(name: "STKaiti-SC-Regular", size: size)
                ?? .systemFont(ofSize: size, weight: uiWeight)
        case .hei:
            return .systemFont(ofSize: size, weight: uiWeight)
        case .yuan:
            let base = UIFont.systemFont(ofSize: size, weight: uiWeight)
            if let descriptor = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return base
        }
    }

    private var uiWeight: UIFont.Weight {
        switch settings.fontWeight {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .bold: return .bold
        }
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
    }

    // MARK: - 菜单条

    private var topBar: some View {
        VStack {
            HStack(spacing: 14) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.headline)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(book.title).font(.subheadline.bold()).lineLimit(1)
                    Text(chapter?.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.ultraThinMaterial)
            Spacer()
        }
    }

    private var bottomBar: some View {
        VStack {
            Spacer()
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Text("\(chapterIndex + 1)").font(.caption).monospacedDigit()
                    Slider(value: $sliderValue, in: 0...1) { editing in
                        if !editing, chapters.count > 1 {
                            goChapter(Int((sliderValue * Double(chapters.count - 1)).rounded()))
                        }
                    }
                    Text("\(chapters.count)").font(.caption).monospacedDigit()
                    if settings.progressStyle == .percent {
                        Text("\(Int(progressFraction * 100))%")
                            .font(.caption).monospacedDigit()
                    }
                }
                HStack {
                    barButton("目录", icon: "list.bullet") { showTOC = true }
                    Spacer()
                    barButton("上一章", icon: "chevron.left") { goChapter(chapterIndex - 1) }
                    Spacer()
                    barButton(ttsPlayer.isActive ? "停止" : "朗读",
                              icon: ttsPlayer.isActive ? "stop.fill" : "play.fill") {
                        if ttsPlayer.isActive { ttsPlayer.stop() } else { playChapter() }
                    }
                    Spacer()
                    barButton("下一章", icon: "chevron.right") { goChapter(chapterIndex + 1) }
                    Spacer()
                    barButton("Aa", icon: "textformat.size") { showAa = true }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }

    private func barButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption2)
            }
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
        guard settings.pageTurnMode == .tapStep else {
            withAnimation(.easeInOut(duration: 0.2)) { showBars.toggle() }
            return
        }
        let zone = viewWidth * CGFloat(settings.tapZoneRatio)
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

    /// 朗读本章：标题+段落先过滤再切句，逐句合成播放
    private func playChapter() {
        guard let chapter, !chapter.paragraphs.isEmpty else { return }
        let raw = ([chapter.title] + chapter.paragraphs).joined(separator: "\n")
        let filtered = FilterPipeline.apply(raw, rules: store.filterRules).text
        let sentences = filtered.components(separatedBy: "\n")
            .flatMap { SentenceSplitter.split($0) }
        ttsPlayer.play(sentences: sentences, settings: store.ttsSettings)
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
