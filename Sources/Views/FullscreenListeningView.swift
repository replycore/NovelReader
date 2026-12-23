import SwiftUI
import UIKit

/// 全屏听书界面（D-79）：大字当前句 + 上下句上下文 +
/// 进度 + 播放控制。进入直接播放/屏幕常亮吃听书设置；
/// 关闭只退全屏不停止朗读。
struct FullscreenListeningView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer
    @Environment(\.dismiss) private var dismiss

    var bookTitle: String
    var chapterTitle: String
    /// 未朗读时开始朗读（进入直接播放/点播放钮）
    var onPlay: () -> Void
    var onStop: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 24) {
                header
                Spacer()
                sentenceArea
                Spacer()
                progressArea
                controls
            }
            .padding(24)
        }
        .foregroundStyle(.white)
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
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(bookTitle).font(.headline).lineLimit(1)
                Text(chapterTitle).font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .accessibilityLabel("退出全屏听书")
        }
    }

    private var currentIndex: Int { ttsPlayer.currentSentenceIndex }

    private func sentence(at index: Int) -> String? {
        ttsPlayer.sentences.indices.contains(index)
            ? ttsPlayer.sentences[index] : nil
    }

    @ViewBuilder
    private var sentenceArea: some View {
        VStack(spacing: 18) {
            if let previous = sentence(at: currentIndex - 1) {
                Text(previous)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            Text(sentence(at: currentIndex)
                 ?? (ttsPlayer.isActive ? "合成中…"
                     : "点播放开始朗读"))
                .font(.system(size: 30, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineSpacing(8)
            if let next = sentence(at: currentIndex + 1) {
                Text(next)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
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

    @ViewBuilder
    private var progressArea: some View {
        VStack(spacing: 8) {
            if !ttsPlayer.sentences.isEmpty {
                ProgressView(
                    value: Double(max(currentIndex + 1, 0)),
                    total: Double(ttsPlayer.sentences.count))
                    .tint(.white)
                Text("第 \(max(currentIndex + 1, 0)) / "
                     + "\(ttsPlayer.sentences.count) 句"
                     + (ttsPlayer.cacheProgress.plannedSentences > 0
                        ? " · 已缓存 \(ttsPlayer.cacheProgress.cachedSentences)/\(ttsPlayer.cacheProgress.plannedSentences) 句"
                        : ""))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            if let deadline = ttsPlayer.sleepDeadline {
                Text(SleepTimerPreset.remainingText(
                    deadline: deadline, now: Date()))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 36) {
            controlButton(icon: "backward.fill", label: "上一句") {
                ttsPlayer.jumpToSentence(currentIndex - 1)
            }
            .disabled(!ttsPlayer.isActive || currentIndex <= 0)

            Button {
                switch ttsPlayer.state {
                case .playing, .synthesizing:
                    ttsPlayer.pause()
                case .paused:
                    ttsPlayer.resume()
                case .idle, .failed:
                    onPlay()
                }
            } label: {
                Image(systemName: ttsPlayer.state == .playing
                      || ttsPlayer.state == .synthesizing
                      ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 72))
            }
            .accessibilityLabel(ttsPlayer.state == .playing
                                ? "暂停" : "播放")

            controlButton(icon: "forward.fill", label: "下一句") {
                ttsPlayer.jumpToSentence(currentIndex + 1)
            }
            .disabled(!ttsPlayer.isActive
                      || currentIndex + 1 >= ttsPlayer.sentences.count)

            controlButton(icon: "stop.fill", label: "停止") {
                onStop()
            }
            .disabled(!ttsPlayer.isActive)
        }
    }

    private func controlButton(icon: String, label: String,
                               action: @escaping () -> Void)
        -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title)
        }
        .accessibilityLabel(label)
    }
}
