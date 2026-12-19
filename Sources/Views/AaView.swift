import SwiftUI

/// Aa 阅读自定义面板：所有控件实时写入 store.readerSettings，正文立即生效。
struct AaView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("字体") {
                    Picker("字体", selection: $store.readerSettings.font) {
                        ForEach(ReaderFont.allCases) { font in
                            Text(font.rawValue).tag(font)
                        }
                    }
                    .pickerStyle(.segmented)
                    sliderRow("字号", value: $store.readerSettings.fontSize,
                              range: 14...30, format: "%.0f")
                    sliderRow("行距", value: $store.readerSettings.lineSpacing,
                              range: 0...20, format: "%.0f")
                    sliderRow("段距", value: $store.readerSettings.paragraphSpacing,
                              range: 0...32, format: "%.0f")
                    sliderRow("边距", value: $store.readerSettings.margin,
                              range: 8...44, format: "%.0f")
                }
                Section("背景主题") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 12) {
                        ForEach(ReaderTheme.all) { theme in
                            Button {
                                store.readerSettings.themeName = theme.name
                            } label: {
                                VStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(theme.background)
                                        .frame(height: 44)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(store.readerSettings.themeName == theme.name
                                                        ? Color.accentColor : Color.gray.opacity(0.3),
                                                        lineWidth: store.readerSettings.themeName == theme.name ? 2 : 1))
                                        .overlay(Text("字").foregroundStyle(theme.text))
                                    Text(theme.name).font(.caption)
                                        .foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    Toggle("繁体显示", isOn: $store.readerSettings.traditional)
                    Toggle("自动阅读（滚动）", isOn: $store.readerSettings.autoScroll)
                    if store.readerSettings.autoScroll {
                        sliderRow("滚动速度", value: $store.readerSettings.autoScrollSpeed,
                                  range: 10...80, format: "%.0f")
                    }
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, format: String) -> some View {
        HStack {
            Text(title).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue))
                .font(.caption).monospacedDigit().frame(width: 34, alignment: .trailing)
        }
    }
}
