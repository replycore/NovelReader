import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Aa 阅读设置悬浮窗（D-71 改版）：顶部标签分区
/// 常规/大标题/正文/页面/小部件，一区一屏不长划；
/// 草稿模型——改动实时预览正文，保存才持久化生效，
/// 取消恢复原样。草稿由 ReaderView 持有并注入渲染，
/// 本视图只编辑绑定。外壳（拖拽/高度/层级）在 ReaderView。
struct AaView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var fontDownloads = FontDownloadManager.shared
    var book: Book?
    /// 打开时定位的分区（D-90 底栏翻页/主题入口直达）
    var initialTab: AaTab = .general
    /// 底栏菜单统一配色（D-112）：行卡/标签芯片同色系
    var palette: ReaderMenuPalette
    /// 草稿绑定（ReaderView 持有，改动即预览）
    @Binding var draft: ReaderSettings
    /// 打开面板时的生效设置（取消恢复/背景图记账基准）
    var original: ReaderSettings
    var perBookEnabled: Bool
    var onTogglePerBook: (Bool) -> Void
    var onSave: () -> Void
    var onCancel: () -> Void

    @State private var tab: AaTab = .general
    @State private var presetName = ""
    @State private var showSavePreset = false
    @State private var photoItem: PhotosPickerItem?
    @State private var importMode: ImportMode?
    @State private var errorMessage: String?
    @State private var showResetConfirm = false
    /// 本轮草稿期新存的背景图文件（保存/取消时清理记账）
    @State private var sessionBackgroundNames: Set<String> = []
    @State private var didSave = false

    enum AaTab: String, CaseIterable, Identifiable {
        case general = "常规", title = "大标题", body = "正文"
        case page = "页面", theme = "主题", widget = "小部件"
        var id: String { rawValue }
    }

    private enum ImportMode: Identifiable {
        case font, background
        var id: Int { hashValue }
    }

    var body: some View {
        // 内容/呈现修饰符拆分（CI 类型检查超时预防），行为零变化
        aaPresentationModifiers(aaContent)
    }

    private var aaContent: some View {
            VStack(spacing: 0) {
                tabBar
                Form {
                    switch tab {
                    case .general: generalTab
                    case .title: titleTab
                    case .body: bodyTab
                    case .page: pageTab
                    case .theme: themeTab
                    case .widget: widgetTab
                    }
                }
                .denseSettingsForm()
                .readerMenuList(palette)
                .scrollIndicators(.visible)
                footerBar
            }
    }

    private func aaPresentationModifiers<Content: View>(_ content: Content) -> some View {
        content
            .onAppear { tab = initialTab }
            .onDisappear {
                // 未保存关闭（取消/X/拖拽/点外）：删本轮新图，
                // 原背景文件未动，恢复原样（D-71）
                if !didSave {
                    for name in sessionBackgroundNames {
                        store.deleteBackgroundImage(name: name)
                    }
                }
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
                Text("只改草稿预览，点保存才生效；取消恢复原样。")
            }
            .alert("保存预设", isPresented: $showSavePreset) {
                TextField("预设名", text: $presetName)
                Button("保存") {
                    let name = presetName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty {
                        store.readerPresets.append(
                            ReaderPreset(name: name, settings: draft))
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

    /// 顶部标签：五区切换，不在一页长划
    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(AaTab.allCases) { item in
                Button(item.rawValue) { tab = item }
                    .font(.subheadline.weight(tab == item ? .bold : .regular))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(tab == item
                                ? Color.accentColor.opacity(0.20)
                                : palette.chip,
                                in: Capsule())
                    .foregroundStyle(palette.foreground)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    /// 底部取消/导出/保存：保存才持久化，取消恢复原样
    private var footerBar: some View {
        HStack(spacing: 12) {
            Button("取消", role: .cancel) { cancel() }
                .buttonStyle(.bordered)
            ShareLink(item: exportedJSON) {
                Text("导出")
            }
            .buttonStyle(.bordered)
            Spacer()
            if draft != original {
                Text("未保存").font(.caption2).foregroundStyle(.orange)
            }
            Button("保存") { save() }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .tint(palette.foreground)
    }

    private var exportedJSON: String {
        guard let data = try? JSONEncoder().encode(draft),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    private func save() {
        // 背景图记账收尾：删被替换/清除的旧图与未采用的新图
        if let old = original.backgroundImageName,
           old != draft.backgroundImageName {
            store.deleteBackgroundImage(name: old)
        }
        for name in sessionBackgroundNames
        where name != draft.backgroundImageName {
            store.deleteBackgroundImage(name: name)
        }
        didSave = true
        onSave()
    }

    private func cancel() { onCancel() }

    // MARK: 五个分区

    @ViewBuilder
    private var generalTab: some View {
        if let book { perBookSection(book) }
        Section("常规") {
            HStack {
                Text("名称")
                Spacer()
                TextField("布局名", text: $draft.layoutName)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 160)
            }
            Toggle("状态栏常显", isOn: $draft.statusBarAlwaysVisible)
            Text("关：菜单隐藏时状态栏一并隐藏；菜单/Aa 打开时照常显示。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .readerMenuRow(palette)
        fontSection
        presetSection
    }

    /// 背景主题页（D-90）：主题色板+自定义字体/背景
    /// 颜色选择器+各自亮度+背景图，草稿实时预览
    @ViewBuilder
    private var themeTab: some View {
        themeSection
        backgroundSection
    }

    @ViewBuilder
    private var titleTab: some View {
        Section("大标题") {
            Text("每章第一页最前面显示的标题。")
                .font(.caption2).foregroundStyle(.secondary)
            Toggle("首页显示标题", isOn: $draft.showChapterTitle)
            Picker("标题对齐", selection: $draft.titleAlignment) {
                ForEach(HeaderFooterAlignment.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
            .pickerStyle(.segmented)
            sliderRow("上边距", value: $draft.titleTopMargin,
                      range: 0...80, format: "%.0f")
            sliderRow("正文距", value: $draft.titleBodySpacing,
                      range: 0...60, format: "%.1f")
            sliderRow("段间距", value: $draft.titleParagraphSpacing,
                      range: 0...40, format: "%.1f")
        }
        .readerMenuRow(palette)
    }

    @ViewBuilder
    private var bodyTab: some View {
        Section("正文") {
            sliderRow("字号", value: $draft.fontSize,
                      range: 14...30, format: "%.0f", step: 1)
            sliderRow("加粗", value: $draft.boldAmount,
                      range: 0...1, format: "%.1f")
            sliderRow("字间距", value: $draft.letterSpacing,
                      range: 0...4, format: "%.1f")
        }
        .readerMenuRow(palette)
        layoutSection
    }

    @ViewBuilder
    private var pageTab: some View {
        Section("页面排版") {
            Picker("排版方式", selection: $draft.pageLayoutMode) {
                ForEach(PageLayoutMode.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("横屏时自动启用双页",
                   isOn: $draft.landscapeAutoDoublePage)
            Toggle("双页线", isOn: $draft.doublePageLineEnabled)
            sliderRow("页间距", value: $draft.doublePageGap,
                      range: 0...80, format: "%.0f")
            sliderRow("线宽", value: $draft.doublePageLineWidth,
                      range: 0...4, format: "%.1f")
            sliderRow("线高", value: $draft.doublePageLineHeightRatio,
                      range: 0...1, format: "%.1f")
            sliderRow("深浅", value: $draft.doublePageLineOpacity,
                      range: 0...1, format: "%.1f")
            Text("双页为左右两栏（左栏先读），横屏自动双页在单页模式下生效。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .readerMenuRow(palette)
        pageTurnSection
        readingSection
    }

    @ViewBuilder
    private var widgetTab: some View {
        Section("小部件") {
            Toggle("显示小标题", isOn: $draft.widgetTitleEnabled)
            sliderRow("字号", value: $draft.widgetFontSize,
                      range: 8...24, format: "%.0f", step: 1)
        }
        .readerMenuRow(palette)
        Section("小标题") {
            Text("阅读界面小标题位置。")
                .font(.caption2).foregroundStyle(.secondary)
            Picker("位置", selection: $draft.widgetTitlePosition) {
                ForEach(WidgetTitlePosition.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
            sliderRow("水平偏移", value: $draft.widgetOffsetX,
                      range: -60...60, format: "%.0f")
            sliderRow("垂直偏移", value: $draft.widgetOffsetY,
                      range: -60...60, format: "%.0f")
            Picker("标题内容", selection: $draft.widgetTitleContent) {
                ForEach(WidgetTitleContent.allCases) {
                    Text($0.rawValue).tag($0)
                }
            }
        }
        .readerMenuRow(palette)
        headerFooterSection
    }

    // MARK: 每书独立 / 预设

    private func perBookSection(_ book: Book) -> some View {
        Section {
            Toggle("本书独立设置", isOn: Binding(
                get: { perBookEnabled },
                set: { onTogglePerBook($0) }))
        } footer: {
            Text("开：本书单独存 Aa 设置；关：用全局。").font(.caption2)
        }
        .readerMenuRow(palette)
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
                        presetName = draft.layoutName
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
        .readerMenuRow(palette)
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
        }
        .readerMenuRow(palette)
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
                                 : palette.chip,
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
                                 : palette.chip,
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
        Section("正文排版") {
            sliderRow("行间距", value: $draft.lineSpacing, range: 0...20, format: "%.1f")
            sliderRow("段间距", value: $draft.paragraphSpacing, range: 0...32, format: "%.1f")
            Toggle("段首空行", isOn: $draft.paragraphBlankLine)
            sliderRow("缩进", value: Binding(
                get: { Double(draft.firstLineIndent) },
                set: { draft.firstLineIndent = Int($0.rounded()) }),
                range: 0...2, format: "%.0f")
            Picker("对齐", selection: $draft.alignment) {
                ForEach(ReaderAlignment.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            sliderRow("左右边距", value: $draft.horizontalMargin, range: 8...44, format: "%.0f")
            sliderRow("上下边距", value: $draft.verticalMargin, range: 0...60, format: "%.0f")
        }
        .readerMenuRow(palette)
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
            Toggle("自定义颜色", isOn: Binding(
                get: { draft.useCustomColors },
                set: { on in
                    if on, !draft.useCustomColors {
                        // 以当前主题色为起点，不跳色
                        draft.customBackgroundHex = draft.theme.background.hexString
                        draft.customTextHex = draft.theme.text.hexString
                    }
                    draft.useCustomColors = on
                }))
            // 颜色选择器常显（D-90）：选色即启用自定义，
            // 未启用时显示当前主题色
            ColorPicker("字体颜色", selection: customColorBinding(
                \.customTextHex, fallback: draft.theme.text),
                        supportsOpacity: false)
            sliderRow("字体亮度", value: $draft.textBrightness,
                      range: 0.3...1, format: "%.2f")
            ColorPicker("背景颜色", selection: customColorBinding(
                \.customBackgroundHex, fallback: draft.theme.background),
                        supportsOpacity: false)
            sliderRow("背景亮度", value: $draft.backgroundBrightness,
                      range: 0.3...1, format: "%.2f")
            sliderRow("整体亮度", value: $draft.brightness, range: 0.3...1, format: "%.2f")
            Text("字体/背景亮度按比例压暗各自颜色，与整体亮度叠加；改动实时预览，保存生效。")
                .font(.caption2).foregroundStyle(.secondary)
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
        .readerMenuRow(palette)
    }

    /// 自定义色绑定（D-90）：未启用显示主题色，
    /// 选色即写入并启用自定义
    private func customColorBinding(
        _ keyPath: WritableKeyPath<ReaderSettings, String>,
        fallback: Color) -> Binding<Color> {
        Binding(get: { draft.useCustomColors
                    ? Color(hex: draft[keyPath: keyPath]) : fallback },
                set: { draft[keyPath: keyPath] = $0.hexString
                       draft.useCustomColors = true })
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
                    // 只改草稿，文件保存时才删（取消可恢复）
                    draft.backgroundImageName = nil
                }
            }
        }
        .readerMenuRow(palette)
    }

    private func saveBackground(data: Data) {
        do {
            // 草稿期不删旧图（D-71）：取消要能恢复原背景，
            // 新图文件先记账，保存时删被替换的旧图、
            // 取消时删本轮新图
            let name = try store.saveBackgroundImage(data: data)
            sessionBackgroundNames.insert(name)
            draft.backgroundImageName = name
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
                if !FooterProgressDedup.showsContentText(
                    content: draft.footerContent, style: draft.progressStyle) {
                    Text("页脚内容与进度样式都是百分比，只显示一个。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("页脚关闭，页脚进度样式不显示；开启页脚后可调。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .readerMenuRow(palette)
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
            Text("滚动模式不播动画；仿真卷曲为系统真卷页，左右滑动或点按边缘翻页，中央点按显隐菜单。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .readerMenuRow(palette)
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
        .readerMenuRow(palette)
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
                           range: ClosedRange<Double>, format: String,
                           step: Double? = nil) -> some View {
        HStack {
            Text(title).frame(width: 72, alignment: .leading)
            if let step {
                Slider(value: value, in: range, step: step)
            } else {
                Slider(value: value, in: range)
            }
            Text(String(format: format, value.wrappedValue))
                .font(.caption2).monospacedDigit().frame(width: 34, alignment: .trailing)
        }
    }
}
