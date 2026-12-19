import SwiftUI
import UniformTypeIdentifiers

/// 单首页（无底部 Tab）：左上＋导入、右上设置、搜索、继续阅读、统计、筛选、书架网格。
struct HomeView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.colorScheme) private var colorScheme

    // 深色配色（D-41）：底/卡片/chip 按外观双色，文字走语义色，
    // 杜绝 D-33 前的浅底白字
    private var pageBackground: Color {
        colorScheme == .dark ? Color(red: 0.07, green: 0.08, blue: 0.07)
                             : Color(red: 0.97, green: 0.95, blue: 0.91)
    }
    private var cardBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.75)
    }
    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.35, green: 0.75, blue: 0.60)
                             : Color(red: 0.13, green: 0.42, blue: 0.33)
    }
    @State private var searchText = ""
    @State private var selectedFormat: String? = nil
    @State private var showImporter = false
    @State private var showSettings = false
    @State private var importError: String?

    private var importTypes: [UTType] {
        BookFormat.allImportable.compactMap { UTType(filenameExtension: $0) }
    }

    private var formatsPresent: [String] {
        Array(Set(store.books.map(\.format))).sorted()
    }

    private var filteredBooks: [Book] {
        let filtered = store.books.filter { book in
            (selectedFormat == nil || book.format == selectedFormat)
                && (searchText.isEmpty
                    || book.title.localizedCaseInsensitiveContains(searchText)
                    || book.author.localizedCaseInsensitiveContains(searchText))
        }
        switch store.shelfSettings.sort {
        case .recent:
            return filtered.sorted {
                ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast)
            }
        case .title:
            return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .added:
            return filtered.sorted { $0.addedAt > $1.addedAt }
        }
    }

    /// 书架自定义工具行（第六波）：布局/排序/封面大小，持久化
    private var shelfToolbar: some View {
        HStack(spacing: 14) {
            Picker("布局", selection: $store.shelfSettings.layout) {
                Image(systemName: "square.grid.2x2").tag(ShelfLayout.grid)
                Image(systemName: "list.bullet").tag(ShelfLayout.list)
            }
            .pickerStyle(.segmented)
            .frame(width: 110)
            Menu {
                Picker("排序", selection: $store.shelfSettings.sort) {
                    ForEach(ShelfSort.allCases) { Text($0.rawValue).tag($0) }
                }
            } label: {
                Label(store.shelfSettings.sort.rawValue, systemImage: "arrow.up.arrow.down")
                    .font(.subheadline)
            }
            if store.shelfSettings.layout == .grid {
                Menu {
                    Picker("封面大小", selection: $store.shelfSettings.coverSize) {
                        ForEach(CoverSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("封面\(store.shelfSettings.coverSize.rawValue)",
                          systemImage: "rectangle.on.rectangle")
                        .font(.subheadline)
                }
            }
            Spacer()
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    searchField
                    if let current = store.continueReading, searchText.isEmpty, selectedFormat == nil {
                        continueCard(current)
                    }
                    statsRow
                    formatChips
                    shelfToolbar
                    bookshelf
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
            }
            .background(pageBackground.ignoresSafeArea())
            .navigationTitle("书房")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showImporter = true } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                    .accessibilityLabel("导入新书")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: importTypes,
                          allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .alert("导入失败", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } })) {
                Button("好", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        }
    }

    // MARK: - 区块

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索书名或作者", text: $searchText)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private func continueCard(_ book: Book) -> some View {
        NavigationLink { ReaderView(book: book) } label: {
            HStack(spacing: 14) {
                CoverView(book: book, width: 54, height: 76)
                VStack(alignment: .leading, spacing: 6) {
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
            .padding(14)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private var statsRow: some View {
        HStack(spacing: 12) {
            statCard(value: "\(store.books.count)", label: "藏书")
            statCard(value: "\(store.readingCount)", label: "在读")
            statCard(value: "\(store.totalChapterCount)", label: "总章节")
        }
    }

    private func statCard(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3.bold())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 14))
    }

    private var formatChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "全部", selected: selectedFormat == nil) { selectedFormat = nil }
                ForEach(formatsPresent, id: \.self) { format in
                    chip(title: format.uppercased(), selected: selectedFormat == format) {
                        selectedFormat = format
                    }
                }
            }
        }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? accent : cardBackground,
                            in: Capsule())
                .foregroundStyle(selected ? (colorScheme == .dark ? Color.black : Color.white) : .primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var bookshelf: some View {
        if store.books.isEmpty {
            ContentUnavailableView {
                Label("书架是空的", systemImage: "books.vertical")
            } description: {
                Text("点左上角 ＋ 导入 TXT / EPUB / FB2 / HTML / PDF / CBZ")
            }
            .padding(.top, 30)
        } else if filteredBooks.isEmpty {
            Text("没有符合条件的书").foregroundStyle(.secondary).padding(.top, 20)
        } else if store.shelfSettings.layout == .list {
            LazyVStack(spacing: 12) {
                ForEach(filteredBooks) { book in
                    NavigationLink { ReaderView(book: book) } label: {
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
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { store.delete(book) } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        } else {
            let cover = store.shelfSettings.coverSize
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cover.width), spacing: 16)],
                      spacing: 20) {
                ForEach(filteredBooks) { book in
                    NavigationLink { ReaderView(book: book) } label: {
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
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { store.delete(book) } label: {
                            Label("删除", systemImage: "trash")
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
            var errors: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do { try store.importBooks(from: url) }
                catch { errors.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            if !errors.isEmpty { importError = errors.joined(separator: "\n") }
        }
    }
}

/// 无封面图时的色块封面（书名竖排感 + 格式角标在外层）
struct CoverView: View {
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
        let colors = Self.palette[abs(book.coverSeed) % Self.palette.count]
        ZStack(alignment: .topLeading) {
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
