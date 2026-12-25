import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

/// 灵动岛/锁屏听书（D-111）：封面+书名章名+播放
/// 状态，点按 novelreader://listening 进全屏听书。
/// 无封面按 coverSeed 色块+书名首字占位，与书架
/// 默认封面同色板。
struct ListeningLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: ListeningActivityAttributes.self) { context in
            lockScreenView(context)
                .widgetURL(URL(string: "novelreader://listening"))
                .activityBackgroundTint(.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    coverView(context.attributes,
                              width: 44, height: 58)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.bookTitle)
                            .font(.headline).lineLimit(1)
                        Text(context.state.chapterTitle)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    playStateIcon(context.state.isPlaying)
                        .font(.title2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    progressView(context.state)
                }
            } compactLeading: {
                coverView(context.attributes,
                          width: 22, height: 22)
            } compactTrailing: {
                playStateIcon(context.state.isPlaying)
            } minimal: {
                playStateIcon(context.state.isPlaying)
            }
            .widgetURL(URL(string: "novelreader://listening"))
        }
    }

    private func lockScreenView(
        _ context: ActivityViewContext<ListeningActivityAttributes>
    ) -> some View {
        HStack(spacing: 12) {
            coverView(context.attributes, width: 48, height: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(context.attributes.bookTitle)
                    .font(.headline).lineLimit(1)
                Text(context.state.chapterTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary).lineLimit(1)
                progressView(context.state)
            }
            Spacer()
            playStateIcon(context.state.isPlaying)
                .font(.title)
        }
        .padding(14)
    }

    private func progressView(
        _ state: ListeningActivityAttributes.ContentState
    ) -> some View {
        HStack(spacing: 6) {
            if state.sentenceCount > 0 {
                ProgressView(
                    value: Double(state.sentenceIndex),
                    total: Double(state.sentenceCount))
                    .tint(.blue)
                Text("\(state.sentenceIndex)/\(state.sentenceCount) 句")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text(state.isPlaying ? "朗读中" : "已暂停")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func playStateIcon(_ isPlaying: Bool) -> some View {
        Image(systemName: isPlaying
              ? "pause.circle.fill" : "play.circle.fill")
            .foregroundStyle(.blue)
    }

    @ViewBuilder
    private func coverView(
        _ attributes: ListeningActivityAttributes,
        width: CGFloat, height: CGFloat) -> some View {
        if let data = attributes.coverJPEG,
           let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable().scaledToFill()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            let rgb = ListeningCoverPolicy.palette[
                ListeningCoverPolicy.paletteIndex(
                    seed: attributes.coverSeed)]
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: rgb.r, green: rgb.g,
                                blue: rgb.b))
                Text(String(attributes.bookTitle.prefix(1)))
                    .font(.system(size: height * 0.42,
                                  weight: .semibold,
                                  design: .serif))
                    .foregroundStyle(.white)
            }
            .frame(width: width, height: height)
        }
    }
}

@main
struct NovelReaderWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ListeningLiveActivityWidget()
    }
}
