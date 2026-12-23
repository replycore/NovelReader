import SwiftUI

/// 封面编辑动作（D-58）：保持原样 / 换新图 / 恢复默认色块。
enum CoverEditAction {
    case keep
    case replace(Data)
    case remove
}

/// 书籍信息编辑结果：书名/作者已去首尾空白，书名保证非空
/// （编辑页保存钮在空名时禁用，store 层再兜底校验）。
struct BookInfoEditResult {
    var title: String
    var author: String
    var groupID: UUID?
    var cover: CoverEditAction
}

/// 书籍信息编辑页（D-58）：导入确认与已导入长按共用同一页。
/// 书名/作者/封面（预览/相册/文件/网络搜索换图/裁剪调整/恢复默认，
/// 所有格式含 TXT 都可设）/分组。
/// 导入模式多出跳过此本/全部直接导入/取消全部，不卡批量流程。
struct BookInfoEditorView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    let book: Book
    /// true=导入确认（尚未入架）；false=已导入编辑
    let isImport: Bool
    /// 批量导入队列文案，如「待确认 2 / 5 本」
    var queueText: String? = nil
    let onSave: (BookInfoEditResult) -> Void
    var onSkip: (() -> Void)? = nil
    var onImportAllRemaining: ((BookInfoEditResult) -> Void)? = nil
    var onCancelAll: (() -> Void)? = nil

    @State private var title: String
    @State private var author: String
    @State private var groupID: UUID?
    @State private var coverAction: CoverEditAction = .keep
    /// 封面四路呈现（相册/文件/搜图/裁剪）单 sheet 枚举
    /// （D-59）：旧实现 photosPicker+fileImporter+双 sheet
    /// 四个呈现修饰叠同一视图，真机实证任一按钮都先弹
    /// 相册、关掉后排队的搜图自动弹出。改单 sheet(item:)
    /// 后三路各开各的，取消不串开。
    @State private var activeCoverSheet: CoverSheet?
    /// 待裁剪原图（相册/文件/网络三路选图后先进裁剪调整）
    @State private var cropSourceData: Data?
    /// 选图 sheet 关闭后接续弹裁剪（onDismiss 触发）。
    /// 待裁剪数据随 pending 一起带（D-83）：旧实现裁剪
    /// sheet 内容读另一个 @State cropSourceData，该值与
    /// 关 sheet 同一事务写入，onDismiss 重弹时内容按旧
    /// 快照求值读到 nil，if-let 落空整屏空白（真机录屏
    /// 实证）。数据改由 sheet item 本身携带，不再依赖
    /// 跨呈现的状态快照。
    @State private var pendingCropData: Data?
    @State private var errorMessage: String?

    enum CoverSheet: Identifiable {
        case photo, file, search
        /// 裁剪数据随 item 携带（D-83），内容不读外部状态
        case crop(Data)
        var id: String {
            switch self {
            case .photo: return "photo"
            case .file: return "file"
            case .search: return "search"
            case .crop: return "crop"
            }
        }
    }

    init(book: Book, isImport: Bool, queueText: String? = nil,
         onSave: @escaping (BookInfoEditResult) -> Void,
         onSkip: (() -> Void)? = nil,
         onImportAllRemaining: ((BookInfoEditResult) -> Void)? = nil,
         onCancelAll: (() -> Void)? = nil) {
        self.book = book
        self.isImport = isImport
        self.queueText = queueText
        self.onSave = onSave
        self.onSkip = onSkip
        self.onImportAllRemaining = onImportAllRemaining
        self.onCancelAll = onCancelAll
        _title = State(initialValue: book.title)
        _author = State(initialValue: book.author)
        _groupID = State(initialValue: book.groupID)
    }

    private var result: BookInfoEditResult {
        BookInfoEditResult(
            title: BookInfoEditLogic.normalizedTitle(title) ?? "",
            author: BookInfoEditLogic.normalizedAuthor(author),
            groupID: groupID, cover: coverAction)
    }

    private var canSave: Bool {
        BookInfoEditLogic.normalizedTitle(title) != nil
    }

    /// 预览用书：标题随输入实时变（色块封面跟书名），
    /// 换图/恢复默认时不再读旧自定义封面。
    private var previewBook: Book {
        var preview = book
        preview.title = title.isEmpty ? book.title : title
        switch coverAction {
        case .keep:
            break
        case .replace, .remove:
            preview.customCoverFileName = nil
        }
        return preview
    }

    var body: some View {
        // 分区拆分（CI 类型检查超时预防），行为零变化
        NavigationStack {
            bookInfoModifiers(bookInfoForm)
        }
    }

    private var bookInfoForm: some View {
        Form {
            coverSection
            bookInfoSection
            importActionsSection
        }
    }

    private var coverSection: some View {
        Section("封面") {
            HStack(alignment: .top, spacing: 16) {
                coverPreview
                VStack(alignment: .leading, spacing: 10) {
                    Button { activeCoverSheet = .photo } label: {
                        Label("从相册换封面", systemImage: "photo")
                    }
                    Button { activeCoverSheet = .file } label: {
                        Label("从文件换封面", systemImage: "doc")
                    }
                    Button { activeCoverSheet = .search } label: {
                        Label("网络搜索封面",
                              systemImage: "magnifyingglass")
                    }
                    if case .replace = coverAction,
                       let cropSourceData {
                        Button {
                            activeCoverSheet = .crop(cropSourceData)
                        } label: {
                            Label("调整裁剪",
                                  systemImage: "crop")
                        }
                    }
                    if hasCustomCover {
                        Button(role: .destructive) {
                            coverAction = .remove
                        } label: {
                            Label("恢复默认封面",
                                  systemImage: "arrow.uturn.backward")
                        }
                    }
                    Text(coverStatusText)
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    private var bookInfoSection: some View {
        Section("书籍信息") {
            TextField("书名", text: $title)
                .autocorrectionDisabled()
            TextField("作者（可空）", text: $author)
                .autocorrectionDisabled()
            Picker("分组", selection: $groupID) {
                Text("未分组").tag(UUID?.none)
                ForEach(store.groups) { group in
                    Text(group.name).tag(UUID?.some(group.id))
                }
            }
            Text("\(book.formatLabel) · \(book.totalChapters) 章"
                 + (queueText.map { " · \($0)" } ?? ""))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var importActionsSection: some View {
        if isImport {
            Section {
                if let onImportAllRemaining {
                    Button {
                        onImportAllRemaining(result)
                        dismiss()
                    } label: {
                        Label("全部直接导入（不再逐本确认）",
                              systemImage: "tray.and.arrow.down")
                    }
                    .disabled(!canSave)
                }
                if let onSkip {
                    Button {
                        onSkip()
                        // 队列还有下一本时 sheet 内容靠 id
                        // 切换重建，不 dismiss
                    } label: {
                        Label("跳过此本", systemImage: "forward")
                    }
                }
                if let onCancelAll {
                    Button(role: .destructive) {
                        onCancelAll()
                        dismiss()
                    } label: {
                        Label("取消全部导入", systemImage: "xmark")
                    }
                }
            } footer: {
                Text("确认导入前可改书名、作者、封面与分组；"
                     + "取消/跳过的书不会入架。")
            }
        }
    }

    private func bookInfoModifiers<Content: View>(_ content: Content) -> some View {
        content
                .denseSettingsForm()
                .navigationTitle(isImport ? "确认导入" : "编辑书籍信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isImport ? "跳过" : "取消") {
                            if isImport { onSkip?() } else { dismiss() }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isImport ? "确认导入" : "保存") {
                            onSave(result)
                            if !isImport { dismiss() }
                        }
                        .disabled(!canSave)
                    }
                }
                .sheet(item: $activeCoverSheet, onDismiss: {
                    if let pendingCropData {
                        self.pendingCropData = nil
                        activeCoverSheet = .crop(pendingCropData)
                    }
                }) { sheet in
                    coverSheetContent(sheet)
                }
                .alert("封面", isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } })) {
                    Button("好", role: .cancel) { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? "")
                }
    }

    @ViewBuilder
    private func coverSheetContent(_ sheet: CoverSheet) -> some View {
            switch sheet {
            case .photo:
                PhotoPickerSheet { data in
                    handlePickedCover(data)
                }
            case .file:
                DocumentPickerSheet { data in
                    handlePickedCover(data)
                }
            case .search:
                CoverSearchView(
                    initialQuery: [title, author]
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")) { data in
                    handlePickedCover(data)
                }
                .appAppearance()
            case .crop(let data):
                if let image = UIImage(data: data) {
                    CoverCropView(image: image) { cropped in
                        coverAction = .replace(cropped)
                    }
                    .appAppearance()
                } else {
                    // 永不空白 sheet：解码失败明示并可关闭
                    ContentUnavailableView {
                        Label("图片无法读取",
                              systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text("这张图片无法解码，请换一张。")
                    } actions: {
                        Button("关闭") { activeCoverSheet = nil }
                    }
                    .appAppearance()
                }
            }
    }

    private var hasCustomCover: Bool {
        switch coverAction {
        case .replace: return true
        case .remove: return false
        case .keep: return book.customCoverFileName != nil
        }
    }

    private var coverStatusText: String {
        switch coverAction {
        case .keep:
            return book.customCoverFileName == nil
                ? "当前为默认色块封面" : "当前为自定义封面"
        case .replace:
            return "已选新封面，保存后生效"
        case .remove:
            return "将恢复默认色块封面"
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        if case .replace(let data) = coverAction,
           let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 84, height: 118)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        } else {
            CoverView(book: previewBook, width: 84, height: 118)
        }
    }

    /// 三路选图统一入口：校验可读后关当前 sheet，
    /// onDismiss 接续弹裁剪；取消选图（data 为 nil）只关
    /// sheet 不串开其它路；取消裁剪保留原封面。
    private func handlePickedCover(_ data: Data?) {
        guard let data else {
            activeCoverSheet = nil
            return
        }
        guard UIImage(data: data) != nil else {
            activeCoverSheet = nil
            errorMessage = "这不是可读的图片，请换一张"
            return
        }
        cropSourceData = data
        pendingCropData = data
        activeCoverSheet = nil
    }
}
