import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 网络搜封面（D-58）：按书名（可改关键词）搜图，网格点选
/// 下载原图。所有格式含 TXT 都可设封面，入口在编辑页。
struct CoverSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [CoverSearchResult] = []
    @State private var isSearching = false
    @State private var downloadingID: String?
    @State private var errorMessage: String?
    @State private var workTask: Task<Void, Never>?
    let onPick: (Data) -> Void

    init(initialQuery: String, onPick: @escaping (Data) -> Void) {
        _query = State(initialValue: initialQuery)
        self.onPick = onPick
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("书名或关键词", text: $query)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { search() }
                    Button("搜索") { search() }
                        .disabled(isSearching
                                  || query.trimmingCharacters(
                                    in: .whitespaces).isEmpty)
                }
                .padding(12)
                Divider()
                content
            }
            .navigationTitle("网络搜索封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task { search() }
            .onDisappear { workTask?.cancel() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isSearching {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在搜图…").font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView {
                Label("搜图失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { search() }
            }
        } else if results.isEmpty {
            ContentUnavailableView {
                Label("暂无结果", systemImage: "photo.on.rectangle")
            } description: {
                Text("换个关键词再搜。图片来自 Bing / 360 图片 / "
                     + "Openverse / Wikimedia Commons。")
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100),
                                              spacing: 10)],
                          spacing: 10) {
                    ForEach(results) { result in
                        Button { pick(result) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ZStack {
                                    AsyncImage(url: result.thumbnailURL) {
                                        phase in
                                        switch phase {
                                        case .success(let image):
                                            image.resizable()
                                                .scaledToFill()
                                        case .failure:
                                            Image(systemName: "photo")
                                                .foregroundStyle(.tertiary)
                                        default:
                                            ProgressView()
                                                .controlSize(.small)
                                        }
                                    }
                                    .frame(width: 100, height: 140)
                                    .clipShape(RoundedRectangle(
                                        cornerRadius: 8))
                                    if downloadingID == result.id {
                                        ProgressView()
                                            .padding(8)
                                            .background(.regularMaterial,
                                                        in: Circle())
                                    }
                                }
                                Text(result.title.isEmpty
                                     ? result.source : result.title)
                                    .font(.caption2).lineLimit(1)
                                    .foregroundStyle(.primary)
                                Text(result.source)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(downloadingID != nil)
                    }
                }
                .padding(12)
            }
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isSearching else { return }
        isSearching = true
        errorMessage = nil
        workTask?.cancel()
        workTask = Task {
            do {
                results = try await CoverSearchService.search(query: text)
            } catch {
                results = []
                errorMessage = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func pick(_ result: CoverSearchResult) {
        downloadingID = result.id
        workTask?.cancel()
        workTask = Task {
            do {
                let data = try await CoverSearchService.downloadCover(
                    from: result.imageURL)
                // onPick 已由编辑页关本 sheet 并接续裁剪，
                // 再 dismiss 会误关编辑页（审计 D-61）
                onPick(data)
            } catch {
                errorMessage = error.localizedDescription
            }
            downloadingID = nil
        }
    }
}

/// 封面裁剪调整（D-58）：固定封面比例框，拖动定位置、
/// 双指或滑杆缩放，确认后按原图坐标裁出 JPEG。
struct CoverCropView: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    let onConfirm: (Data) -> Void

    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    @State private var pinchStart: CGFloat = 1

    private let frameSize = CGSize(width: 280,
                                   height: 280 / CoverCropLogic.aspect)

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                ZStack {
                    Color.black.opacity(0.85)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: frameSize.width,
                               height: frameSize.height)
                        .scaleEffect(zoom)
                        .offset(CoverCropLogic.clampedOffset(
                            offset, imageSize: image.size,
                            frameSize: frameSize, zoom: zoom))
                }
                .frame(width: frameSize.width, height: frameSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            offset = CGSize(
                                width: dragStart.width
                                    + value.translation.width,
                                height: dragStart.height
                                    + value.translation.height)
                        }
                        .onEnded { _ in
                            offset = CoverCropLogic.clampedOffset(
                                offset, imageSize: image.size,
                                frameSize: frameSize, zoom: zoom)
                            dragStart = offset
                        })
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            zoom = min(max(pinchStart
                                           * value.magnification, 1), 4)
                            offset = CoverCropLogic.clampedOffset(
                                offset, imageSize: image.size,
                                frameSize: frameSize, zoom: zoom)
                            dragStart = offset
                        }
                        .onEnded { _ in pinchStart = zoom })
                HStack(spacing: 10) {
                    Image(systemName: "minus.magnifyingglass")
                        .foregroundStyle(.secondary)
                    Slider(value: $zoom, in: 1...4) { editing in
                        if !editing {
                            pinchStart = zoom
                            offset = CoverCropLogic.clampedOffset(
                                offset, imageSize: image.size,
                                frameSize: frameSize, zoom: zoom)
                            dragStart = offset
                        }
                    }
                    Image(systemName: "plus.magnifyingglass")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)
                Text("拖动调整位置，双指或滑杆缩放，框内即封面区域")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.top, 20)
            .navigationTitle("调整封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认裁剪") {
                        if let data = croppedData() {
                            onConfirm(data)
                        }
                        dismiss()
                    }
                }
            }
        }
    }

    /// 按裁剪矩形从原图裁出 JPEG。先把方向烘焙进像素，
    /// 避免 EXIF 方向导致裁剪坐标错位。
    private func croppedData() -> Data? {
        let normalized = UIGraphicsImageRenderer(size: image.size)
            .image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        guard let cgImage = normalized.cgImage else { return nil }
        let pixelSize = CGSize(width: cgImage.width,
                               height: cgImage.height)
        // image.size 是点尺寸（scale 影响），裁剪矩形按像素算
        let rect = CoverCropLogic.cropRect(
            imageSize: pixelSize, frameSize: frameSize,
            zoom: zoom, offset: offset)
        guard let cropped = cgImage.cropping(to: rect) else {
            return nil
        }
        return UIImage(cgImage: cropped)
            .jpegData(compressionQuality: 0.9)
    }
}


/// 相册选图（D-59）：作为单 sheet 内容呈现的 PHPicker，
/// 不再用 photosPicker 修饰符与其它呈现修饰叠同一视图
/// （真机实证会串开）。选图回调 Data，取消回调 nil。
struct PhotoPickerSheet: UIViewControllerRepresentable {
    let onPick: (Data?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context)
        -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (Data?) -> Void
        init(onPick: @escaping (Data?) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController,
                    didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider,
                  provider.hasItemConformingToTypeIdentifier(
                    UTType.image.identifier) else {
                onPick(nil)
                return
            }
            provider.loadDataRepresentation(
                forTypeIdentifier: UTType.image.identifier) {
                [onPick] data, _ in
                DispatchQueue.main.async { onPick(data) }
            }
        }
    }
}

/// 文件选图（D-59）：同上，UIDocumentPicker 作为单 sheet
/// 内容呈现。asCopy 拷贝到临时文件后读 Data，取消回调 nil。
struct DocumentPickerSheet: UIViewControllerRepresentable {
    let onPick: (Data?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context)
        -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(
        _ uiViewController: UIDocumentPickerViewController,
        context: Context) {}

    final class Coordinator: NSObject,
        UIDocumentPickerDelegate {
        let onPick: (Data?) -> Void
        init(onPick: @escaping (Data?) -> Void) { self.onPick = onPick }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]) {
            onPick(urls.first.flatMap { try? Data(contentsOf: $0) })
        }

        func documentPickerWasCancelled(
            _ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}
