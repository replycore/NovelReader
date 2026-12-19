import Combine
import SwiftUI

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

    private let autoScrollTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    init(book: Book) {
        self.book = book
        _chapterIndex = State(initialValue: book.currentChapter)
    }

    private var settings: ReaderSettings { store.readerSettings }
    private var chapter: Chapter? {
        chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
    }

    var body: some View {
        ZStack {
            settings.theme.background.ignoresSafeArea()
            content
            if showBars { topBar; bottomBar }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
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
        .sheet(isPresented: $showAa) { AaView() }
        .sheet(isPresented: $showTTS) {
            TTSView(chapter: chapter) { playChapter() }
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
                VStack(alignment: .leading, spacing: settings.paragraphSpacing) {
                    Text(display(chapter.title))
                        .font(.title3.bold())
                        .foregroundStyle(settings.theme.text)
                        .padding(.bottom, 6)
                    ForEach(Array(chapter.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                        paragraphText(paragraph)
                            .id(index)
                    }
                    chapterNavButtons
                        .padding(.top, 24)
                }
                .padding(.horizontal, settings.margin)
                .padding(.vertical, 70)
            }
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

    /// 段落渲染：当前朗读句高亮（按句文本匹配，过滤后句子与原文一致时命中）
    private func paragraphText(_ paragraph: String) -> some View {
        let displayText = display(paragraph)
        var attributed = AttributedString(displayText)
        if ttsPlayer.isActive,
           ttsPlayer.sentences.indices.contains(ttsPlayer.currentSentenceIndex) {
            let current = display(ttsPlayer.sentences[ttsPlayer.currentSentenceIndex])
            if let range = attributed.range(of: current) {
                attributed[range].backgroundColor = Color.yellow.opacity(0.45)
            }
        }
        return Text(attributed)
            .font(settings.font.font(size: settings.fontSize))
            .foregroundStyle(settings.theme.text)
            .lineSpacing(settings.lineSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        let third = viewWidth / 3
        if x < third {
            pageStep(-1)
        } else if x > third * 2 {
            pageStep(1)
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { showBars.toggle() }
        }
    }

    /// 翻页：段落步进约一屏（8 段）；到界换章
    private func pageStep(_ direction: Int) {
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
