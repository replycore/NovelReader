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

/// 音频路由变化判定（D-144，纯函数可单测）：
/// AirPods 取下一只/两只都取下/耳机断开时自动
/// 暂停，戴回/重连时恢复。旧实现完全没有路由
/// 变化处理：耳机断开后音频改走扬声器继续播，
/// 系统入耳检测发来的暂停/恢复也无从判别。
/// 信号面（真机日志判别，面包屑全记）：
/// - oldDeviceUnavailable 且私密输出（耳机/蓝牙）
///   消失：暂停等重连（Apple 路由指南口径）。
/// - newDeviceAvailable 且私密输出回来：恢复。
/// - routeConfigurationChange 且蓝牙输出声道
///   2→1：疑似取下一只耳机（单耳），暂停；
///   1→2：两只都戴上，恢复。此信号未真机证，
///   日志记声道数变化供判别，不成立再调整。
/// 2026-12-30 真机日志（D-145）：取下为
/// reason=2 BluetoothA2DPOutput(ch=2)→Speaker，
/// 戴回为 reason=1 Speaker→BluetoothA2DPOutput
/// (ch=2)，全程无声道 2→1、无 reason=8；
/// 且端口原始值是 BluetoothA2DPOutput 而非
/// BluetoothA2DP，旧匹配表写错导致私密输出
/// 永远判否、action 恒 none（暂停靠系统中断，
/// 恢复靠手动）。
enum AudioRoutePolicy {
    enum Action: Equatable {
        case none, pauseAwaitReconnect, resume
    }

    /// 路由原因原始值（AVAudioSession.RouteChangeReason）：
    /// unknown 0 / newDeviceAvailable 1 /
    /// oldDeviceUnavailable 2 / categoryChange 3 /
    /// override 4 / wakeFromSleep 6 /
    /// noSuitableRouteForCategory 7 /
    /// routeConfigurationChange 8。用原始值保持
    /// 纯函数不依赖 AVFoundation 可单测。
    static let reasonNewDevice = 1
    static let reasonOldDeviceUnavailable = 2
    static let reasonRouteConfigurationChange = 8

    static func action(
        reason: Int,
        previousHadPrivateOutput: Bool,
        currentHasPrivateOutput: Bool,
        previousBluetoothChannels: Int,
        currentBluetoothChannels: Int,
        isPlayingOrSynthesizing: Bool,
        awaitingReconnectResume: Bool,
        interruptionPausedWasPlaying: Bool = false) -> Action {
        // 中断先到已暂停、路由后到时 state 已是
        // paused，但中断前在播且用户没手动暂停的，
        // 同样记等待重连（D-145 竞态）：否则中断
        // ended 自动恢复会改走扬声器，戴回也不续。
        // 手动暂停时此项为 false，不擅自记等待。
        let effectivelyPlaying = isPlayingOrSynthesizing
            || interruptionPausedWasPlaying
        // 耳机断开/两只都取下：私密输出消失即暂停，
        // 不改走扬声器继续播
        if reason == reasonOldDeviceUnavailable,
           previousHadPrivateOutput,
           !currentHasPrivateOutput,
           effectivelyPlaying {
            return .pauseAwaitReconnect
        }
        // 取下一只：路由仍在蓝牙但声道 2→1
        if reason == reasonRouteConfigurationChange,
           previousBluetoothChannels >= 2,
           currentBluetoothChannels == 1,
           effectivelyPlaying {
            return .pauseAwaitReconnect
        }
        guard awaitingReconnectResume else { return .none }
        // 戴回/重连：私密输出回来，或声道 1→2
        if reason == reasonNewDevice,
           currentHasPrivateOutput {
            return .resume
        }
        if reason == reasonRouteConfigurationChange,
           previousBluetoothChannels == 1,
           currentBluetoothChannels >= 2 {
            return .resume
        }
        // 其它原因下私密输出已回来也恢复（系统
        // 信号形态与预期不同时不卡死在暂停态）
        if currentHasPrivateOutput,
           currentBluetoothChannels >= 2,
           reason != reasonOldDeviceUnavailable {
            return .resume
        }
        return .none
    }

    /// 私密输出端口类型（AVAudioSession.Port 原始值）：
    /// headphones / bluetoothA2DP / bluetoothHFP /
    /// bluetoothLE。扬声器/听筒不算。注意
    /// bluetoothA2DP 的原始值是 BluetoothA2DPOutput
    /// （2026-12-30 真机日志实证，D-145），旧表写
    /// BluetoothA2DP 永远匹配不上，AirPods 路由
    /// 暂停/恢复因此全失效。
    static func isPrivateOutput(portTypeRawValue: String) -> Bool {
        ["Headphones", "BluetoothA2DPOutput",
         "BluetoothHFP", "BluetoothLE"]
            .contains(portTypeRawValue)
    }
}
