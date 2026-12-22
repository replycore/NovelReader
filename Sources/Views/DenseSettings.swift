import SwiftUI

/// 设置页高密度排版（D-36）：Aa/TTS/设置/规则编辑/音色选择共用。
/// 行内边距上下 4pt、字号降一档、控件小尺寸、Section 紧凑间距，
/// 同屏可见设置项约 1.5 倍；不删设置项、不改功能与数据。
extension View {
    func denseSettingsForm() -> some View {
        self
            .font(.subheadline)
            .controlSize(.small)
            .environment(\.defaultMinListRowHeight, 34)
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
            .listSectionSpacing(.compact)
            .contentMargins(.top, 6, for: .scrollContent)
            .contentMargins(.horizontal, 12, for: .scrollContent)
    }
}

/// 外观实时跟随（D-56）：preferredColorScheme 只挂根视图时，
/// 已呈现的 sheet 不随根视图变更实时切换（设置页里选深色，
/// 设置页本身仍停在呈现时的外观）。每个 sheet 内容根部再挂
/// 一次，读 @Published appearanceMode，改选当场切换。
struct AppAppearanceModifier: ViewModifier {
    @EnvironmentObject private var store: LibraryStore
    func body(content: Content) -> some View {
        content.preferredColorScheme(store.appearanceMode.colorScheme)
    }
}

extension View {
    func appAppearance() -> some View { modifier(AppAppearanceModifier()) }
}
