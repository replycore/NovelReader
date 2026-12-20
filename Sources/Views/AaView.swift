import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Aa 阅读自定义面板内容（第六波，D-38 改阅读页内悬浮卡片）：
/// 排版/颜色/背景图/字体导入/页眉页脚/翻页/预设/每书独立设置。
/// draft 实时写回 store，正文立即生效。外壳（拖拽条/标题/关闭/
/// 高度/层级）由 ReaderView 的悬浮面板负责，本视图只是表单本体，
/// 不再自带 NavigationStack/sheet，面板外正文可见可操作。
struct AaView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var fontDownloads = FontDownloadManager.shared
    /// 从阅读页打开时传入；nil 表示改全局设置
    var book: Book?

    @State private var draft = ReaderSettings()
    @State private var loaded = false
    @State private var presetName = ""
    @State private var showSavePreset = false
    @State private var photoItem: PhotosPickerItem?
    @State private var importMode: ImportMode?
    @State private var errorMessage: String?
    @State private var showResetConfirm = false

    private enum ImportMode: Identifiable {
        case font, background
        var id: Int { hashValue }
    }

    var body: some View {
            Form {
                if let book { perBookSection(book) }
                presetSection
                fontSection
                layoutSection
                themeSection
                backgroundSection
                headerFooterSection
                pageTurnSection
                readingSection
            }
            .denseSettingsForm()
            // 悬浮卡片底色由 ReaderView 按阅读主题给，表单自身不铺灰底
            .scrollContentBackground(.hidden)
            .onAppear {
                if !loaded {
                    draft = store.effectiveSettings(bookID: book?.id)
                    loaded = true
                }
            }
            .onChange(of: draft) { _, newValue in
                if loaded { store.setSettings(newValue, bookID: book?.id) }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        saveBackground(data: data)
                    } else {
                        errorMessage = "读不到这张图片，请换一张"
                    }
                    photoItem = nil
                }
            }
            .fileImporter(isPresented: Binding(
                get: { importMode != nil },
                set: { if !$0 { importMode = nil } }),
                allowedContentTypes: importMode == .font
                    ? [UTType(filenameExtension: "ttf") ?? .data,
                       UTType(filenameExtension: "otf") ?? .data]
                    : [.image]) { result in
                handleImport(result)
            }
            .confirmationDialog("恢复默认阅读设置？", isPresented: $showResetConfirm,
                                titleVisibility: .visible) {
                Button("恢复默认", role: .destructive) { draft = ReaderSettings() }
                Button("取消", role: .cancel) {}
            } message: {
                Text(book != nil && store.settingsResolver.isEnabled(bookID: book?.id)
                     ? "只重置本书的独立设置，全局与其他书不受影响。"
                     : "重置全局阅读设置（字体/排版/主题/翻页等全部回出厂默认）。")
            }
            .alert("保存预设", isPresented: $showSavePreset) {
                TextField("预设名", text: $presetName)
                Button("保存") {
                    let name = presetName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty {
                        store.readerPresets.append(ReaderPreset(name: name, settings: draft))
                    }
                    presetName = ""
                }
                Button("取消", role: .cancel) { presetName = "" }
            }
            .alert("出错了", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
    }

    // MARK: 每书独立 / 预设

    private func perBookSection(_ book: Book) -> some View {
        Section {
            Toggle("本书独立设置", isOn: Binding(
                get: { store.settingsResolver.isEnabled(bookID: book.id) },
                set: { enabled in
                    store.settingsResolver.setEnabled(enabled, bookID: book.id)
                    draft = store.effectiveSettings(bookID: book.id)
                }))
        } footer: {
            Text("开：本书单独存 Aa 设置；关：用全局。").font(.caption2)
        }
    }

    private var presetSection: some View {
        Section("预设") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReaderPreset.builtins) { preset in
                        Button(preset.name) { draft = preset.settings }
                            .buttonStyle(.bordered)
                    }
                    ForEach(store.readerPresets) { preset in
                        Button(preset.name) { draft = preset.settings }
                            .buttonStyle(.borderedProminent)
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.readerPresets.removeAll { $0.id == preset.id }
                                } label: { Label("删除预设", systemImage: "trash") }
                            }
                    }
                    Button {
                        showSavePreset = true
                    } label: {
                        Label("存预设", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) {
                        showResetConfirm = true
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: 字体与排版

    private var fontSection: some View {
        Section("字体") {
            // 字体标签云（D-41）：每项用该字体预览「字体」二字，
            // 宋/楷/圆为 iOS 可下载字体，未下载明示「需下载」，
            // 点选即触发按需下载，下载中/失败如实显示可重试
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReaderFont.allCases) { font in
                        fontChip(font)
                    }
                    ForEach(store.customFonts) { font in
                        customFontChip(font)
                    }
                    Button {
                        importMode = .font
                    } label: {
                        Label("导入", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("导入字体（ttf/otf）")
                }
            }
            if let status = selectedFontStatus {
                Text(status).font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(store.customFonts) { font in
                HStack {
                    Text(font.displayName).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("删除", role: .destructive) {
                        if draft.customFontName == font.postScriptName {
                            draft.customFontName = nil
                        }
                        store.deleteFont(font)
                    }
                    .font(.caption)
                }
            }
            Picker("字重", selection: $draft.fontWeight) {
                ForEach(ReaderFontWeight.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if draft.customFontName == nil,
               !draft.font.hasExactWeightFace(draft.fontWeight) {
                Text("\(draft.font.rawValue)无「\(draft.fontWeight.rawValue)」字重面，已用最接近的字面。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            // 导入字体单一字面、字重不生效明示（第十三波 D-52）
            if let notice = FontWeightNotice.notice(
                customFontName: draft.customFontName,
                weight: draft.fontWeight) {
                Text(notice)
                    .font(.caption2).foregroundStyle(.orange)
            }
            sliderRow("字号", value: $draft.fontSize, range: 14...30, format: "%.0f")
            sliderRow("字间距", value: $draft.letterSpacing, range: 0...4, format: "%.1f")
        }
    }

    private func fontChip(_ font: ReaderFont) -> some View {
        let selected = draft.customFontName == nil && draft.font == font
        let name = font.postScriptName(weight: draft.fontWeight)
        let available = font.isAvailable(weight: draft.fontWeight)
        let state = name.flatMap { fontDownloads.state(for: $0) }
        return Button {
            draft.font = font
            draft.customFontName = nil
            if let name, !available {
                fontDownloads.ensureDownloaded(postScriptName: name)
            }
        } label: {
            VStack(spacing: 2) {
                Text("字体")
                    .font(available ? font.font(size: 17) : .system(size: 17))
                Text(font.rawValue).font(.caption2)
                if name != nil, !available {
                    Text(state == .downloading ? "下载中…"
                         : state == .failed ? "下载失败，点重试"
                         : state == .timedOut ? "下载超时，点重试" : "需下载")
                        .font(.caption2)
                        .foregroundStyle(state == .failed
                                         || state == .timedOut
                                         ? .red : .secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18)
                                 : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func customFontChip(_ font: CustomFont) -> some View {
        let selected = draft.customFontName == font.postScriptName
        let available = UIFont(name: font.postScriptName, size: 12) != nil
        return Button {
            draft.customFontName = font.postScriptName
        } label: {
            VStack(spacing: 2) {
                Text("字体")
                    .font(available ? .custom(font.postScriptName, size: 17)
                                    : .system(size: 17))
                Text(font.displayName).font(.caption2).lineLimit(1)
                if !available {
                    Text("未生效").font(.caption2).foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18)
                                 : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    /// 当前选中字体的可用状态说明；可用时 nil 不占行
    private var selectedFontStatus: String? {
        if let custom = draft.customFontName {
            return UIFont(name: custom, size: 12) == nil
                ? "导入字体当前未生效（注册失效），正文暂用内置字体；删除后重新导入可恢复。"
                : nil
        }
        guard let name = draft.font.postScriptName(weight: draft.fontWeight),
              !draft.font.isAvailable(weight: draft.fontWeight) else { return nil }
        switch fontDownloads.state(for: name) {
        case .downloading:
            return "\(draft.font.rawValue)是系统可下载字体，正在下载（最长等 60 秒），完成后正文自动换上。"
        case .timedOut:
            return "\(draft.font.rawValue)下载超时（60 秒未完成），正文暂用黑体；检查网络后点字体标签重试。"
        case .failed:
            return "\(draft.font.rawValue)下载失败（需联网），正文暂用黑体；点字体标签重试。"
        case nil:
            return "\(draft.font.rawValue)是系统可下载字体，尚未下载，正文暂用黑体；点字体标签下载。"
        }
    }

    private var layoutSection: some View {
        Section("排版") {
            sliderRow("行距", value: $draft.lineSpacing, range: 0...20, format: "%.0f")
            sliderRow("段距", value: $draft.paragraphSpacing, range: 0...32, format: "%.0f")
            Toggle("段首空行", isOn: $draft.paragraphBlankLine)
            Picker("首行缩进", selection: $draft.firstLineIndent) {
                Text("无").tag(0)
                Text("1 字").tag(1)
                Text("2 字").tag(2)
            }
            .pickerStyle(.segmented)
            Picker("对齐", selection: $draft.alignment) {
                ForEach(ReaderAlignment.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            sliderRow("左右边距", value: $draft.horizontalMargin, range: 8...44, format: "%.0f")
            sliderRow("上下边距", value: $draft.verticalMargin, range: 0...60, format: "%.0f")
        }
    }

    // MARK: 主题与颜色

    private var themeSection: some View {
        Section("背景主题") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 8)], spacing: 8) {
                ForEach(ReaderTheme.all) { theme in
                    Button {
                        draft.themeName = theme.name
                        draft.useCustomColors = false
                        if theme.name != "纯黑" { draft.nightMode = false }
                        // 深色外观下手动点选浅色主题 = 明确不要自动
                        // 夜间，关跟随尊重手动选择（D-41）
                        if colorScheme == .dark, !theme.isDark {
                            draft.followAppearanceTheme = false
                        }
                    } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(theme.background)
                                .frame(height: 34)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(!draft.useCustomColors && draft.themeName == theme.name
                                                ? Color.accentColor : Color.gray.opacity(0.3),
                                                lineWidth: !draft.useCustomColors && draft.themeName == theme.name ? 2 : 1))
                                .overlay(Text("字").foregroundStyle(theme.text))
                            Text(theme.name).font(.caption2).foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Toggle("跟随外观自动夜间", isOn: $draft.followAppearanceTheme)
            Text("深色外观时阅读页自动纯黑，切回浅色恢复原主题；自定义颜色/背景图不受影响。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("自定义颜色", isOn: $draft.useCustomColors)
            if draft.useCustomColors {
                HStack {
                    ColorPicker("背景色", selection: colorBinding(\.customBackgroundHex),
                                supportsOpacity: false)
                    ColorPicker("文字色", selection: colorBinding(\.customTextHex),
                                supportsOpacity: false)
                }
            }
            sliderRow("亮度", value: $draft.brightness, range: 0.3...1, format: "%.2f")
            Toggle("夜间模式", isOn: Binding(
                get: { draft.nightMode },
                set: { on in
                    if on {
                        if draft.themeName != "纯黑" {
                            draft.preNightThemeName = draft.themeName
                        }
                        draft.themeName = "纯黑"
                        draft.useCustomColors = false
                        draft.nightMode = true
                    } else {
                        draft.themeName = draft.preNightThemeName ?? "米黄"
                        draft.nightMode = false
                    }
                }))
        }
    }

    private func colorBinding(_ keyPath: WritableKeyPath<ReaderSettings, String>) -> Binding<Color> {
        Binding(get: { Color(hex: draft[keyPath: keyPath]) },
                set: { draft[keyPath: keyPath] = $0.hexString })
    }

    // MARK: 背景图

    private var backgroundSection: some View {
        Section("背景图") {
            HStack(spacing: 16) {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label(draft.backgroundImageName == nil ? "从相册选图" : "换一张图",
                          systemImage: "photo")
                }
                Button {
                    importMode = .background
                } label: {
                    Label("从文件选图", systemImage: "folder")
                }
            }
            if draft.backgroundImageName != nil {
                sliderRow("不透明度", value: $draft.backgroundImageOpacity,
                          range: 0.05...1, format: "%.2f")
                Button("清除背景图", role: .destructive) {
                    if let name = draft.backgroundImageName {
                        store.deleteBackgroundImage(name: name)
                    }
                    draft.backgroundImageName = nil
                }
            }
        }
    }

    private func saveBackground(data: Data) {
        do {
            if let old = draft.backgroundImageName {
                store.deleteBackgroundImage(name: old)
            }
            draft.backgroundImageName = try store.saveBackgroundImage(data: data)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: 页眉页脚 / 翻页 / 阅读

    private var headerFooterSection: some View {
        Section("页眉页脚") {
            HStack(spacing: 16) {
                Toggle("页眉", isOn: $draft.headerEnabled)
                }
            if draft.headerEnabled {
                Picker("页眉内容", selection: $draft.headerContent) {
                    ForEach(HeaderFooterContent.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("页眉对齐", selection: $draft.headerAlignment) {
                    ForEach(HeaderFooterAlignment.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Toggle("页脚", isOn: $draft.footerEnabled)
            if draft.footerEnabled {
                Picker("页脚内容", selection: $draft.footerContent) {
                    ForEach(HeaderFooterContent.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("页脚对齐", selection: $draft.footerAlignment) {
                    ForEach(HeaderFooterAlignment.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                // 进度样式只作用于页脚（第十三波 D-52）：页脚
                // 关时不摆死开关，底部菜单百分比独立常显
                Picker("页脚进度样式", selection: $draft.progressStyle) {
                    ForEach(ProgressStyle.allCases) { Text($0.rawValue).tag($0) }
                }
            } else {
                Text("页脚关闭，页脚进度样式不显示；开启页脚后可调。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var pageTurnSection: some View {
        Section("翻页") {
            Picker("翻页模式", selection: $draft.pageTurnMode) {
                ForEach(PageTurnMode.allCases) { Text($0.rawValue).tag($0) }
            }
            if draft.pageTurnMode == .tapStep {
                sliderRow("点按区", value: $draft.tapZoneRatio, range: 0.2...0.45, format: "%.2f")
                // 点按动作自定义（第十一波）：三区各选，实时生效
                Picker("左区点按", selection: $draft.leftTapAction) {
                    ForEach(TapAction.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("中区点按", selection: $draft.centerTapAction) {
                    ForEach(TapAction.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("右区点按", selection: $draft.rightTapAction) {
                    ForEach(TapAction.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            Picker("翻页动画", selection: $draft.pageAnimation) {
                ForEach(PageAnimation.allCases) { Text($0.rawValue).tag($0) }
            }
            Text("滚动模式不播动画；仿真卷曲为近似效果。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var readingSection: some View {
        Section {
            HStack(spacing: 16) {
                Toggle("长按选词", isOn: $draft.textSelectionEnabled)
                Toggle("繁体显示", isOn: $draft.traditional)
                Toggle("自动阅读", isOn: $draft.autoScroll)
            }
            if draft.autoScroll {
                sliderRow("滚动速度", value: $draft.autoScrollSpeed, range: 10...80, format: "%.0f")
            }
        }
    }

    // MARK: 导入

    private func handleImport(_ result: Result<URL, Error>) {
        let mode = importMode
        importMode = nil
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                switch mode {
                case .font:
                    let font = try store.importFont(from: url)
                    draft.customFontName = font.postScriptName
                case .background:
                    saveBackground(data: try Data(contentsOf: url))
                case nil:
                    break
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, format: String) -> some View {
        HStack {
            Text(title).frame(width: 62, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue))
                .font(.caption2).monospacedDigit().frame(width: 34, alignment: .trailing)
        }
    }
}
