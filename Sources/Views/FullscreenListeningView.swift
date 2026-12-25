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

    private enum ControlSheet: String, Identifiable {
        case voice, sleep, rate, pitch, volume
        var id: String { rawValue }
    }
    @State private var controlSheet: ControlSheet?
    @State private var voiceHint: String?

    var body: some View {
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
                .presentationDetents([.medium])
                .preferredColorScheme(palette.dark ? .dark : .light)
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
            Button { dismiss() } label: {
                Image(systemName: "book")
                    .font(.title3)
            }
            .accessibilityLabel("回到阅读")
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

    // MARK: - 底行五项设置 sheet（真生效）

    @ViewBuilder
    private func controlSheetView(_ sheet: ControlSheet) -> some View {
        NavigationStack {
            Form {
                switch sheet {
                case .voice: voiceSection
                case .sleep: sleepSection
                case .rate: rateSection
                case .pitch: pitchSection
                case .volume: volumeSection
                }
            }
            .navigationTitle(sheetTitle(sheet))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { controlSheet = nil }
                }
            }
        }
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

    @ViewBuilder
    private var voiceSection: some View {
        Section("当前音色") {
            Text(voiceDisplayName)
            if let voiceHint {
                Text(voiceHint).foregroundStyle(.orange)
            }
        }
        Section("收藏音色") {
            if store.ttsSettings.favoriteVoices.isEmpty {
                Text("在听书页音色列表点星标收藏后，这里可快捷切换")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.ttsSettings.favoriteVoices) { fav in
                    Button {
                        applyFavoriteVoice(fav)
                    } label: {
                        HStack {
                            Text(fav.display)
                            Spacer()
                            if store.ttsSettings
                                .isCurrentFavorite(fav) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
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
    private var sleepSection: some View {
        Section("按分钟") {
            ForEach(SleepTimerPreset.minutes, id: \.self) { m in
                sleepRow("\(m) 分钟",
                         selected: store.ttsSettings.sleepMinutes == m) {
                    setSleep(minutes: m,
                             chapters: store.ttsSettings.sleepChapters)
                }
            }
        }
        Section("按章数") {
            ForEach(SleepTimerPreset.chapters, id: \.self) { c in
                sleepRow("播完 \(c) 章停",
                         selected: store.ttsSettings.sleepChapters == c) {
                    setSleep(minutes: store.ttsSettings.sleepMinutes,
                             chapters: c)
                }
            }
        }
        if store.ttsSettings.sleepMinutes > 0
            || store.ttsSettings.sleepChapters > 0 {
            Section {
                Button("取消定时", role: .destructive) {
                    setSleep(minutes: 0, chapters: 0)
                }
            }
        }
    }

    private func sleepRow(_ title: String, selected: Bool,
                          action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
    }

    private func setSleep(minutes: Int, chapters: Int) {
        store.ttsSettings.sleepMinutes = minutes
        store.ttsSettings.sleepChapters = chapters
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }

    @ViewBuilder
    private var rateSection: some View {
        Section("语速 \(Int(store.ttsSettings.rate))%") {
            Slider(value: Binding(
                get: { store.ttsSettings.rate },
                set: { setRate($0) }), in: -50...100, step: 1)
            HStack(spacing: 6) {
                ForEach(SpeechRatePreset.all, id: \.label) { preset in
                    Button(preset.label) { setRate(preset.rate) }
                        .buttonStyle(.bordered)
                        .tint(SpeechRatePreset.isSelected(
                            rate: store.ttsSettings.rate,
                            preset: preset.rate) ? .blue : .gray)
                }
            }
        }
    }

    @ViewBuilder
    private var pitchSection: some View {
        Section("语调 \(Int(store.ttsSettings.pitch))%") {
            Slider(value: Binding(
                get: { store.ttsSettings.pitch },
                set: { value in
                    store.ttsSettings.pitch =
                        ListeningControlPolicy.adjustedPitch(
                            value, delta: 0)
                    pushSettings()
                }), in: -50...50, step: 1)
        }
    }

    @ViewBuilder
    private var volumeSection: some View {
        Section("音量 \(Int(store.ttsSettings.volume))%") {
            Slider(value: Binding(
                get: { store.ttsSettings.volume },
                set: { value in
                    store.ttsSettings.volume =
                        ListeningControlPolicy.adjustedVolume(
                            value, delta: 0)
                    pushSettings()
                }), in: -50...100, step: 1)
        }
    }

    private func setRate(_ rate: Double) {
        store.ttsSettings.rate =
            ListeningControlPolicy.adjustedRate(rate, delta: 0)
        pushSettings()
    }

    private func pushSettings() {
        ttsPlayer.updateSettings(store.ttsSettings,
                                 nrsConfig: store.selectedNRSConfig)
    }
}
