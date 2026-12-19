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
