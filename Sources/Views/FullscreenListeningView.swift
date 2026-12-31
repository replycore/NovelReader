import SwiftUI
import UIKit

/// 全屏听书页（D-100 抄参考样式）：顶栏收起箭头+
/// 书名+阅读图标；当前段文字蓝灰渐进高亮（句级，
/// 引擎无字级时序）；底部面板，大蓝色圆形
/// 暂停居中突出、上下句两侧，底行
/// 音色名/定时/语速/语调/音量均真生效。
/// 关闭只退全屏不停止朗读（D-79 口径不变）。
struct FullscreenListeningView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// 书内传阅读主题深浅，nil 按外观（D-101：
    /// 浅色浅底深字，深色保持原样）
    var dark: Bool? = nil
    private var palette: ListeningPalette {
        ListeningPalette(dark: dark ?? (colorScheme == .dark))
    }

    var bookTitle: String
    var chapterTitle: String
    /// 当前段全文与已读比例（书内传入；首页无段
    /// 信息时为空，退化为当前句蓝字显示）
    var paragraphText: String = ""
    var paragraphReadFraction: Double = 0
    /// 未朗读时开始朗读（进入直接播放/点播放钮）
    var onPlay: () -> Void
    var onStop: () -> Void
    /// 右上角书本图标定位当前朗读句（D-150）：
    /// 宿主负责收起全屏并在阅读页定位高亮；
    /// nil 时退化为只收起
    var onLocate: (() -> Void)? = nil

    private enum ControlSheet: String, Identifiable {
        case voice, sleep, rate, pitch, volume
        var id: String { rawValue }
    }
    @State private var controlSheet: ControlSheet?
    @State private var voiceHint: String?
    /// 下拉关闭跟手偏移（D-107）
    @State private var dragOffset: CGFloat = 0
    @State private var isDismissing = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 静止时底色与页面一致（裁剪不露异色带），
                // 下拉时渐暗露出暗底
                palette.pageBackground.ignoresSafeArea()
                Color.black
                    .opacity(0.45 * min(
                        dragOffset / max(geo.size.height, 1), 1))
                    .ignoresSafeArea()
                pageContent
                    .clipShape(RoundedRectangle(
                        cornerRadius: dragOffset > 0 ? 24 : 0))
                    .offset(y: dragOffset)
            }
            .simultaneousGesture(swipeDownGesture(
                pageHeight: geo.size.height))
        }
        .foregroundStyle(palette.primaryText)
        .preferredColorScheme(palette.dark ? .dark : .light)
        .onAppear {
            // 屏幕常亮档（D-79）：常亮开/不常亮关/
            // 与系统一致不干预
            if let disabled = store.ttsSettings
                .fullscreenKeepAwake.idleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = disabled
            }
            if store.ttsSettings.fullscreenAutoPlay,
               !ttsPlayer.isActive {
                onPlay()
            }
        }
        .onDisappear {
            // 退全屏恢复系统自动锁屏，不留常亮残留
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(item: $controlSheet) { sheet in
            controlSheetView(sheet)
                .presentationDetents([.height(
                    ListeningControlPolicy.controlSheetHeight(
                        kind: sheet.rawValue,
                        favoriteCount: store.ttsSettings
                            .favoriteVoices.count))])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(palette.dark ? .dark : .light)
        }
    }

    private var pageContent: some View {
        ZStack {
            palette.pageBackground.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Spacer()
                paragraphArea
                    .padding(.horizontal, 28)
                progressArea
                    .padding(.top, 18)
                    .padding(.horizontal, 28)
                Spacer(minLength: 12)
                bottomPanel
            }
        }
    }

    /// 下拉关闭（D-107）：跟手偏移，超阈值/快速
    /// 下甩滑出后收起（不停朗读，与左上箭头同效），
    /// 未超阈值回弹。全局坐标防偏移反馈抖动。
    private func swipeDownGesture(pageHeight: CGFloat)
        -> some Gesture {
        DragGesture(minimumDistance: 12,
                    coordinateSpace: .global)
            .onChanged { value in
                guard !isDismissing else { return }
                dragOffset = ListeningControlPolicy
                    .swipeDownOffset(
                        translationX: value.translation.width,
                        translationY: value.translation.height)
            }
            .onEnded { value in
                guard !isDismissing else { return }
                if ListeningControlPolicy
                    .swipeDownShouldDismiss(
                        translationY: value.translation.height,
                        predictedEndY: value
                            .predictedEndTranslation.height) {
                    isDismissing = true
                    withAnimation(.easeOut(duration: 0.25)) {
                        dragOffset = pageHeight + 120
                    }
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + 0.26) {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { dismiss() }
                    }
                } else {
                    withAnimation(.spring(response: 0.32,
                                          dampingFraction: 0.86)) {
                        dragOffset = 0
                    }
                }
            }
    }

    // MARK: - 顶栏（截图2：收起箭头+书名，右阅读图标）

    private var header: some View {
        HStack(spacing: 14) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
            }
            .accessibilityLabel("收起全屏听书")
            Text(bookTitle)
                .font(.headline).lineLimit(1)
            Spacer()
            Button {
                if let onLocate { onLocate() } else { dismiss() }
            } label: {
                Image(systemName: "book")
                    .font(.title3)
            }
            .accessibilityLabel("定位到当前朗读句")
        }
        .foregroundStyle(palette.primaryText.opacity(0.85))
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - 当前段蓝灰渐进高亮

    private var currentIndex: Int { ttsPlayer.currentSentenceIndex }

    private func sentence(at index: Int) -> String? {
        ttsPlayer.sentences.indices.contains(index)
            ? ttsPlayer.sentences[index] : nil
    }

    @ViewBuilder
    private var paragraphArea: some View {
        VStack(spacing: 14) {
            if !chapterTitle.isEmpty {
                Text(chapterTitle)
                    .font(.subheadline)
                    .foregroundStyle(palette.unreadText)
                    .lineLimit(1)
            }
            if !paragraphText.isEmpty {
                progressiveText
            } else {
                Text(sentence(at: currentIndex)
                     ?? (ttsPlayer.isActive ? "合成中…"
                         : "点播放开始朗读"))
                    .font(.system(size: 24, weight: .medium,
                                  design: .serif))
                    .foregroundStyle(palette.readText)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if case .failed(let message) = ttsPlayer.state {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.25), value: currentIndex)
    }

    /// 已读部分蓝、未读灰（截图2）。比例按句级
    /// 渐进（ListeningControlPolicy），不编造字级时序。
    private var progressiveText: some View {
        let chars = Array(paragraphText)
        let readCount = min(max(Int(
            (Double(chars.count) * paragraphReadFraction).rounded()),
            0), chars.count)
        let read = String(chars.prefix(readCount))
        let unread = String(chars.dropFirst(readCount))
        return (Text(read)
            .foregroundColor(palette.readText)
            + Text(unread)
            .foregroundColor(palette.unreadText))
            .font(.system(size: 24, weight: .medium, design: .serif))
            .lineSpacing(10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var progressArea: some View {
        VStack(spacing: 6) {
            if !ttsPlayer.sentences.isEmpty {
                ProgressView(
                    value: Double(max(currentIndex + 1, 0)),
                    total: Double(ttsPlayer.sentences.count))
                    .tint(palette.readText)
                Text("第 \(max(currentIndex + 1, 0)) / "
                     + "\(ttsPlayer.sentences.count) 句"
                     + (ttsPlayer.cacheProgress.plannedSentences > 0
                        ? " · 已缓存 \(ttsPlayer.cacheProgress.cachedSentences)/\(ttsPlayer.cacheProgress.plannedSentences) 句"
                        : ""))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                // 降级状态可点立即重试（D-157）
                FallbackRetryStatusView(
                    player: ttsPlayer,
                    tint: palette.readText)
            }
            if let deadline = ttsPlayer.sleepDeadline {
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    Text(SleepTimerPreset.remainingText(
                        deadline: deadline, now: context.date))
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
    }

    // MARK: - 底部面板（截图2）

    private var isPlaying: Bool {
        ttsPlayer.state == .playing
            || ttsPlayer.state == .synthesizing
    }

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            // 大蓝色圆形暂停居中突出、上下句两侧，
            // 圆钮上半探出面板顶边（截图2）
            HStack {
                Spacer()
                Button {
                    ttsPlayer.jumpToSentence(currentIndex - 1)
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.title2)
                }
                .disabled(!ttsPlayer.isActive || currentIndex <= 0)
                .opacity(ttsPlayer.isActive && currentIndex > 0
                         ? 1 : 0.35)
                .accessibilityLabel("上一句")
                Spacer()
                Button { togglePlayback() } label: {
                    ZStack {
                        Circle().fill(Color(red: 0.16, green: 0.45,
                                            blue: 0.85))
                        Image(systemName: isPlaying
                              ? "pause.fill" : "play.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 76, height: 76)
                }
                .accessibilityLabel(isPlaying ? "暂停" : "播放")
                .offset(y: -26)
                Spacer()
                Button {
                    ttsPlayer.jumpToSentence(currentIndex + 1)
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.title2)
                }
                .disabled(!ttsPlayer.isActive
                          || currentIndex + 1
                              >= ttsPlayer.sentences.count)
                .opacity(ttsPlayer.isActive
                         && currentIndex + 1
                             < ttsPlayer.sentences.count
                         ? 1 : 0.35)
                .accessibilityLabel("下一句")
                Spacer()
            }
            .foregroundStyle(palette.primaryText.opacity(0.9))
            .padding(.top, 34)

            // 底行：音色名/定时/语速/语调/音量
            HStack(spacing: 0) {
                bottomItem(icon: "waveform",
                           title: voiceDisplayName) {
                    controlSheet = .voice
                }
                bottomItem(icon: "timer", title: sleepLabel) {
                    controlSheet = .sleep
                }
                bottomItem(icon: "gauge.with.dots.needle.50percent",
                           title: "语速") {
                    controlSheet = .rate
                }
                bottomItem(icon: "slider.horizontal.3",
                           title: "语调") {
                    controlSheet = .pitch
                }
                bottomItem(icon: "speaker.wave.2",
                           title: "音量") {
                    controlSheet = .volume
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 18)
        }
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(palette.panelBackground)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func bottomItem(icon: String, title: String,
                            action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption).lineLimit(1)
            }
            .foregroundStyle(palette.primaryText.opacity(0.85))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var voiceDisplayName: String {
        let config = store.selectedNRSConfig
        let selected = config.flatMap {
            store.ttsSettings.nrsVoiceByConfigID[$0.id]
        } ?? config?.voiceList.first?.name
        let display = config?.voiceList.first {
            $0.name == selected
        }?.display
        return ListeningControlPolicy.voiceDisplayName(
            settings: store.ttsSettings, nrsVoiceDisplay: display)
    }

    private var sleepLabel: String {
        if store.ttsSettings.sleepMinutes > 0 {
            return "定时 \(store.ttsSettings.sleepMinutes)分"
        }
        if store.ttsSettings.sleepChapters > 0 {
            return "定时 \(store.ttsSettings.sleepChapters)章"
        }
        return "定时"
    }

    private func togglePlayback() {
        switch ttsPlayer.state {
        case .playing, .synthesizing:
            ttsPlayer.pause()
        case .paused:
            ttsPlayer.resume()
        case .idle, .failed:
            onPlay()
        }
    }

    // MARK: - 底行五项设置 sheet（D-105 紧凑重排）

    /// 紧凑半屏：标题+当前值醒目+完成一行，
    /// 内容芯片横排/滑杆并排，定高按内容
    /// （controlSheetHeight），不用 Form 半屏空白。
    @ViewBuilder
    private func controlSheetView(_ sheet: ControlSheet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(sheetTitle(sheet))
                    .font(.headline)
                Text(currentValueText(sheet))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(palette.readText)
                    .lineLimit(1)
                Spacer()
                Button("完成") { controlSheet = nil }
                    .font(.body.weight(.semibold))
            }
            switch sheet {
            case .voice: voiceContent
            case .sleep: sleepContent
            case .rate: rateContent
            case .pitch: sliderContent(
                value: store.ttsSettings.effectivePitch(
                    fallbackOffline: ttsPlayer.isNetworkFallbackOffline),
                range: -50...50,
                presets: [(-25, "-25%"), (0, "标准"), (25, "+25%")]) {
                    store.ttsSettings.setEffectivePitch(
                        ListeningControlPolicy.adjustedPitch($0, delta: 0),
                        fallbackOffline:
                            ttsPlayer.isNetworkFallbackOffline)
                    pushSettings()
                }
            case .volume: sliderContent(
                value: store.ttsSettings.effectiveVolume(
                    fallbackOffline: ttsPlayer.isNetworkFallbackOffline),
                range: -50...100,
                presets: [(-25, "-25%"), (0, "标准"),
                          (50, "+50%"), (100, "+100%")]) {
                    store.ttsSettings.setEffectiveVolume(
                        ListeningControlPolicy.adjustedVolume($0, delta: 0),
                        fallbackOffline:
                            ttsPlayer.isNetworkFallbackOffline)
                    pushSettings()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .background(palette.panelBackground)
        .foregroundStyle(palette.primaryText)
    }

    private func sheetTitle(_ sheet: ControlSheet) -> String {
        switch sheet {
        case .voice: return "音色"
        case .sleep: return "定时关闭"
        case .rate: return "语速"
        case .pitch: return "语调"
        case .volume: return "音量"
        }
    }

    private func currentValueText(_ sheet: ControlSheet) -> String {
        switch sheet {
        case .voice: return voiceDisplayName
        case .sleep:
            var parts: [String] = []
            if store.ttsSettings.sleepMinutes > 0 {
                parts.append("\(store.ttsSettings.sleepMinutes) 分钟")
            }
            if store.ttsSettings.sleepChapters > 0 {
                parts.append("播完 \(store.ttsSettings.sleepChapters) 章")
            }
            return parts.isEmpty ? "未设定" : parts.joined(separator: " · ")
        case .rate:
            let rate = Int(store.ttsSettings.effectiveRate(fallbackOffline: ttsPlayer.isNetworkFallbackOffline))
            return "\(rate > 0 ? "+" : "")\(rate)%"
        case .pitch:
            let pitch = Int(store.ttsSettings.effectivePitch(fallbackOffline: ttsPlayer.isNetworkFallbackOffline))
            return "\(pitch > 0 ? "+" : "")\(pitch)%"
        case .volume:
            let volume = Int(store.ttsSettings.effectiveVolume(fallbackOffline: ttsPlayer.isNetworkFallbackOffline))
            return "\(volume > 0 ? "+" : "")\(volume)%"
        }
    }

    private func chip(_ title: String, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .bold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(selected ? .white
                                 : palette.primaryText)
                .background(selected ? palette.readText
                            : palette.primaryText.opacity(0.08),
                            in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var voiceContent: some View {
        if let voiceHint {
            Text(voiceHint).font(.caption)
                .foregroundStyle(.orange)
        }
        if store.ttsSettings.favoriteVoices.isEmpty {
            Text("在听书页音色列表点星标收藏后，这里可快捷切换")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
        } else {
            ScrollView {
                FlowLayout(spacing: 8) {
                    ForEach(store.ttsSettings.favoriteVoices) { fav in
                        chip(fav.display,
                             selected: store.ttsSettings
                                 .isCurrentFavorite(fav)) {
                            applyFavoriteVoice(fav)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func applyFavoriteVoice(_ favorite: FavoriteVoice) {
        if favorite.engine == .nrs,
           !store.nrsConfigs.contains(where: {
               $0.id == favorite.configID
           }) {
            voiceHint = "收藏的导入配置已删除，请在听书页重新收藏"
            return
        }
        voiceHint = nil
        store.ttsSettings.applyFavoriteVoice(favorite)
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    @ViewBuilder
    private var sleepContent: some View {
        HStack(spacing: 8) {
            Text("分钟").font(.caption)
                .foregroundStyle(palette.secondaryText)
                .frame(width: 32, alignment: .leading)
            ForEach(SleepTimerPreset.minutes, id: \.self) { m in
                chip("\(m)", selected:
                        store.ttsSettings.sleepMinutes == m) {
                    setSleep(minutes: m,
                             chapters: store.ttsSettings.sleepChapters)
                }
            }
            Spacer(minLength: 0)
        }
        HStack(spacing: 8) {
            Text("章数").font(.caption)
                .foregroundStyle(palette.secondaryText)
                .frame(width: 32, alignment: .leading)
            ForEach(SleepTimerPreset.chapters, id: \.self) { c in
                chip("\(c) 章", selected:
                        store.ttsSettings.sleepChapters == c) {
                    setSleep(minutes: store.ttsSettings.sleepMinutes,
                             chapters: c)
                }
            }
            Spacer(minLength: 0)
        }
        HStack(spacing: 8) {
            chip("取消定时", selected:
                    store.ttsSettings.sleepMinutes == 0
                    && store.ttsSettings.sleepChapters == 0) {
                setSleep(minutes: 0, chapters: 0)
            }
            Text("分钟与章数任一先到先停")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 0)
        }
    }

    private func setSleep(minutes: Int, chapters: Int) {
        store.ttsSettings.sleepMinutes = minutes
        store.ttsSettings.sleepChapters = chapters
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    @ViewBuilder
    private var rateContent: some View {
        sliderContent(
            value: store.ttsSettings.effectiveRate(fallbackOffline: ttsPlayer.isNetworkFallbackOffline), range: -50...100,
            presets: SpeechRatePreset.all.map { ($0.rate, $0.label) }) {
                setRate($0)
            }
    }

    /// 滑杆一行（减/滑杆/加并排）+ 快捷档芯片一行
    @ViewBuilder
    private func sliderContent(
        value: Double, range: ClosedRange<Double>,
        presets: [(Double, String)],
        set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 12) {
            Button { set(value - 5) } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.title3)
            }
            .accessibilityLabel("减小")
            Slider(value: Binding(get: { value }, set: set),
                   in: range, step: 1)
                .tint(palette.readText)
            Button { set(value + 5) } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
            }
            .accessibilityLabel("增大")
        }
        HStack(spacing: 8) {
            ForEach(presets, id: \.1) { preset in
                chip(preset.1, selected:
                        abs(value - preset.0) < 0.5) {
                    set(preset.0)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func setRate(_ rate: Double) {
        // D-125 降级/离线时调离线语速，在线时调在线语速
        store.ttsSettings.setEffectiveRate(
            ListeningControlPolicy.adjustedRate(rate, delta: 0),
            fallbackOffline: ttsPlayer.isNetworkFallbackOffline)
        pushSettings()
    }

    private func pushSettings() {
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }
}
