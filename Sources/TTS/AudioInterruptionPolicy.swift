import Foundation

/// 音频中断自动恢复判定（D-141，纯函数可单测）。
///
/// Siri 通知播报/来电/闹钟等打断朗读时，系统发
/// interruptionNotification：began 时暂停记账，ended
/// 时旧实现只认系统 shouldResume 提示才续播。问题：
/// shouldResume 只是提示、并非每次 ended 都带——
/// 短暂播报结束不带该标记时，朗读就一直停在暂停态，
/// 与 srv「Siri 通知播报会打断现在的朗读」吻合。
/// 本 app 是用户主动开始的长篇朗读（有声书口径），
/// 中断前在播、中断期间用户没手动暂停、且没有其它
/// 非混音音频正在占用时，ended 即应自动恢复；
/// 不带 shouldResume 的长中断（疑似其它 app 长期
/// 接管）不抢播，避免与用户正在听的其它内容打架。
enum AudioInterruptionPolicy {
    /// 不带 shouldResume 时仍自动恢复的最长中断秒数：
    /// Siri 播报一条通知通常数秒到一分钟量级，
    /// 180 秒足够覆盖；更长且系统不建议恢复的，
    /// 按其它音频接管处理，保持暂停等用户手动续。
    static let maxAutoResumeWithoutHintSeconds: TimeInterval = 180

    /// 中断结束是否立即自动恢复朗读。
    /// - wasPlayingBeforeInterruption：中断开始时在播/
    ///   合成中（用户此前已暂停则永不擅自续播）
    /// - userPausedDuringInterruption：中断期间用户
    ///   手动暂停/后台动作暂停，取消自动恢复
    /// - shouldResumeHint：系统 ended 的 shouldResume
    /// - interruptionDuration：began→ended 时长
    /// - otherAudioPlaying：secondaryAudioShouldBeSilencedHint，
    ///   其它非混音音频仍在播时不抢播（改走延迟恢复）
    static func shouldAutoResume(
        wasPlayingBeforeInterruption: Bool,
        userPausedDuringInterruption: Bool,
        shouldResumeHint: Bool,
        interruptionDuration: TimeInterval,
        otherAudioPlaying: Bool) -> Bool {
        guard wasPlayingBeforeInterruption,
              !userPausedDuringInterruption,
              !otherAudioPlaying else { return false }
        if shouldResumeHint { return true }
        return interruptionDuration
            <= maxAutoResumeWithoutHintSeconds
    }

    /// 中断结束但其它音频仍在播：是否挂起延迟恢复，
    /// 等 silenceSecondaryAudioHint 结束通知再续，
    /// 而不是直接放弃自动恢复。
    static func shouldDeferResume(
        wasPlayingBeforeInterruption: Bool,
        userPausedDuringInterruption: Bool,
        shouldResumeHint: Bool,
        interruptionDuration: TimeInterval,
        otherAudioPlaying: Bool) -> Bool {
        guard otherAudioPlaying else { return false }
        return shouldAutoResume(
            wasPlayingBeforeInterruption:
                wasPlayingBeforeInterruption,
            userPausedDuringInterruption:
                userPausedDuringInterruption,
            shouldResumeHint: shouldResumeHint,
            interruptionDuration: interruptionDuration,
            otherAudioPlaying: false)
    }

    /// 恢复尝试间隔（秒）：中断刚结束时音频会话
    /// 重激活偶发失败（Siri 播报尾音/路由切换未稳），
    /// 旧实现 configure/resume 全吞失败、state 却置
    /// playing，表现为假播放无声卡死。改为有限次
    /// 间隔重试，全部失败保持暂停态可手动续。
    static let resumeRetryDelaysSeconds: [TimeInterval] =
        [0, 0.6, 1.5, 3]
}
