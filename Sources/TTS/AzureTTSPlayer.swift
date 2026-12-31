import AVFoundation
import Foundation
import MediaPlayer
import Network

/// 逐句合成 + 顺序播放（D-05）：Azure REST 或爱阅记 .nrs 导入
/// 配置（D-43）按引擎分发；按 settings.preCacheChars 提前缓存
/// 后续句子（整句为单位、最多 2 并行合成）；句间按句末标点
/// 档位等待。过滤/停顿/提前缓存/已播缓存/高亮/Now Playing
/// 两引擎共用同一管线。
@MainActor
final class AzureTTSPlayer: NSObject, ObservableObject {
    enum State: Equatable { case idle, synthesizing, playing, paused, failed(String) }

    /// 合成结果（String 不能作 Result 的 Failure，故自定义）
    enum SynthesisOutcome {
        case success(Data)
        /// retryable：网络/限流/5xx 可自动重试退避（第十一波）
        case failure(String, retryable: Bool = false)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentSentenceIndex: Int = -1
    @Published private(set) var sentences: [String] = []
    /// 合成缓存进度（第十一波）：阅读页小条/悬浮球实时显示
    @Published private(set) var cacheProgress = SynthesisCacheProgress()
    /// 自然播完回调（第九波跨章连续朗读 D-46）：仅整章播完触发，
    /// 手动停止/睡眠定时/合成失败不触发。ReaderView 在 playChapter
    /// 时设置，stop 时由调用方作废其等待任务。
    var onNaturalFinish: (() -> Void)?
    /// 章末停住（idle 但书/章身份保留）时耳机/锁屏
    /// play 的续播入口（D-159）：协调器登记，返回
    /// 是否已发起续下一章。手动停止连带清除。
    var onRemoteResumeWhenIdle: (() -> Bool)?
    /// 当前是否试听播放（第十三波 D-52）：听书历史记录
    /// 据此排除试听句，不把试听位置记进书的历史
    @Published private(set) var isPreviewPlayback = false

    private var settings = TTSSettings()
    /// 当前 .nrs 配置（engine=.nrs 时由 play/updateSettings 传入，D-43）
    private var nrsConfig: NRSConfig?
    /// 多音字读音规则（D-72，play 时按书作用域传入）
    private var pronunciationRules: [PronunciationRule] = []
    /// 最近一次合成失败原因（播到失败句时明确报错，不只说 Azure）
    private var lastSynthesisError: String?
    /// 最近失败是否网络类可重试（D-121 降级判定）
    private var lastSynthesisRetryable = false
    /// 网络降级本地语音中（D-121）：在线引擎不变，
    /// 当前句走系统合成，探活补缓存满窗口后下一句恢复在线
    @Published private(set) var isNetworkFallbackOffline = false
    /// 开发者模拟断网（D-122）：听书页高级区开关手动
    /// 触发降级/恢复链测网络波动；不持久化，重启自动关，
    /// 停播不清（开关状态在听书页可见，防忘记关误判真断网）
    @Published private(set) var simulateNetworkOutage = false
    private var warnedLastCachedIndex: Int?
    /// 慢合成提醒 episode 占用（D-156）：提醒一次后
    /// 直到观察到下一句已缓存才重新武装，防逐句重复提示
    private var warnEpisodeActive = false
    /// 上一句播完时刻/下标（D-123）：在线↔本地衔接
    /// 总间隔下限判定，跳句/重播/停播清
    private var lastSentenceEndedAt: Date?
    private var lastCompletedIndex: Int?
    private var recoveryAnnounced = false
    /// 手动指定首句（D-151）：手动开始朗读（从此处
    /// 朗读/悬浮球开始）的起始句，播放循环消费一次；
    /// 降级中该句已落盘缓存时播缓存音频不读本地。
    /// 自动续章/试听不记。
    private var manualStartIndex: Int?
    private var fallbackProbeTask: Task<Void, Never>?
    private var fallbackProbeToken: UUID?
    private var warnWatchTask: Task<Void, Never>?
    /// 混音提醒专用合成器（D-121）：与朗读合成器分离，
    /// 不设 delegate，提醒结束不误放行播放循环
    private let promptSynthesizer = AVSpeechSynthesizer()
    private var promptPlayer: AVAudioPlayer?
    private var promptTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    /// 离线语音驱动（D-79）：系统合成器逐句朗读，
    /// 与在线引擎共用句计划/过滤/停顿间隙/高亮管线
    private let speechSynthesizer = AVSpeechSynthesizer()
    /// Now Playing 显示（书名/章名），play 时传入；
    /// 首页悬浮球（D-82）共用同一身份显示
    @Published private(set) var nowPlayingTitle = ""
    @Published private(set) var nowPlayingChapter = ""
    /// 当前朗读书/章身份（D-82）：首页悬浮球点书名回
    /// 书内定位当前句；试听/停止清，暂停保留
    @Published private(set) var currentBookID: UUID?
    @Published private(set) var currentChapterIndex = -1
    /// 句后停顿覆盖（段落档/标题档，毫秒）：下标→停顿，play 时传入（D-40）
    private var pauseOverrides: [Int: Int] = [:]
    /// 与 sentences 等长：对话句标记（D-53 多音色），
    /// 缺省/试听为空数组全旁白
    private var dialogueFlags: [Bool] = []
    /// 与 sentences 等长：句所在段下标（D-136），
    /// 位置记录器据此实时落盘章+段+句，不依赖视图；
    /// 标题句为 -1，试听为空
    private(set) var paragraphIndices: [Int] = []
    /// 用户/后台/中断暂停请求：合成中暂停也生效，播前等待（D-40）
    private var pauseRequested = false
    private var pauseContinuation: CheckedContinuation<Void, Never>?
    /// 远程命令上下句跳转目标，播放循环下一圈消费（D-40）
    private var pendingJump: Int?
    private var wasPlayingBeforeInterruption = false
    /// 中断开始时刻/期间用户手动暂停/延迟恢复记账
    /// （D-141）：ended 不带 shouldResume 的短中断
    /// （Siri 通知播报）也自动恢复；用户中断期间
    /// 手动暂停则取消；其它音频仍在播则挂起等
    /// silenceSecondaryAudioHint 结束再续。
    private var interruptionBeganAt: Date?
    private var userPausedDuringInterruption = false
    private var deferredInterruptionResume = false
    private var interruptionResumeTask: Task<Void, Never>?
    /// 延迟恢复看门狗（D-154）：轮询其它音频提示位，
    /// silence 结束通知漏发也不永久挂起
    private var deferredResumeTask: Task<Void, Never>?
    /// 通知混音降音量中（D-154）：Siri 播报期间
    /// 朗读不暂停、音量降到 1/4，播报完恢复
    private var mixDucked = false
    /// 中断/暂停期间当前句被系统取消（离线合成器
    /// didCancel、在线播放器 finish successfully=false）：
    /// 不放行播放循环推进下一句，resume 时重读本句
    /// （D-141），否则跳过本句剩余或假播放卡死。
    /// 路由暂停等重连恢复（D-144）：AirPods 取下/
    /// 耳机断开自动暂停，戴回/重连自动恢复；
    /// 用户手动暂停/停止取消，不擅自续
    private var routePausedAwaitingReconnect = false
    private var offlineUtteranceCancelledWhilePaused = false
    private var onlinePlayerFailedWhilePaused = false
    private var currentUtterance: AVSpeechUtterance?
    private var sleepTask: Task<Void, Never>?
    /// 睡眠定时截止时间（审计 H1）：自动续章不重置，仅手动
    /// 开始朗读/播放中改定时才重排；试听与手动停止清除。
    /// 面板显示剩余用（D-74）：只读发布，排定/取消仍走内部
    @Published private(set) var sleepDeadline: Date?
    /// 按章睡眠淡出（第十五波 D-54）：本章是否为按章停
    /// 的最后一章（ReaderView 按 remaining==1 传入），
    /// 最后一句最后至多 5 秒渐弱；分钟淡出走 sleepDeadline
    /// 最后 30 秒。手动停/试听/换章即清，暂停冻结淡出、
    /// 继续时按剩余时间重排，不误淡出。
    private var isFinalSleepChapter = false
    private var currentSentenceIsLast = false
    private var sleepFadeTask: Task<Void, Never>?
    private var generation = 0 // stop/重播时作废旧回调

    // 提前缓存：已合成音频 / 合成中任务 / 待合成队列 / 预合成失败句
    private var audioCache: [Int: Data] = [:]
    /// 探盘命中下标（D-138）：重启前落盘、当前合成
    /// 上下文下 load 能命中的句子。只记下标不预读
    /// 数据，播到该句 audioData 再 load；计入缓存
    /// 进度且不排合成队列。换设置/换章 clearCache 清。
    private var diskCachedIndices: Set<Int> = []

    /// 有效已缓存下标（内存 ∪ 探盘，模拟断网只认内存）
    private var effectiveCachedIndices: Set<Int> {
        DiskCacheProbePolicy.effectiveCachedIndices(
            memory: Set(audioCache.keys),
            disk: diskCachedIndices,
            simulatingOutage: simulateNetworkOutage)
    }
    /// 调试日志状态快照（D-143）：缓存/失败/合成中
    /// 集合压区间，提醒与降级判定点同口径记录，
    /// 判别「还有缓存却提示网络异常」时洞在哪一句
    private var debugSnapshot: String {
        "cur=\(currentSentenceIndex)/\(sentences.count) "
            + "mem=[\(DebugLog.ranges(audioCache.keys))] "
            + "disk=[\(DebugLog.ranges(diskCachedIndices))] "
            + "failNet=[\(DebugLog.ranges(failedRetryableIndices))] "
            + "failCfg=[\(DebugLog.ranges(failedIndices.subtracting(failedRetryableIndices)))] "
            + "inFlight=[\(DebugLog.ranges(inFlight.keys))] "
            + "pending=[\(DebugLog.ranges(pendingQueue))] "
            + "degraded=\(isNetworkFallbackOffline) "
            + "sim=\(simulateNetworkOutage) "
            + "progress=\(cacheProgress.cachedSentences)/\(cacheProgress.plannedSentences)"
    }

    /// 合成任务带身份令牌（审计 B M-1）：换设置/换章后旧任务
    /// 完成不顶掉新任务记账、不写旧音进缓存
    private var inFlight: [Int: (token: UUID,
                                 task: Task<SynthesisOutcome, Never>)] = [:]
    /// 设置版本：clearCache 递增，取音/播前复查防旧音播出
    private var settingsVersion = 0
    private var pendingQueue: [Int] = []
    private var failedIndices: Set<Int> = []
    /// 失败句逐句记账（D-140）：是否网络类/失败时刻/
    /// 已失败轮次。旧实现只有全局 lastSynthesisRetryable，
    /// 其它句一次成功/配置类失败就覆盖，播到失败句时
    /// 降级判定失真；且失败句永不重排补缓存。
    private var failedRetryableIndices: Set<Int> = []
    private var failedAt: [Int: Date] = [:]
    private var failedRounds: [Int: Int] = [:]
    private var inFlightStartedAt: [Int: Date] = [:]
    /// 边界等待超时降级的句（D-140）：合成任务仍在
    /// 后台跑，先本地接读，补满窗口后探活恢复在线
    private var boundaryTimedOutIndex: Int?
    private var cacheRetryTask: Task<Void, Never>?
    /// 调试日志补缓存快照去重（D-143）：守望每秒
    /// refill 状态没变不重复记，变了才留面包屑
    private var lastRefillLogSignature = ""
    private var runningCount = 0
    private static let maxConcurrentSynthesis = 2

    var isActive: Bool { state == .playing || state == .paused || state == .synthesizing }

    override init() {
        super.init()
        speechSynthesizer.delegate = self
        NetworkReachability.shared.start()
        registerRemoteCommands()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSilenceHint(_:)),
            name: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: nil)
    }

    /// 锁屏/控制中心远程命令：播放/暂停/上下句（D-40）。
    /// 容器内宿主进程存活时同样注册；宿主被挂起则系统不投递。
    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            DebugLog.log("remote", "play_command")
            Task { @MainActor in self?.remotePlay() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            DebugLog.log("remote", "pause_command")
            Task { @MainActor in
                self?.pause(fromRemoteCommand: true)
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            DebugLog.log("remote", "toggle_command")
            Task { @MainActor in
                guard let self else { return }
                // 章末 idle 时 toggle 是续播不是暂停
                // （D-159）：旧实现 else 一律 pause，
                // idle 下 pause 无动作，耳机按了没反应
                switch RemoteResumePolicy.action(
                    isPaused: self.state == .paused,
                    isIdle: self.state == .idle,
                    hasRetainedBook: self.currentBookID != nil) {
                case .resume, .continueNextChapter:
                    self.remotePlay()
                case .ignore:
                    self.pause(fromRemoteCommand: true)
                }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.jumpToSentence(self.currentSentenceIndex + 1)
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.jumpToSentence(self.currentSentenceIndex - 1)
            }
            return .success
        }
    }

    /// 音频中断（Siri 通知播报/来电/闹钟等，D-40/D-141）：
    /// 开始时若在播则暂停记账；结束时按
    /// AudioInterruptionPolicy 自动恢复——不只认系统
    /// shouldResume（短播报 ended 常不带该标记，旧实现
    /// 因此一直停在暂停态），中断前在播、期间用户没
    /// 手动暂停、其它音频没占用即续；其它音频仍在播
    /// 则延迟到其结束通知再续。
    @objc private nonisolated func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        let shouldResume = (info[AVAudioSessionInterruptionOptionKey] as? UInt)
            .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
        Task { @MainActor in
            switch type {
            case .began:
                self.interruptionResumeTask?.cancel()
                self.interruptionResumeTask = nil
                // 嵌套/重复 began 保留首次记账（D-154）：
                // 第二次 began 时 state 已是中断暂停态，
                // 覆盖 wasPlaying 会让 ended 永不恢复
                let merged = AudioInterruptionPolicy.mergeBegan(
                    hasActiveAccounting:
                        self.interruptionBeganAt != nil
                        || self.deferredInterruptionResume,
                    existingWasPlaying:
                        self.wasPlayingBeforeInterruption,
                    existingUserPaused:
                        self.userPausedDuringInterruption,
                    currentStateIsPlaying:
                        self.state == .playing
                        || self.state == .synthesizing)
                self.deferredInterruptionResume = false
                self.deferredResumeTask?.cancel()
                self.deferredResumeTask = nil
                if !merged.keepExistingStart {
                    self.interruptionBeganAt = Date()
                }
                self.userPausedDuringInterruption =
                    merged.userPaused
                self.wasPlayingBeforeInterruption =
                    merged.wasPlaying
                DebugLog.log("interrupt", "began",
                    "wasPlaying=\(self.wasPlayingBeforeInterruption) "
                    + "nested=\(merged.keepExistingStart) "
                    + "mix=\(self.settings.notificationMixPlayback) "
                    + "state=\(self.state) "
                    + self.debugSnapshot)
                if self.wasPlayingBeforeInterruption,
                   !self.userPausedDuringInterruption {
                    if self.settings.notificationMixPlayback,
                       self.keepPlayingMixed() {
                        // 通知混音：不暂停，降音量共存
                    } else {
                        self.pauseForInterruption()
                    }
                }
            case .ended:
                if self.mixDucked {
                    // 混音播报结束：恢复音量，确保在播，
                    // 不走暂停恢复判定（全程没暂停）
                    self.restoreMixDuck()
                    if self.state == .playing
                        || self.state == .synthesizing {
                        _ = self.configureAudioSession()
                        if let player = self.player,
                           !player.isPlaying {
                            _ = player.play()
                        }
                        DebugLog.log("interrupt",
                            "mix_ended_keep_playing",
                            "state=\(self.state)")
                        self.clearInterruptionAccounting()
                        return
                    }
                }
                let duration = self.interruptionBeganAt
                    .map { Date().timeIntervalSince($0) } ?? 0
                let otherAudioPlaying = AVAudioSession.sharedInstance()
                    .secondaryAudioShouldBeSilencedHint
                DebugLog.log("interrupt", "ended",
                    "shouldResume=\(shouldResume) "
                    + "duration=\(String(format: "%.1f", duration))s "
                    + "otherAudio=\(otherAudioPlaying) "
                    + "wasPlaying=\(self.wasPlayingBeforeInterruption) "
                    + "userPaused=\(self.userPausedDuringInterruption)")
                // 路由暂停等重连时恢复归路由管（D-145）：
                // 耳机还没戴回不改走扬声器自动恢复；
                // 已戴回但路由恢复当时因中断失败的，
                // 中断结束在此补续一次
                if self.routePausedAwaitingReconnect {
                    let hasPrivate = AVAudioSession.sharedInstance()
                        .currentRoute.outputs.contains {
                            AudioRoutePolicy.isPrivateOutput(
                                portTypeRawValue:
                                    $0.portType.rawValue)
                        }
                    DebugLog.log("route", "interrupt_ended",
                        "hasPrivate=\(hasPrivate) "
                        + "state=\(self.state)")
                    self.clearInterruptionAccounting()
                    if hasPrivate, self.state == .paused {
                        let resumed = self.resume()
                        DebugLog.log("route", "resume_result",
                            "ok=\(resumed) "
                            + "state=\(self.state) "
                            + "via=interrupt_ended")
                        if resumed {
                            self.routePausedAwaitingReconnect =
                                false
                        }
                    }
                    return
                }
                if AudioInterruptionPolicy.shouldAutoResume(
                    wasPlayingBeforeInterruption:
                        self.wasPlayingBeforeInterruption,
                    userPausedDuringInterruption:
                        self.userPausedDuringInterruption,
                    shouldResumeHint: shouldResume,
                    interruptionDuration: duration,
                    otherAudioPlaying: otherAudioPlaying) {
                    self.attemptInterruptionResume()
                } else if AudioInterruptionPolicy.shouldDeferResume(
                    wasPlayingBeforeInterruption:
                        self.wasPlayingBeforeInterruption,
                    userPausedDuringInterruption:
                        self.userPausedDuringInterruption,
                    shouldResumeHint: shouldResume,
                    interruptionDuration: duration,
                    otherAudioPlaying: otherAudioPlaying) {
                    // 其它音频仍在播：挂起，等其结束通知
                    DebugLog.log("interrupt", "resume_deferred")
                    self.deferredInterruptionResume = true
                    self.startDeferredResumeWatchdog()
                } else {
                    DebugLog.log("interrupt", "resume_skipped")
                    self.clearInterruptionAccounting()
                }
            @unknown default:
                break
            }
        }
    }

    /// 其它非混音音频结束（D-141）：有挂起的延迟
    /// 恢复则此时续播；无挂起不做任何事（不擅自
    /// 续播用户手动暂停的朗读）。
    @objc private nonisolated func handleSilenceHint(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionSilenceSecondaryAudioHintTypeKey]
                as? UInt,
              let type = AVAudioSession.SilenceSecondaryAudioHintType(
                rawValue: raw) else { return }
        Task { @MainActor in
            // 通知混音（D-154）：其它音频（Siri 播报）
            // 开始降朗读音量、结束恢复，全程不暂停
            if self.settings.notificationMixPlayback,
               self.state == .playing
                || self.state == .synthesizing {
                if type == .begin {
                    self.applyMixDuck()
                    DebugLog.log("interrupt", "mix_duck",
                        "via=silence_hint_begin")
                    return
                }
                if type == .end, self.mixDucked {
                    self.restoreMixDuck()
                    DebugLog.log("interrupt", "mix_unduck",
                        "via=silence_hint_end")
                    return
                }
            }
            guard type == .end, self.deferredInterruptionResume,
                  !self.userPausedDuringInterruption,
                  self.wasPlayingBeforeInterruption else { return }
            self.deferredInterruptionResume = false
            self.deferredResumeTask?.cancel()
            self.deferredResumeTask = nil
            DebugLog.log("interrupt", "silence_hint_resume")
            self.attemptInterruptionResume()
        }
    }

    /// 音频路由变化（D-144）：AirPods 取下一只/
    /// 两只都取下/耳机断开自动暂停，戴回/重连
    /// 恢复。全部路由事件记面包屑（原因/前后
    /// 输出端口与声道数），真机判别单耳信号形态。
    @objc private nonisolated func handleRouteChange(
        _ notification: Notification) {
        let info = notification.userInfo
        let reasonRaw = info?[
            AVAudioSessionRouteChangeReasonKey] as? UInt
        let previous = info?[
            AVAudioSessionRouteChangePreviousRouteKey]
            as? AVAudioSessionRouteDescription
        Task { @MainActor in
            let current = AVAudioSession.sharedInstance()
                .currentRoute
            func describe(
                _ route: AVAudioSessionRouteDescription?)
                -> String {
                guard let route else { return "-" }
                return route.outputs.map {
                    "\($0.portType.rawValue)"
                        + "(ch=\($0.channels?.count ?? -1))"
                }.joined(separator: "+")
            }
            func privateChannels(
                _ route: AVAudioSessionRouteDescription?)
                -> (hasPrivate: Bool, bluetoothChannels: Int) {
                guard let route else { return (false, 0) }
                var hasPrivate = false
                var channels = 0
                for output in route.outputs {
                    if AudioRoutePolicy.isPrivateOutput(
                        portTypeRawValue:
                            output.portType.rawValue) {
                        hasPrivate = true
                    }
                    if output.portType == .bluetoothA2DP
                        || output.portType == .bluetoothLE {
                        channels = max(
                            channels,
                            output.channels?.count ?? 0)
                    }
                }
                return (hasPrivate, channels)
            }
            let prev = privateChannels(previous)
            let curr = privateChannels(current)
            let reason = Int(reasonRaw ?? 0)
            let action = AudioRoutePolicy.action(
                reason: reason,
                previousHadPrivateOutput: prev.hasPrivate,
                currentHasPrivateOutput: curr.hasPrivate,
                previousBluetoothChannels:
                    prev.bluetoothChannels,
                currentBluetoothChannels:
                    curr.bluetoothChannels,
                isPlayingOrSynthesizing:
                    self.state == .playing
                    || self.state == .synthesizing,
                awaitingReconnectResume:
                    self.routePausedAwaitingReconnect,
                // 中断先到已暂停时路由后到（D-145）：
                // 中断前在播且用户没手动暂停的仍记
                // 等待重连，防中断 ended 走扬声器恢复
                interruptionPausedWasPlaying:
                    (self.interruptionBeganAt != nil
                        || self.deferredInterruptionResume)
                    && self.wasPlayingBeforeInterruption
                    && !self.userPausedDuringInterruption)
            DebugLog.log("route", "change",
                "reason=\(reason) "
                + "prev=[\(describe(previous))] "
                + "curr=[\(describe(current))] "
                + "action=\(action) state=\(self.state) "
                + "awaiting=\(self.routePausedAwaitingReconnect) "
                + self.debugSnapshot)
            switch action {
            case .pauseAwaitReconnect:
                self.routePausedAwaitingReconnect = true
                // 恢复改归路由管：取消中断自动恢复，
                // 中断 ended 只在耳机已回来时补续
                // （handleInterruption 路由分支，D-145）
                if self.interruptionBeganAt != nil
                    || self.deferredInterruptionResume {
                    self.userPausedDuringInterruption = true
                    self.deferredInterruptionResume = false
                    self.interruptionResumeTask?.cancel()
                    self.interruptionResumeTask = nil
                }
                self.pauseForInterruption()
            case .resume:
                self.routePausedAwaitingReconnect = false
                let resumed = self.resume()
                DebugLog.log("route", "resume_result",
                    "ok=\(resumed) state=\(self.state)")
                if !resumed, self.state == .paused {
                    // 恢复失败保留等待，下一次路由
                    // 事件再试，不假装已恢复
                    self.routePausedAwaitingReconnect = true
                }
            case .none:
                break
            }
        }
    }

    private func clearInterruptionAccounting() {
        wasPlayingBeforeInterruption = false
        interruptionBeganAt = nil
        userPausedDuringInterruption = false
        deferredInterruptionResume = false
        deferredResumeTask?.cancel()
        deferredResumeTask = nil
    }

    /// 当前输出音量口径：睡眠淡出 × 混音降音量
    private func currentOutputVolume() -> Double {
        AudioInterruptionPolicy.outputVolume(
            baseVolume: currentMinuteFadeVolume(),
            mixDucked: mixDucked)
    }

    private func applyMixDuck() {
        mixDucked = true
        player?.setVolume(Float(currentOutputVolume()),
                          fadeDuration: 0.3)
    }

    private func restoreMixDuck() {
        guard mixDucked else { return }
        mixDucked = false
        player?.setVolume(Float(currentOutputVolume()),
                          fadeDuration: 0.3)
    }

    /// 通知混音保持播放（D-154）：会话以
    /// mixWithOthers+duckOthers 重激活成功才算
    /// 混音成立，降音量继续播；激活失败回落
    /// 暂停+ended 自动恢复，不假装混音无声。
    private func keepPlayingMixed() -> Bool {
        guard configureAudioSession() else {
            DebugLog.log("interrupt", "mix_failed_fallback_pause")
            return false
        }
        applyMixDuck()
        if let player, !player.isPlaying,
           state == .playing {
            _ = player.play()
        }
        if speechSynthesizer.isPaused {
            _ = speechSynthesizer.continueSpeaking()
        }
        DebugLog.log("interrupt", "mix_keep_playing",
            "state=\(state) " + debugSnapshot)
        return true
    }

    /// 延迟恢复看门狗（D-154）：轮询其它音频
    /// 提示位，消失即恢复，超时放弃清记账；
    /// silence 结束通知漏发也不永久挂起。
    private func startDeferredResumeWatchdog() {
        deferredResumeTask?.cancel()
        let startedAt = Date()
        deferredResumeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(
                    AudioInterruptionPolicy
                        .deferredResumePollSeconds
                        * 1_000_000_000))
                guard let self, !Task.isCancelled,
                      self.deferredInterruptionResume,
                      self.wasPlayingBeforeInterruption,
                      !self.userPausedDuringInterruption
                else { return }
                let other = AVAudioSession.sharedInstance()
                    .secondaryAudioShouldBeSilencedHint
                switch AudioInterruptionPolicy
                    .deferredResumeDecision(
                        otherAudioPlaying: other,
                        deferredElapsedSeconds:
                            Date().timeIntervalSince(startedAt)) {
                case .resumeNow:
                    self.deferredInterruptionResume = false
                    DebugLog.log("interrupt",
                        "deferred_watchdog_resume")
                    self.attemptInterruptionResume()
                    return
                case .giveUp:
                    DebugLog.log("interrupt",
                        "deferred_watchdog_give_up")
                    self.clearInterruptionAccounting()
                    return
                case .keepWaiting:
                    continue
                }
            }
        }
    }

    /// 中断结束自动恢复（D-141）：会话重激活/播放器
    /// play 偶发失败时有限次间隔重试；全部失败保持
    /// 暂停态（不假装 playing 无声卡死），用户可手动续。
    private func attemptInterruptionResume() {
        interruptionResumeTask?.cancel()
        interruptionResumeTask = Task { @MainActor [weak self] in
            for delay in AudioInterruptionPolicy
                .resumeRetryDelaysSeconds {
                if delay > 0 {
                    try? await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard let self, !Task.isCancelled,
                      self.wasPlayingBeforeInterruption,
                      !self.userPausedDuringInterruption
                else { return }
                if self.state == .playing
                    || self.state == .synthesizing {
                    // 已在播（混音/远程恢复抢先）：
                    // 恢复目标已达成，清记账不重复续
                    self.clearInterruptionAccounting()
                    return
                }
                guard self.state == .paused else { return }
                let resumed = self.resume(
                    fromInterruptionResume: true)
                DebugLog.log("interrupt", "resume_attempt",
                    "delay=\(delay)s ok=\(resumed)")
                if resumed {
                    self.clearInterruptionAccounting()
                    return
                }
            }
            self?.clearInterruptionAccounting()
        }
    }

    /// 进后台处理（App scenePhase 调用，D-40）：后台播放关则自动暂停，
    /// 开则不暂停——容器内能否真后台取决于宿主保活，宿主被系统
    /// 挂起时本代码不运行，救不了（设置文案已注明）。
    func handleEnterBackground(backgroundPlaybackEnabled: Bool,
                               action: BackgroundPauseAction = .none) {
        DebugLog.log("play", "enter_background",
            "bgPlayback=\(backgroundPlaybackEnabled) "
            + "action=\(action) state=\(state) "
            + debugSnapshot)
        guard BackgroundPauseAction.shouldPause(
            action: action,
            backgroundPlaybackEnabled: backgroundPlaybackEnabled)
        else { return }
        pause()
    }

    /// 远程命令上下句：停当前句音频放行播放循环，循环消费跳转目标。
    func jumpToSentence(_ index: Int) {
        DebugLog.log("play", "jump_request",
            "from=\(currentSentenceIndex) to=\(index) "
            + "active=\(isActive)")
        guard isActive, sentences.indices.contains(index) else { return }
        pendingJump = index
        // 跳句作废暂停取消记账（D-151）：暂停中跳句
        // 停掉的旧句回调不该让 resume 重读旧句，
        // 目标句由播放循环消费跳转后接管
        offlineUtteranceCancelledWhilePaused = false
        onlinePlayerFailedWhilePaused = false
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        player?.stop()
        player = nil
        playbackContinuation?.resume()
        playbackContinuation = nil
        // 合成中/暂停等待中跳转：放行暂停等待，循环先消费跳转再按
        // pauseRequested 决定是否继续等（暂停态跳句后仍暂停）
        pauseContinuation?.resume()
        pauseContinuation = nil
    }

    private func updateNowPlaying() {
        // 章末自然播完停在 idle 但书/章身份保留时
        // 不清 Now Playing（D-159）：清掉后系统不再
        // 把本应用当 Now Playing 应用，耳机 play
        // 命令不投递（srv 2026-12-31 章末停止后按
        // 耳机无反应，日志无命令到达）。保留信息+
        // playbackState=paused，远程身份仍在；手动
        // 停止清身份后才清信息。playbackState 此前
        // 从未设置，系统侧状态恒 unknown，一并补。
        guard isActive || currentBookID != nil else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        var info: [String: Any] = [:]
        // 显示内容档（D-79）：书名+章名/章名+书名/当前句
        let composed = NowPlayingStyle.compose(
            style: settings.nowPlayingStyle, book: nowPlayingTitle,
            chapter: nowPlayingChapter,
            sentence: sentences.indices.contains(currentSentenceIndex)
                ? sentences[currentSentenceIndex] : "")
        info[MPMediaItemPropertyTitle] = composed.title
        if !composed.subtitle.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = composed.subtitle
            info[MPMediaItemPropertyArtist] = composed.subtitle
        }
        // 进度以句为单位映射：总句数作时长、当前句作已播，锁屏进度条成比例
        info[MPMediaItemPropertyPlaybackDuration] = Double(max(sentences.count, 1))
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] =
            Double(max(currentSentenceIndex, 0))
        info[MPNowPlayingInfoPropertyPlaybackRate] = state == .playing ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState =
            state == .playing || state == .synthesizing
            ? .playing : .paused
    }

    /// 从指定句开始朗读（sentences 应为已过滤文本的句子）。
    /// 换章/重播走这里：旧缓存全部失效。
    func play(sentences: [String], from startIndex: Int = 0, settings: TTSSettings,
              title: String = "", chapterTitle: String = "",
              pauseOverrides: [Int: Int] = [:], dialogueFlags: [Bool] = [],
              nrsConfig: NRSConfig? = nil,
              pronunciationRules: [PronunciationRule] = [],
              isPreview: Bool = false, resetSleepTimer: Bool = true,
              isFinalSleepChapter: Bool = false,
              bookID: UUID? = nil, chapterIndex: Int = -1,
              paragraphIndices: [Int] = []) {
        // 自动续章保留原睡眠截止（H1）；试听清回调防误续章（H2）
        let preservedDeadline = (resetSleepTimer || isPreview)
            ? nil : sleepDeadline
        // 跨章连续时网络降级状态保留（D-121），
        // 新章首句继续本地、探活补满后恢复在线
        let preservedFallback = !isPreview && isNetworkFallbackOffline
        stop()
        isNetworkFallbackOffline = preservedFallback
        // 手动开始的首句记手动指定（D-151）：自动
        // 续章 resetSleepTimer=false、试听不记，
        // 降级保留时首句已缓存播落盘不读本地
        manualStartIndex = (!isPreview && resetSleepTimer)
            ? startIndex : nil
        self.isFinalSleepChapter = isPreview ? false : isFinalSleepChapter
        isPreviewPlayback = isPreview
        if isPreview {
            onNaturalFinish = nil
            onRemoteResumeWhenIdle = nil
            sleepDeadline = nil
        }
        guard !sentences.isEmpty else {
            isNetworkFallbackOffline = false
            return
        }
        self.sentences = sentences
        self.settings = settings
        self.nrsConfig = nrsConfig
        self.pronunciationRules = pronunciationRules
        lastSynthesisError = nil
        lastSynthesisRetryable = false
        warnedLastCachedIndex = nil
        warnEpisodeActive = false
        recoveryAnnounced = false
        nowPlayingTitle = title
        nowPlayingChapter = chapterTitle
        currentBookID = isPreview ? nil : bookID
        currentChapterIndex = isPreview ? -1 : chapterIndex
        self.pauseOverrides = pauseOverrides
        self.dialogueFlags = dialogueFlags
        self.paragraphIndices = paragraphIndices
        generation += 1
        let gen = generation
        configureAudioSession()
        if isPreview {
            // 试听不启睡眠定时
        } else if let deadline = preservedDeadline {
            if deadline <= Date() {
                // 章间等待期间已到点：不再续播
                sleepDeadline = nil
                state = .idle
                return
            }
            sleepDeadline = deadline
            armSleepTask(until: deadline)
        } else {
            armSleepTimer(minutes: settings.sleepMinutes)
        }
        DebugLog.log("play", "start",
            "gen=\(gen) from=\(startIndex) "
            + "sentences=\(sentences.count) "
            + "engine=\(settings.engine.rawValue) "
            + "preview=\(isPreview) "
            + "preservedFallback=\(preservedFallback) "
            + "chapter=\(chapterIndex) "
            + "preCacheChars=\(settings.preCacheChars) "
            + "cacheDays=\(settings.audioCacheDays) "
            + "wifiOnly=\(settings.wifiOnlySynthesis) "
            + "sim=\(simulateNetworkOutage)")
        Task { await playFrom(index: startIndex, generation: gen) }
    }

    /// 手动/远程/后台动作暂停：中断期间手动暂停
    /// 取消自动恢复记账（D-141），哪怕状态已是
    /// 中断暂停态、下面的 guard 会直接返回。
    /// 远程 play 入口（D-159）：暂停续播本句；
    /// 章末 idle 身份保留时交协调器续下一章——
    /// resume() 只认 paused，章末停住后耳机 play
    /// 旧实现到达也无动作。面包屑记录判定。
    private func remotePlay() {
        let action = RemoteResumePolicy.action(
            isPaused: state == .paused,
            isIdle: state == .idle,
            hasRetainedBook: currentBookID != nil)
        DebugLog.log("remote", "play_action",
            "action=\(action) state=\(state)")
        switch action {
        case .resume:
            resume()
        case .continueNextChapter:
            _ = onRemoteResumeWhenIdle?()
        case .ignore:
            break
        }
    }

    func pause(fromRemoteCommand: Bool = false) {
        // 手动暂停取消路由重连自动恢复（D-144）；
        // 远程暂停可能是入耳检测发出，保留等待，
        // 戴回时远程播放或路由恢复任一即可续
        if !fromRemoteCommand {
            routePausedAwaitingReconnect = false
        }
        if interruptionBeganAt != nil
            || deferredInterruptionResume {
            // 远程暂停不取消自动恢复（D-154）：Siri
            // 播报/入耳检测常以远程 pause 打断，
            // 记成手动暂停会挡住 ended 自动恢复；
            // 应用内手动暂停才取消
            if AudioInterruptionPolicy
                .pauseCancelsAutoResume(
                    fromRemoteCommand: fromRemoteCommand) {
                userPausedDuringInterruption = true
                deferredInterruptionResume = false
                deferredResumeTask?.cancel()
                deferredResumeTask = nil
                interruptionResumeTask?.cancel()
                interruptionResumeTask = nil
            } else {
                DebugLog.log("interrupt",
                    "remote_pause_keeps_auto_resume")
            }
        }
        pauseForInterruption()
    }

    private func pauseForInterruption() {
        DebugLog.log("play", "pause",
            "state=\(state) " + debugSnapshot)
        guard state == .playing || state == .synthesizing else { return }
        pauseRequested = true
        // 冻结淡出（D-54）：取消按章渐弱任务，音量定格
        // 到当前分钟淡出口径（无分钟淡出回满），继续时重排
        sleepFadeTask?.cancel()
        sleepFadeTask = nil
        if let player {
            player.setVolume(Float(currentOutputVolume()),
                             fadeDuration: 0)
        }
        player?.pause()
        if speechSynthesizer.isSpeaking, !speechSynthesizer.isPaused {
            speechSynthesizer.pauseSpeaking(at: .word)
        }
        state = .paused
        updateNowPlaying()
        // 暂停保留缓存，预合成继续补满
    }

    /// 继续朗读。返回是否真正启动（D-141）：会话
    /// 重激活失败、播放器 play()/合成器 continue
    /// 返回 false 时回滚暂停态返回 false，供中断
    /// 自动恢复重试；旧实现吞失败置 playing，
    /// 表现为假播放无声、播放循环永不推进。
    /// 降级状态文案点按立即重试网络（D-157）：
    /// 与手动恢复播放同口径强制重试（摘当前句起
    /// 网络类失败记账、清边界超时、补缓存、确保
    /// 探活在跑），不等退避到期/探活轮询。返回
    /// 是否已发起；未降级/离线引擎/试听不发起。
    @discardableResult
    func retryOnlineNow() -> Bool {
        guard NetworkFallbackPolicy
            .shouldForceOnlineRetryOnTap(
                isDegraded: isNetworkFallbackOffline,
                engineIsOffline: settings.engine == .offline,
                isPreview: isPreviewPlayback) else {
            return false
        }
        forceOnlineRetry(source: "tap")
        return true
    }

    /// 强制重试在线共用实现（D-151/D-157）：
    /// 手动恢复播放与状态文案点按同口径。轮次
    /// 保留，再失败退避继续拉长。
    private func forceOnlineRetry(source: String) {
        let forced = NetworkFallbackPolicy
            .forcedRetryIndices(
                retryableFailedIndices:
                    failedRetryableIndices,
                currentIndex: currentSentenceIndex)
        for index in forced {
            failedIndices.remove(index)
            failedRetryableIndices.remove(index)
            failedAt[index] = nil
        }
        if let timedOut = boundaryTimedOutIndex,
           timedOut >= currentSentenceIndex {
            boundaryTimedOutIndex = nil
        }
        DebugLog.log("fallback", "resume_force_retry",
            "source=\(source) "
            + "forced=[\(DebugLog.ranges(forced))] "
            + "probeRunning=\(fallbackProbeTask != nil) "
            + debugSnapshot)
        refillCache()
        startFallbackProbe()
    }

    @discardableResult
    func resume(fromInterruptionResume: Bool = false) -> Bool {
        DebugLog.log("play", "resume_request",
            "state=\(state) fromInterrupt=\(fromInterruptionResume) "
            + debugSnapshot)
        guard state == .paused else { return false }
        // 会话激活失败保留中断记账：自动恢复重试与
        // ended 后续播都还要靠它，不能先清（D-141）
        guard configureAudioSession() else { return false }
        pauseRequested = false
        if offlineUtteranceCancelledWhilePaused {
            // 本句合成被系统取消：重读本句，播放循环
            // 仍在 waitForPlaybackEnd 等本句结束
            offlineUtteranceCancelledWhilePaused = false
            guard sentences.indices.contains(currentSentenceIndex)
            else {
                pauseRequested = true
                return false
            }
            speakOffline(sentence: sentences[currentSentenceIndex])
            state = .playing
        } else if speechSynthesizer.isPaused {
            guard speechSynthesizer.continueSpeaking() else {
                pauseRequested = true
                return false
            }
            state = .playing
        } else if let player {
            if onlinePlayerFailedWhilePaused {
                onlinePlayerFailedWhilePaused = false
                player.currentTime = 0
            }
            guard player.play() else {
                pauseRequested = true
                state = .paused
                updateNowPlaying()
                return false
            }
            state = .playing
            startWarnWatch(index: currentSentenceIndex,
                           generation: generation)
        } else {
            state = .synthesizing
        }
        pauseContinuation?.resume()
        pauseContinuation = nil
        // 继续播放按剩余时间重排淡出（D-54）
        if let player {
            applySleepFade(to: player,
                           isLastSentence: currentSentenceIsLast,
                           audioRemaining: max(
                               player.duration - player.currentTime, 0))
        }
        updateNowPlaying()
        // 续播成功才清中断记账；手动续播同时取消
        // 挂起的自动恢复重试，ended 不再重复续
        clearInterruptionAccounting()
        // 暂停期间失败句重置守望停摆（D-149），
        // 恢复播放立即补一轮到期重置+补缓存。
        // 降级中手动恢复播放是明确重试信号
        // （D-151）：当前句起网络类失败句不等退避
        // 到期（后段最长 300 秒）立即摘记账重排，
        // 并确保探活在跑（探活可能已宣布退出/
        // 跳句取消），否则网络已好也长时间不尝试
        // 在线。轮次保留，再失败退避继续拉长。
        if NetworkFallbackPolicy
            .shouldForceOnlineRetryOnResume(
                isDegraded: isNetworkFallbackOffline,
                engineIsOffline: settings.engine == .offline,
                isPreview: isPreviewPlayback,
                fromInterruptionResume:
                    fromInterruptionResume) {
            forceOnlineRetry(source: "resume")
        } else {
            refillCache()
        }
        if !fromInterruptionResume {
            interruptionResumeTask?.cancel()
            interruptionResumeTask = nil
        }
        return true
    }

    /// 播前暂停等待：合成中被暂停时在此挂起，resume/跳句放行。
    private func waitIfPaused(generation gen: Int) async {
        while pauseRequested, pendingJump == nil, gen == generation {
            await withCheckedContinuation { continuation in
                pauseContinuation = continuation
            }
        }
    }

    /// 手动停止入口：连带清自然播完回调与睡眠截止（审计 H2），
    /// 防停止后再试听/重播误触发续章。play 内部的 stop 不清，
    /// 自动续章靠 preservedDeadline 传递。
    func stopAndClearCallbacks() {
        onNaturalFinish = nil
        onRemoteResumeWhenIdle = nil
        sleepDeadline = nil
        stop()
    }

    func stop() {
        DebugLog.log("play", "stop",
            "state=\(state) " + debugSnapshot)
        generation += 1
        fallbackProbeTask?.cancel(); fallbackProbeTask = nil
        cacheRetryTask?.cancel(); cacheRetryTask = nil
        warnWatchTask?.cancel(); warnWatchTask = nil
        promptTask?.cancel(); promptTask = nil
        promptPlayer?.stop(); promptPlayer = nil
        if promptSynthesizer.isSpeaking {
            promptSynthesizer.stopSpeaking(at: .immediate)
        }
        isNetworkFallbackOffline = false
        warnedLastCachedIndex = nil
        warnEpisodeActive = false
        recoveryAnnounced = false
        manualStartIndex = nil
        lastSentenceEndedAt = nil
        lastCompletedIndex = nil
        clearCache()
        sleepTask?.cancel()
        sleepTask = nil
        // 手动停立即停、不淡出，淡出状态全清（D-54），
        // 下次播放音量从满开始
        sleepFadeTask?.cancel()
        sleepFadeTask = nil
        isFinalSleepChapter = false
        currentSentenceIsLast = false
        player?.stop()
        player = nil
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        playbackContinuation?.resume() // stop 不触发 delegate，手动放行等待中的循环
        playbackContinuation = nil
        currentSentenceIndex = -1
        currentBookID = nil
        currentChapterIndex = -1
        pauseRequested = false
        pendingJump = nil
        clearInterruptionAccounting()
        mixDucked = false
        routePausedAwaitingReconnect = false
        interruptionResumeTask?.cancel()
        interruptionResumeTask = nil
        offlineUtteranceCancelledWhilePaused = false
        onlinePlayerFailedWhilePaused = false
        currentUtterance = nil
        pauseContinuation?.resume()
        pauseContinuation = nil
        if state != .idle { state = .idle }
        isPreviewPlayback = false
        updateNowPlaying()
    }

    /// 设置变更同步（TTSView 调用）：音色/语速/音调/区域变了则失效
    /// 已缓存与合成中音频并按新设置补缓存；只改提前缓存字符数则
    /// 保留已有缓存、按新目标补齐。当前正在播的音频不受影响。
    /// 读音规则变更（D-72）：朗读中改规则失效已合成缓存，
    /// 后续句按新读音合成；正在播的音频不受影响
    func updatePronunciationRules(_ rules: [PronunciationRule]) {
        guard rules != pronunciationRules else { return }
        pronunciationRules = rules
        guard isActive else { return }
        clearCache()
        refillCache()
    }

    func updateSettings(_ newSettings: TTSSettings, nrsConfig: NRSConfig? = nil) {
        // 只在真正改变单句音频的指纹变化时失效缓存（D-52
        // 与缓存键同口径）：改段落停顿/韵律间隔等播放器侧
        // 参数不再误清已合成音频
        let synthesisChanged = Self.synthesisContextFingerprint(
                settings: newSettings, nrsConfig: nrsConfig)
            != Self.synthesisContextFingerprint(
                settings: settings, nrsConfig: self.nrsConfig)
        let sleepChanged = newSettings.sleepMinutes != settings.sleepMinutes
        let exclusiveChanged = newSettings.exclusiveAudio
            != settings.exclusiveAudio
        let mixChanged = newSettings.notificationMixPlayback
            != settings.notificationMixPlayback
        let nowPlayingChanged = newSettings.nowPlayingStyle
            != settings.nowPlayingStyle
        let fadeChanged = newSettings.sleepFadeEnabled
            != settings.sleepFadeEnabled
        settings = newSettings
        // 播放中改睡眠定时立即重排（审计 H1），0=取消
        if sleepChanged, isActive {
            armSleepTimer(minutes: newSettings.sleepMinutes)
        }
        // 播放中开关淡出立即生效（D-54）：关则音量回满、
        // 取消按章渐弱；开则按当前剩余时间补上渐弱
        if fadeChanged, isActive, let player {
            if !newSettings.sleepFadeEnabled {
                sleepFadeTask?.cancel()
                sleepFadeTask = nil
                player.setVolume(1, fadeDuration: 0)
            } else if state == .playing {
                applySleepFade(
                    to: player,
                    isLastSentence: currentSentenceIsLast,
                    audioRemaining: max(
                        player.duration - player.currentTime, 0))
            }
        }
        self.nrsConfig = nrsConfig
        // 独占音频/锁屏显示档朗读中改立即生效（D-79）
        if (exclusiveChanged || mixChanged), isActive {
            configureAudioSession()
        }
        if mixChanged,
           !newSettings.notificationMixPlayback {
            restoreMixDuck()
        }
        if nowPlayingChanged, isActive { updateNowPlaying() }
        DebugLog.log("settings", "update",
            "synthesisChanged=\(synthesisChanged) "
            + "engine=\(newSettings.engine.rawValue) "
            + "preCacheChars=\(newSettings.preCacheChars)")
        guard isActive else { return }
        if synthesisChanged {
            clearCache()
            // 换引擎/音色后降级状态作废，按新设置重新判定
            isNetworkFallbackOffline = false
            recoveryAnnounced = false
            fallbackProbeTask?.cancel(); fallbackProbeTask = nil
        }
        refillCache()
    }

    /// 清内存缓存（审计 M5）：「立即清除缓存」连带失效预合成，
    /// 合成中任务取消，已播句不受影响、后续句重新合成。
    func clearMemoryCache() {
        guard isActive else { return }
        clearCache()
        refillCache()
    }

    /// 模拟断网开关（D-122）：开=后续在线合成强制
    /// 网络类失败（落盘缓存不读），内存缓存只留当前起
    /// 4 句，快速走到最后一句缓存提醒→本地接读；
    /// 关=模拟恢复，清失败记账立即补缓存，降级中则
    /// 探活补满窗口后下一句恢复在线（D-121 同链）。
    func setSimulateNetworkOutage(_ on: Bool) {
        DebugLog.log("debug", "simulate_outage",
            "on=\(on) " + debugSnapshot)
        guard on != simulateNetworkOutage else { return }
        simulateNetworkOutage = on
        guard isActive, settings.engine != .offline else { return }
        if on {
            if let keep = NetworkFallbackPolicy
                .simulatedKeepThroughIndex(
                    currentIndex: currentSentenceIndex) {
                audioCache = audioCache.filter { $0.key <= keep }
                pendingQueue.removeAll { $0 > keep }
            }
            clearFailureBookkeeping()
        } else {
            failedIndices = failedIndices.filter {
                $0 <= currentSentenceIndex
            }
            failedRetryableIndices = failedRetryableIndices
                .filter { $0 <= currentSentenceIndex }
            failedAt = failedAt.filter {
                $0.key <= currentSentenceIndex
            }
            failedRounds = failedRounds.filter {
                $0.key <= currentSentenceIndex
            }
        }
        refillCache()
        publishCacheProgress()
    }

    /// 过滤规则变更时失效缓存（规则对已切句文本的完整生效在下次朗读；
    /// 已缓存音频先作废重合成，不播旧规则的预合成结果）。
    func invalidateCache() {
        guard isActive else { return }
        clearCache()
        refillCache()
    }

    private func publishCacheProgress() {
        // 离线直读无合成缓存，进度清零不误报（D-79）
        guard settings.engine != .offline else {
            cacheProgress = SynthesisCacheProgress()
            return
        }
        cacheProgress = SynthesisCacheProgress.compute(
            sentenceLengths: sentences.map(\.count),
            currentIndex: currentSentenceIndex,
            cachedIndices: effectiveCachedIndices,
            targetChars: settings.preCacheChars,
            synthesizingIndices: Set(inFlight.keys)
                .union(pendingQueue))
    }

    private func clearCache() {
        DebugLog.log("cache", "clear", debugSnapshot)
        settingsVersion += 1
        for entry in inFlight.values { entry.task.cancel() }
        inFlight = [:]
        pendingQueue = []
        audioCache = [:]
        diskCachedIndices = []
        clearFailureBookkeeping()
        inFlightStartedAt = [:]
        boundaryTimedOutIndex = nil
        runningCount = 0
        publishCacheProgress()
    }

    // MARK: - 提前缓存调度

    /// 按 preCacheChars 目标把后续句子排进合成队列（最多 2 并行）。
    private func refillCache() {
        // 离线引擎逐句直读不预合成（D-79）
        guard settings.engine != .offline else {
            publishCacheProgress()
            return
        }
        guard currentSentenceIndex >= 0, !sentences.isEmpty else { return }
        let end = NetworkFallbackPolicy.degradedRefillEnd(
            windowEnd: PreCachePlanner.cacheEndIndex(
                sentenceLengths: sentences.map(\.count),
                currentIndex: currentSentenceIndex,
                targetChars: settings.preCacheChars),
            currentIndex: currentSentenceIndex,
            sentenceCount: sentences.count,
            isDegraded: isNetworkFallbackOffline)
        // 先探盘（D-138）：重启前落盘的窗口句直接
        // 计入已缓存，不排合成队列等任务逐个命中
        probeDiskCache(window: currentSentenceIndex..<end)
        // 失败句间隔重置（D-140）：到时间的网络类
        // 失败句摘记账重排，补满提前缓存目标；
        // 未到时间的不重排，不因网络问题频繁请求
        resetEligibleFailedRetries(
            window: currentSentenceIndex..<end)
        // 正在播/暂停的当前句音频已在播放器里，不重复合成
        let start = (state == .playing || state == .paused)
            ? currentSentenceIndex + 1 : currentSentenceIndex
        // 已播过句的排队合成作废（D-142）：本地
        // 朗读推进快，旧队列 FIFO 先合成已过句，
        // 恢复窗口句排在后面迟迟补不上
        pendingQueue.removeAll { $0 < start }
        guard start < end else {
            logRefillIfChanged(windowEnd: end, start: start)
            // 窗口缩到当前句时也要刷新进度口径（D-54
            // 审计：旧实现直接 return，进度条分母停在旧窗口）
            publishCacheProgress()
            return
        }
        pendingQueue.append(contentsOf:
            DiskCacheProbePolicy.indicesNeedingSynthesis(
                window: start..<end,
                memory: Set(audioCache.keys),
                disk: diskCachedIndices,
                inFlight: Set(inFlight.keys),
                pending: Set(pendingQueue),
                failed: failedIndices,
                simulatingOutage: simulateNetworkOutage))
        // 队列按句序重排（D-158）：重置/强制
        // 重试后追加的近句不排远处句后面
        pendingQueue = NetworkFallbackPolicy
            .prioritizedPendingQueue(pendingQueue)
        logRefillIfChanged(windowEnd: end, start: start)
        pumpQueue()
        publishCacheProgress()
    }

    private func logRefillIfChanged(windowEnd: Int, start: Int) {
        guard DebugLog.isEnabled else { return }
        let signature = debugSnapshot
            + " window=\(start)..<\(windowEnd)"
        guard signature != lastRefillLogSignature else { return }
        lastRefillLogSignature = signature
        DebugLog.log("cache", "refill", signature)
    }

    /// 探盘（D-138）：窗口内未在内存/未探中过的句子
    /// 按当前合成上下文算落盘键，盘上有且未过期即
    /// 记 diskCachedIndices。键计算与合成入口同一
    /// cacheKey（对话音色快照同 pumpQueue），防探中
    /// 的键与播时取的键不一致。模拟断网落盘不读
    /// （D-122），不探；离线引擎无落盘音频不探。
    /// 未探中的不记账，下次补缓存再探——整章下载
    /// 并发落盘的句子能被后续探盘认到。
    private func probeDiskCache(window: Range<Int>) {
        guard settings.engine != .offline,
              !simulateNetworkOutage else { return }
        var newlyProbed: [Int] = []
        defer {
            if !newlyProbed.isEmpty {
                DebugLog.log("cache", "probe_hit",
                    "window=\(window.lowerBound)..<\(window.upperBound) "
                    + "hits=[\(DebugLog.ranges(newlyProbed))] "
                    + "keyNext=\(DebugLog.shortKey(diskCacheKey(for: currentSentenceIndex + 1)))")
            }
        }
        for index in window
        where audioCache[index] == nil
            && !diskCachedIndices.contains(index)
            && sentences.indices.contains(index) {
            guard let key = diskCacheKey(for: index),
                  TTSAudioCache.isAvailable(
                    key: key, days: settings.audioCacheDays)
            else { continue }
            diskCachedIndices.insert(index)
            newlyProbed.append(index)
        }
    }

    /// 某句落盘键（当前合成上下文，探盘/load 共用）
    private func diskCacheKey(for index: Int) -> String? {
        guard sentences.indices.contains(index) else { return nil }
        let snapshot = settings.synthesisSettings(
            isDialogue: dialogueFlags.indices.contains(index)
                && dialogueFlags[index])
        return Self.cacheKey(
            sentence: sentences[index], settings: snapshot,
            nrsConfig: nrsConfig,
            pronunciation: pronunciationRules)
    }

    // MARK: - 失败记账与间隔重置（D-140）

    private func clearFailureBookkeeping() {
        failedIndices = []
        failedRetryableIndices = []
        failedAt = [:]
        failedRounds = [:]
    }

    private func recordFailure(index: Int, message: String,
                               retryable: Bool) {
        failedIndices.insert(index)
        if retryable {
            failedRetryableIndices.insert(index)
        } else {
            failedRetryableIndices.remove(index)
        }
        failedAt[index] = Date()
        failedRounds[index] = (failedRounds[index] ?? 0) + 1
        DebugLog.log("synth", "failure_recorded",
            "idx=\(index) retryable=\(retryable) "
            + "round=\(failedRounds[index] ?? 1) "
            + "nextResetSec=\(retryable ? NetworkFallbackPolicy.retryResetDelaySeconds(round: failedRounds[index] ?? 1) : -1) "
            + "msg=\(message) " + debugSnapshot)
        lastSynthesisError = message
        lastSynthesisRetryable = retryable
        startCacheRetryWatch()
    }

    private func clearFailure(index: Int) {
        if failedIndices.contains(index) {
            DebugLog.log("synth", "failure_cleared",
                "idx=\(index) round=\(failedRounds[index] ?? 0)")
        }
        failedIndices.remove(index)
        failedRetryableIndices.remove(index)
        failedAt[index] = nil
        failedRounds[index] = nil
        if boundaryTimedOutIndex == index {
            boundaryTimedOutIndex = nil
        }
    }

    /// 窗口内到重置时间的网络类失败句摘记账，
    /// 由 refillCache 随即重排补缓存（轮次保留，
    /// 再失败间隔拉长）
    private func resetEligibleFailedRetries(
        window: Range<Int>, now: Date = Date()) {
        for index in failedIndices where window.contains(index) {
            guard let at = failedAt[index],
                  NetworkFallbackPolicy.shouldResetFailedRetry(
                    retryable: failedRetryableIndices
                        .contains(index),
                    failedAt: at, now: now,
                    round: failedRounds[index] ?? 1,
                    isDegraded: isNetworkFallbackOffline)
            else { continue }
            DebugLog.log("synth", "failure_reset_due",
                "idx=\(index) round=\(failedRounds[index] ?? 1) "
                + "degraded=\(isNetworkFallbackOffline)")
            failedIndices.remove(index)
            failedRetryableIndices.remove(index)
            failedAt[index] = nil
        }
    }

    /// 失败句重置守望：朗读中每秒看一次，重置时间
    /// 到即 refillCache 重排补满目标窗口，不等下一句
    /// 播完才补（长句期间网络恢复也能提前补上）。
    /// 无网络类失败句即停；stop/clearCache 后自停。
    private func startCacheRetryWatch() {
        guard cacheRetryTask == nil else { return }
        cacheRetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isActive,
                      self.settings.engine != .offline
                else { break }
                try? await Task.sleep(
                    nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                // 暂停时不重置重试（D-149 日志：
                // 暂停/后台 12 分钟对确定性空音频
                // 句反复请求）；恢复播放时 resume
                // 主动 refill，到期失败句随即重排
                if self.state == .playing,
                   !self.failedRetryableIndices.isEmpty {
                    self.refillCache()
                }
            }
            self?.cacheRetryTask = nil
        }
    }

    private func pumpQueue() {
        while runningCount < Self.maxConcurrentSynthesis, !pendingQueue.isEmpty {
            let index = pendingQueue.removeFirst()
            guard sentences.indices.contains(index),
                  audioCache[index] == nil, inFlight[index] == nil else { continue }
            runningCount += 1
            let sentence = sentences[index]
            // 对话句换对话音色合成（D-53），缓存键随音色分键
            let snapshot = settings.synthesisSettings(
                isDialogue: dialogueFlags.indices.contains(index)
                    && dialogueFlags[index])
            let configSnapshot = nrsConfig
            let pronunciationSnapshot = pronunciationRules
            let simulateSnapshot = simulateNetworkOutage
            let gen = generation
            let token = UUID()
            DebugLog.log("synth", "queue_start",
                "idx=\(index) len=\(sentence.count) "
                + "running=\(runningCount) "
                + "pending=[\(DebugLog.ranges(pendingQueue))]")
            let task = Task { [weak self] in
                let result = await Self.synthesize(
                    sentence: sentence, settings: snapshot,
                    nrsConfig: configSnapshot,
                    pronunciation: pronunciationSnapshot,
                    simulateOutage: simulateSnapshot,
                    logContext: "idx=\(index)")
                await self?.synthesisFinished(index: index, token: token,
                                              result: result,
                                              generation: gen)
                return result
            }
            inFlight[index] = (token: token, task: task)
            inFlightStartedAt[index] = Date()
        }
    }

    private func synthesisFinished(index: Int, token: UUID,
                                   result: SynthesisOutcome,
                                   generation gen: Int) {
        // 只认令牌（审计 B M-1）：旧任务不删新任务条目、不动计数
        guard inFlight[index]?.token == token else {
            DebugLog.log("synth", "finished_stale_token",
                "idx=\(index)")
            return
        }
        inFlight[index] = nil
        inFlightStartedAt[index] = nil
        runningCount = max(runningCount - 1, 0)
        if gen != generation {
            DebugLog.log("synth", "finished_stale_generation",
                "idx=\(index) gen=\(gen) current=\(generation)")
        }
        if gen == generation {
            switch result {
            case .success(let data):
                if NetworkFallbackPolicy
                    .shouldDiscardSimulatedSuccess(
                        simulating: simulateNetworkOutage,
                        index: index,
                        currentIndex: currentSentenceIndex) {
                    // 断网前发出的合成迟到成功：按模拟
                    // 失败记账，不把缓存补回去（D-122）
                    recordFailure(
                        index: index,
                        message: NetworkFallbackPolicy
                            .simulatedFailureMessage,
                        retryable: true)
                } else {
                    DebugLog.log("synth", "finished_success",
                        "idx=\(index) bytes=\(data.count) "
                        + debugSnapshot)
                    audioCache[index] = data
                    clearFailure(index: index)
                }
            case .failure(let message, let retryable):
                if NetworkFallbackPolicy
                    .shouldIgnoreSimulatedFailure(
                        simulating: simulateNetworkOutage,
                        message: message) {
                    // 已模拟恢复：迟到模拟失败不挡补缓存
                    DebugLog.log("synth",
                        "finished_simulated_failure_ignored",
                        "idx=\(index)")
                } else {
                    // 预合成失败逐句记账（D-140）：
                    // 已缓存的继续播，网络类失败间隔
                    // 重置重试补窗口，不永久排除
                    recordFailure(index: index,
                                  message: message,
                                  retryable: retryable)
                }
            }
        }
        pumpQueue()
        publishCacheProgress()
    }

    /// 取某句音频：缓存命中直返；合成中/排队中等待。
    /// 边界口径（D-140）：已证实网络类失败的句不再
    /// 播到时整轮重试长静默（间隔重置重试已在补
    /// 窗口阶段给了多次机会），立即返回 nil 降级
    /// 本地；连续朗读边界合成中只等 3 秒宽限，超时
    /// 先本地接读、任务后台继续补缓存；冷启动/跳句
    /// 首句 12 秒上限同口径（D-155），试听不限时。
    /// 配置类失败返回 nil
    /// 由播放循环明确报错。
    private func audioData(for index: Int, generation gen: Int) async -> Data? {
        let waitLimit = NetworkFallbackPolicy.boundaryWaitSeconds(
            isContinuousBoundary: lastCompletedIndex == index - 1,
            knownRetryableFailure: failedRetryableIndices
                .contains(index),
            isPreview: isPreviewPlayback)
        let deadline = waitLimit.map {
            Date().addingTimeInterval($0)
        }
        let waitStartedAt = Date()
        DebugLog.log("boundary", "audio_wait_start",
            "idx=\(index) waitLimit="
            + (waitLimit.map { "\($0)s" } ?? "none")
            + " continuous=\(lastCompletedIndex == index - 1) "
            + "knownNetFailure=\(failedRetryableIndices.contains(index)) "
            + debugSnapshot)
        while gen == generation {
            if let data = audioCache[index] {
                DebugLog.log("boundary", "audio_memory_hit",
                    "idx=\(index) waitedMs="
                    + "\(Int(Date().timeIntervalSince(waitStartedAt) * 1000))")
                return data
            }
            // 探盘命中句播时直接 load（D-138），不排
            // 合成队列；load 落空（探后被清/过期）摘
            // 记账落回正常合成路径，不假装已缓存
            if diskCachedIndices.contains(index),
               !simulateNetworkOutage {
                if let key = diskCacheKey(for: index),
                   let data = TTSAudioCache.load(
                    key: key, days: settings.audioCacheDays) {
                    DebugLog.log("boundary", "audio_disk_hit",
                        "idx=\(index) key=\(DebugLog.shortKey(key)) "
                        + "bytes=\(data.count)")
                    audioCache[index] = data
                    return data
                }
                DebugLog.log("boundary", "audio_disk_load_miss",
                    "idx=\(index) probedButLoadFailed=true "
                    + debugSnapshot)
                diskCachedIndices.remove(index)
                publishCacheProgress()
            }
            if failedIndices.contains(index) {
                // 已失败记账：网络类降级本地、配置类
                // 报错，都不在播到时再整轮重试静默等
                DebugLog.log("boundary", "audio_failed_bookkeeping",
                    "idx=\(index) "
                    + "retryable=\(failedRetryableIndices.contains(index)) "
                    + "round=\(failedRounds[index] ?? 0) "
                    + "waitedMs=\(Int(Date().timeIntervalSince(waitStartedAt) * 1000)) "
                    + debugSnapshot)
                return nil
            }
            if inFlight[index] == nil {
                // 尚未排进队列（如目标字符数刚调大）：
                // 插队首优先合成当前句
                if !pendingQueue.contains(index) {
                    pendingQueue.insert(index, at: 0)
                } else if let queued = pendingQueue
                    .firstIndex(of: index), queued > 0 {
                    pendingQueue.remove(at: queued)
                    pendingQueue.insert(index, at: 0)
                }
                pumpQueue()
            }
            if let deadline, Date() >= deadline {
                boundaryTimedOutIndex = index
                DebugLog.log("boundary", "audio_wait_timeout",
                    "idx=\(index) "
                    + "inFlightAgeSec=\(inFlightStartedAt[index].map { String(format: "%.1f", Date().timeIntervalSince($0)) } ?? "-") "
                    + debugSnapshot)
                return nil
            }
            // 轮询等合成完成/失败记账/换设置清缓存；
            // stop/跳句由 generation 与播放循环复查
            try? await Task.sleep(nanoseconds: 100_000_000)
            if pendingJump != nil {
                DebugLog.log("boundary", "audio_wait_jump",
                    "idx=\(index) to=\(pendingJump ?? -1)")
                return nil
            }
        }
        DebugLog.log("boundary", "audio_wait_stale",
            "idx=\(index) gen=\(gen) current=\(generation)")
        return nil // stop/换章作废
    }

    // MARK: - 播放循环

    private func playFrom(index: Int, generation gen: Int) async {
        var i = index
        // 手动指定句（D-151）：手动开始首句/跳句目标，
        // 消费一次；降级中已缓存时播落盘不读本地
        var manualTargetIndex = manualStartIndex
        manualStartIndex = nil
        while i < sentences.count {
            guard gen == generation else { return }
            // 远程命令跳句优先消费（D-40）
            if let jump = pendingJump {
                DebugLog.log("play", "jump_consume",
                    "from=\(i) to=\(jump) " + debugSnapshot)
                pendingJump = nil
                lastSentenceEndedAt = nil
                lastCompletedIndex = nil
                // 跳句作废已宣布恢复（D-142）：目标句
                // 未必缓存，探活任务一并作废由离线
                // 分支重起；旧探活自退不清理句柄，
                // startFallbackProbe 被非空句柄永久
                // 挡住，跳一次就再也恢复不了在线
                if isNetworkFallbackOffline {
                    recoveryAnnounced = false
                    fallbackProbeTask?.cancel()
                    fallbackProbeTask = nil
                    fallbackProbeToken = nil
                }
                manualTargetIndex = jump
                i = jump
                continue
            }
            // 恢复在线（D-121）：探活已宣布且本句已缓存，
            // 本句起在线读——即本地已读句的下一句，不重复
            if isNetworkFallbackOffline, recoveryAnnounced,
               effectiveCachedIndices.contains(i) {
                DebugLog.log("fallback", "recovery_consume",
                    "idx=\(i) " + debugSnapshot)
                isNetworkFallbackOffline = false
                recoveryAnnounced = false
                warnedLastCachedIndex = nil
        warnEpisodeActive = false
                fallbackProbeTask?.cancel(); fallbackProbeTask = nil
                lastSynthesisRetryable = false
                // 衔接停顿（D-123）：本地句计划停顿为 0 时
                // 补到正常句间总间隔，不直撞在线句
                await waitTransitionGap(nextIndex: i, generation: gen)
                guard gen == generation else { return }
                if pendingJump != nil { continue }
            }
            currentSentenceIndex = i
            DebugLog.log("play", "sentence_begin",
                "idx=\(i) len=\(sentences[i].count) "
                + "engine=\(settings.engine.rawValue) "
                + debugSnapshot)
            // 先补缓存（含探盘 D-138）再判状态：盘上
            // 已有的句不闪「合成中」、进度一开始就对
            refillCache()
            if !effectiveCachedIndices.contains(i),
               !pauseRequested { state = .synthesizing }
            updateNowPlaying()
            // 降级中手动指定句已缓存（探盘/内存）播
            // 缓存音频（D-151）：已读句手动回读在
            // 保留天数内复用落盘，不因降级改读本地；
            // 后续句仍走探活宣布恢复口径。探盘在
            // 上面 refillCache 已按目标句起窗口完成。
            let useCachedWhileDegraded = NetworkFallbackPolicy
                .shouldUseCachedAudioWhileDegraded(
                    isDegraded: isNetworkFallbackOffline,
                    isCached: effectiveCachedIndices
                        .contains(i),
                    isManualTarget: manualTargetIndex == i)
            manualTargetIndex = nil
            if useCachedWhileDegraded {
                DebugLog.log("fallback",
                    "manual_cached_replay",
                    "idx=\(i) " + debugSnapshot)
            }
            if settings.engine == .offline
                || (isNetworkFallbackOffline
                    && !useCachedWhileDegraded) {
                // 离线驱动（D-79）：系统合成器逐句直读，
                // 停顿间隙/跳句/暂停与在线同口径
                await waitIfPaused(generation: gen)
                guard gen == generation else { return }
                if pendingJump != nil { continue }
                DebugLog.log("play", "sentence_offline_speak",
                    "idx=\(i) degraded=\(isNetworkFallbackOffline)")
                speakOffline(sentence: sentences[i])
                if isNetworkFallbackOffline { startFallbackProbe() }
                state = .playing
                updateNowPlaying()
                await waitForPlaybackEnd(generation: gen)
                guard gen == generation else { return }
                if pendingJump != nil { continue }
                lastSentenceEndedAt = Date()
                lastCompletedIndex = i
                DebugLog.log("play", "sentence_offline_end",
                    "idx=\(i) " + debugSnapshot)
                let pauseMs = pauseOverrides[i]
                    ?? pauseAfter(sentence: sentences[i])
                if pauseMs > 0, i + 1 < sentences.count {
                    var waited = 0
                    while waited < pauseMs, pendingJump == nil,
                          gen == generation {
                        let step = min(50, pauseMs - waited)
                        try? await Task.sleep(
                            nanoseconds: UInt64(step) * 1_000_000)
                        waited += step
                    }
                    if pendingJump != nil { continue }
                    guard gen == generation else { return }
                }
                i += 1
                continue
            }
            let data = await audioData(for: i, generation: gen)
            guard gen == generation else { return }
            if pendingJump != nil { continue }
            guard let data else {
                // 网络类失败降级本地（D-121）：本句改本地读，
                // 不跳句不重复上一句；配置错误仍明确报错
                DebugLog.log("fallback", "boundary_no_audio",
                    "idx=\(i) "
                    + "netFailure=\(failedRetryableIndices.contains(i)) "
                    + "boundaryTimeout=\(boundaryTimedOutIndex == i) "
                    + "preview=\(isPreviewPlayback) "
                    + "lastError=\(lastSynthesisError ?? "-") "
                    + debugSnapshot)
                if NetworkFallbackPolicy.shouldFallbackToOffline(
                    lastFailureRetryable:
                        failedRetryableIndices.contains(i)
                        || boundaryTimedOutIndex == i,
                    isPreview: isPreviewPlayback) {
                    DebugLog.log("fallback", "enter_offline",
                        "idx=\(i)")
                    isNetworkFallbackOffline = true
                    recoveryAnnounced = false
                    // 衔接停顿（D-123）：计划停顿+重试耗时
                    // 不足正常句间时补齐，足则不叠加
                    await waitTransitionGap(nextIndex: i,
                                            generation: gen)
                    guard gen == generation else { return }
                    if pendingJump != nil { continue }
                    continue
                }
                DebugLog.log("play", "sentence_failed_state",
                    "idx=\(i) error=\(lastSynthesisError ?? "-")")
                state = .failed("第 \(i + 1) 句合成失败："
                    + (lastSynthesisError ?? "请检查引擎配置与网络"))
                updateNowPlaying()
                return
            }
            // 合成中被暂停（手动/后台/中断）：播前挂起等 resume（D-40）
            let versionBeforePause = settingsVersion
            await waitIfPaused(generation: gen)
            guard gen == generation else { return }
            if pendingJump != nil { continue }
            // 暂停期间换了合成设置：旧音不播，重新取音（审计 B M-1）
            if versionBeforePause != settingsVersion { continue }
            do {
                // 正音量播放端增益（D-139）：引擎 SSML
                // volume 默认已上限，+值靠这里真放大；
                // 缓存原音不动，负值仍走引擎降低
                let audioPlayer = try AVAudioPlayer(
                    data: AudioGain.amplified(
                        data, volumePercent: settings.volume))
                audioPlayer.delegate = self
                player = audioPlayer
                currentSentenceIsLast = i == sentences.count - 1
                audioPlayer.prepareToPlay()
                // 睡眠淡出（D-54）：新句播放器先按分钟
                // 淡出口径设初始音量再渐弱，跨句不跳回满音量
                applySleepFade(to: audioPlayer,
                               isLastSentence: currentSentenceIsLast,
                               audioRemaining: audioPlayer.duration)
                let playOK = audioPlayer.play()
                DebugLog.log("play", "sentence_online_play",
                    "idx=\(i) duration="
                    + "\(String(format: "%.2f", audioPlayer.duration))s "
                    + "playOK=\(playOK)")
                state = .playing
                startWarnWatch(index: i, generation: gen)
                // 降级中手动缓存句在线播（D-151）：
                // 探活同步接上，后续连续缓存够缓冲
                // 就宣布恢复、下一句在线，不必先回
                // 本地读一句才起探活
                if isNetworkFallbackOffline {
                    startFallbackProbe()
                }
                updateNowPlaying()
            } catch {
                state = .failed("音频播放失败：\(error.localizedDescription)")
                updateNowPlaying()
                return
            }
            // 播放期间持续补缓存（已播句的缓存随后淘汰）
            refillCache()
            await waitForPlaybackEnd(generation: gen)
            warnWatchTask?.cancel(); warnWatchTask = nil
            guard gen == generation else { return }
            player = nil
            if pendingJump != nil { continue }
            lastSentenceEndedAt = Date()
            lastCompletedIndex = i
            DebugLog.log("play", "sentence_online_end",
                "idx=\(i) " + debugSnapshot)
            audioCache[i] = nil
            publishCacheProgress()
            // 句间停顿：段落/标题档覆盖优先（D-40 接线），否则按句末标点选档
            let pauseMs = pauseOverrides[i] ?? pauseAfter(sentence: sentences[i])
            if pauseMs > 0, i + 1 < sentences.count {
                // 句间停顿可被跳句打断（审计 B M-8）：50ms 粒度轮询
                var waited = 0
                while waited < pauseMs, pendingJump == nil,
                      gen == generation {
                    let step = min(50, pauseMs - waited)
                    try? await Task.sleep(
                        nanoseconds: UInt64(step) * 1_000_000)
                    waited += step
                }
                if pendingJump != nil { continue }
                guard gen == generation else { return }
            }
            i += 1
        }
        if gen == generation {
            DebugLog.log("play", "chapter_natural_finish",
                "sentences=\(sentences.count)")
            state = .idle
            currentSentenceIndex = -1
            isPreviewPlayback = false
            sleepFadeTask?.cancel()
            sleepFadeTask = nil
            isFinalSleepChapter = false
            currentSentenceIsLast = false
            updateNowPlaying()
            // 先清再调：不续章时不留陈旧回调（审计 H2）
            let callback = onNaturalFinish
            onNaturalFinish = nil
            callback?()
        }
    }

    private var playbackContinuation: CheckedContinuation<Void, Never>?

    private func waitForPlaybackEnd(generation gen: Int) async {
        await withCheckedContinuation { continuation in
            playbackContinuation = continuation
        }
        _ = gen
    }

    /// 离线逐句朗读：音色/语速/音调/音量吃设置，
    /// 多音字走同音字/拼音文本（同导入引擎口径）；
    /// 睡眠淡出对系统合成器无逐句音量控制，不假装
    private func speakOffline(sentence: String) {
        let text = TextRuleEngine.applyForImportedEngine(
            sentence, rules: pronunciationRules)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(
            identifier: settings.offlineVoiceID)
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
        // D-125 离线组单独配置（降级本地/离线引擎同）
        utterance.rate = OfflineVoicePolicy.rate(
            percent: settings.offlineRate)
        utterance.pitchMultiplier = OfflineVoicePolicy.pitch(
            percent: settings.offlinePitch)
        utterance.volume = OfflineVoicePolicy.volume(
            percent: settings.offlineVolume)
        currentUtterance = utterance
        speechSynthesizer.speak(utterance)
    }

    /// 在线↔本地衔接补停顿（D-123）：仅紧接上一句
    /// 播完的切换句生效；总间隔下限为正常句间停顿
    /// settings.effectiveTransitionPauseMs（默认跟随
    /// 句间停顿，D-128 可单独配置），已等计划停顿/重试耗时
    /// 计入不叠加。可被跳句打断（50ms 粒度）。
    private func waitTransitionGap(nextIndex: Int,
                                   generation gen: Int) async {
        guard lastCompletedIndex == nextIndex - 1,
              let endedAt = lastSentenceEndedAt else { return }
        let elapsedMs = Int(Date().timeIntervalSince(endedAt) * 1000)
        var remaining = NetworkFallbackPolicy
            .additionalTransitionWaitMs(
                normalSentencePauseMs: settings.effectiveTransitionPauseMs,
                elapsedSincePreviousEndMs: elapsedMs)
        while remaining > 0, pendingJump == nil, gen == generation {
            let step = min(50, remaining)
            try? await Task.sleep(
                nanoseconds: UInt64(step) * 1_000_000)
            remaining -= step
        }
    }

    private func pauseAfter(sentence: String) -> Int {
        let p = settings.pauses
        guard let last = sentence.last else { return p.sentence }
        switch last {
        case "，", ",", "、": return p.comma
        case "；", ";", "：", ":": return p.semicolon
        case "…": return p.ellipsis
        default: return p.sentence
        }
    }

    // MARK: - 合成（按引擎分发，D-43）

    /// 合成一句：先查已播落盘缓存（键含引擎指纹防串音），
    /// 再按引擎走 Azure SSML 或 .nrs 配置执行；失败带明确原因。
    /// 合成入口带重试退避（第十一波）：可重试失败最多 3 次尝试，
    /// 间隔 0.5s/1.5s；任务取消（stop/换章）立即停不重试。
    /// 整章预下载（D-131）与播放预缓存共用同一合成
    /// 入口：同引擎/过滤后文本/多音字/韵律句计划产出
    /// 的句子、同 cache key 落盘，播放直接命中。
    /// pinnedStore=true 时落盘钉住豁免过期清理。
    nonisolated static func synthesize(
        sentence: String, settings: TTSSettings,
        nrsConfig: NRSConfig?,
        pronunciation: [PronunciationRule] = [],
        simulateOutage: Bool = false,
        pinnedStore: Bool = false,
        logContext: String = "") async -> SynthesisOutcome {
        var attempt = 1
        while true {
            let attemptStartedAt = Date()
            let result = await synthesizeOnce(
                sentence: sentence, settings: settings,
                nrsConfig: nrsConfig, pronunciation: pronunciation,
                simulateOutage: simulateOutage,
                pinnedStore: pinnedStore,
                logContext: logContext)
            switch result {
            case .success(let data):
                DebugLog.log("synth", "attempt_success",
                    "\(logContext) attempt=\(attempt) "
                    + "bytes=\(data.count) "
                    + "ms=\(Int(Date().timeIntervalSince(attemptStartedAt) * 1000))")
                return result
            case .failure(let message, let retryable):
                let willRetry = SynthesisRetryPolicy.shouldRetry(
                    attempt: attempt, retryable: retryable)
                    && !Task.isCancelled
                DebugLog.log("synth", "attempt_failure",
                    "\(logContext) attempt=\(attempt) "
                    + "retryable=\(retryable) willRetry=\(willRetry) "
                    + "cancelled=\(Task.isCancelled) "
                    + "ms=\(Int(Date().timeIntervalSince(attemptStartedAt) * 1000)) "
                    + "msg=\(message)")
                guard willRetry else { return result }
                let delay = SynthesisRetryPolicy.delaySeconds(
                    afterAttempt: attempt)
                DebugLog.log("synth", "attempt_retry_wait",
                    "\(logContext) afterAttempt=\(attempt) "
                    + "delaySec=\(delay)")
                attempt += 1
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { return result }
            }
        }
    }

    /// 导入配置缓存指纹：配置指纹 + 本配置实际吃到的
    /// App 设置值（音色/语速/音调/音量占位或空串填充），
    /// 改用到的设置失效缓存、不串音，无关滑杆不误清。
    private nonisolated static func nrsFingerprint(
        config: NRSConfig, settings: TTSSettings) -> String {
        let variables = settings.nrsAppVariables(
            voiceName: config.effectiveVoiceName(
                selected: settings.nrsVoiceByConfigID[config.id]))
        let used = config.appSettingKeysUsed.sorted()
            .map { "\($0)=\(variables[$0] ?? "")" }
            .joined(separator: ",")
        return config.fingerprint + "|" + used
    }

    /// 合成上下文指纹：真正改变单句音频的设置面
    /// （与缓存键同口径 D-52）+ 对话音色面（D-53/D-55
    /// 同音色等同关闭不误清）+ 读音规则面。播放换设置
    /// 失效判定与整章下载「音色已变需重下」判定共用，
    /// 防两处漂移。读音规则只列启用且有效的，改规则
    /// 指纹即变（未命中句的键其实不变，但整章口径
    /// 保守提示重下，不冒充已下载可命中）。
    nonisolated static func synthesisContextFingerprint(
        settings s: TTSSettings, nrsConfig config: NRSConfig?,
        pronunciation: [PronunciationRule] = []) -> String {
        let engineFingerprint: String
        switch s.engine {
        case .azure: engineFingerprint = "azure:\(s.region)"
        case .offline:
            engineFingerprint = "offline:\(s.offlineVoiceID)"
                + "|\(Int(s.offlineRate.rounded()))"
                + "|\(Int(s.offlinePitch.rounded()))"
                + "|\(Int(s.offlineVolume.rounded()))"
        case .nrs:
            engineFingerprint = config.map {
                nrsFingerprint(config: $0, settings: s)
            } ?? "nrs:none"
        }
        let dialoguePart = s.engine == .azure
            ? "|dlg=\(s.dialogueVoiceIsDistinct ? s.dialogueVoice : "off")"
            : ""
        let pronPart = pronunciation
            .filter { $0.enabled && $0.isValid }
            .map { "\($0.word)=\($0.pinyin)/\($0.homophone)" }
            .sorted().joined(separator: ",")
        return TTSAudioCache.synthesisFingerprint(
            settings: s, engineFingerprint: engineFingerprint)
            + dialoguePart
            + (pronPart.isEmpty ? "" : "|pron:" + pronPart)
    }

    /// 单句落盘缓存键（播放与整章预下载共用同一
    /// 计算，D-131）：离线引擎/未选 .nrs 配置返回
    /// nil，调用方明确报错。读音规则命中本句时进键
    /// （D-72），未命中句不受规则增删影响。
    nonisolated static func cacheKey(
        sentence: String, settings: TTSSettings,
        nrsConfig: NRSConfig?,
        pronunciation: [PronunciationRule] = []) -> String? {
        let engineFingerprint: String
        switch settings.engine {
        case .azure:
            engineFingerprint = "azure:\(settings.region)"
        case .offline:
            return nil
        case .nrs:
            guard let nrsConfig else { return nil }
            engineFingerprint = nrsFingerprint(config: nrsConfig,
                                               settings: settings)
        }
        let pronPart = pronunciation
            .filter { $0.enabled && sentence.contains($0.word) }
            .map { "\($0.word)=\($0.pinyin)/\($0.homophone)" }
            .joined(separator: ",")
        return TTSAudioCache.key(
            text: pronPart.isEmpty ? sentence
                : sentence + "|pron:" + pronPart,
            settings: settings,
            engineFingerprint: engineFingerprint)
    }

    private nonisolated static func synthesizeOnce(
        sentence: String, settings: TTSSettings,
        nrsConfig: NRSConfig?,
        pronunciation: [PronunciationRule] = [],
        simulateOutage: Bool = false,
        pinnedStore: Bool = false,
        logContext: String = "") async -> SynthesisOutcome {
        // 模拟断网（D-122）：落盘缓存之前拦截强制网络类
        // 失败，重试退避/降级判定与真断网同链
        if NetworkFallbackPolicy.shouldBlockSynthesis(
            simulating: simulateOutage,
            engineIsOffline: settings.engine == .offline) {
            DebugLog.log("synth", "blocked_simulated_outage",
                logContext)
            return .failure(NetworkFallbackPolicy
                .simulatedFailureMessage, retryable: true)
        }
        if settings.engine == .offline {
            // 离线不走音频合成管线（播放循环直读），
            // 到这里说明调用方误入，明确报错不假装
            return .failure("离线语音不走在线合成")
        }
        guard let cacheKey = cacheKey(
            sentence: sentence, settings: settings,
            nrsConfig: nrsConfig, pronunciation: pronunciation)
        else {
            return .failure("未选中听书配置，或选中的配置已被删除，请在朗读面板重新选择引擎")
        }
        if let cached = TTSAudioCache.load(key: cacheKey,
                                           days: settings.audioCacheDays) {
            DebugLog.log("cache", "disk_hit_in_synthesis",
                "\(logContext) key=\(DebugLog.shortKey(cacheKey)) "
                + "bytes=\(cached.count)")
            return .success(cached)
        }
        // 仅 WiFi 合成（D-79）：缓存命中已在上面返回
        // 可播；未缓存且非 WiFi 暂停合成明确报错
        if WiFiOnlySynthesisPolicy.shouldBlock(
            enabled: settings.wifiOnlySynthesis,
            engine: settings.engine,
            isWiFi: NetworkReachability.shared.isWiFi) {
            // 仅 WiFi 被拦是网络条件暂态（D-142）：
            // 记可重试，降级本地+间隔重置探活，
            // 回到 WiFi 自动恢复；旧口径非可重试
            // 失败句永不重置，网络好了也卡离线
            DebugLog.log("synth", "blocked_wifi_only",
                "\(logContext) isWiFi="
                + "\(NetworkReachability.shared.isWiFi)")
            return .failure(WiFiOnlySynthesisPolicy.blockedMessage,
                            retryable: true)
        }
        DebugLog.log("synth", "request_start",
            "\(logContext) engine=\(settings.engine.rawValue) "
            + "key=\(DebugLog.shortKey(cacheKey)) "
            + "len=\(sentence.count) "
            + "isWiFi=\(NetworkReachability.shared.isWiFi)")
        let result: SynthesisOutcome
        switch settings.engine {
        case .azure:
            result = await synthesizeAzure(sentence: sentence, settings: settings,
                                           pronunciation: pronunciation)
        case .offline:
            result = .failure("离线语音不走在线合成")
        case .nrs:
            do {
                // 上面 switch 已 guard nrsConfig 非空，此处必有值
                let config = nrsConfig ?? NRSConfig(
                    id: "", name: "", loginUrl: nil,
                    headers: [:], handles: [], sourceFileName: nil)
                result = .success(try await NRSExecutor.synthesize(
                    config: config,
                    text: TextRuleEngine.applyForImportedEngine(
                        sentence, rules: pronunciation),
                    appVariables: settings.nrsAppVariables(
                        voiceName: config.effectiveVoiceName(
                            selected: settings
                                .nrsVoiceByConfigID[config.id]))))
            } catch let error as NRSExecuteError {
                result = .failure(error.localizedDescription,
                                  retryable: error.isRetryable)
            } catch {
                result = .failure(error.localizedDescription)
            }
        }
        if case .success(let data) = result {
            DebugLog.log("cache", "disk_store",
                "\(logContext) key=\(DebugLog.shortKey(cacheKey)) "
                + "bytes=\(data.count) pinned=\(pinnedStore) "
                + "days=\(settings.audioCacheDays)")
            TTSAudioCache.store(data: data, key: cacheKey,
                                days: settings.audioCacheDays,
                                maxMB: settings.audioCacheMaxMB,
                                pinned: pinnedStore)
        }
        return result
    }

    private nonisolated static func synthesizeAzure(
        sentence: String, settings: TTSSettings,
        pronunciation: [PronunciationRule] = []) async -> SynthesisOutcome {
        guard let key = Keychain.loadAzureKey(), !key.isEmpty else {
            return .failure("未填 Azure 密钥，请在朗读面板保存密钥")
        }
        let region = settings.region
        guard let url = URL(string: "https://\(TTSSettings.regions.contains(region) ? region : TTSSettings().region).tts.speech.microsoft.com/cognitiveservices/v1")
        else { return .failure("Azure 区域不合法：\(region)") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        request.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        request.setValue("NovelReader", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(SSMLBuilder.buildSentence(sentence, settings: settings, pronunciation: pronunciation).utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                DebugLog.log("synth", "azure_no_http_response")
                return .failure("Azure 无响应", retryable: true)
            }
            DebugLog.log("synth", "azure_http",
                "status=\(http.statusCode) bytes=\(data.count) "
                + "region=\(region)")
            guard http.statusCode == 200 else {
                let hint = http.statusCode == 401 || http.statusCode == 403
                    ? "密钥无效或区域不对" : "请检查密钥与区域"
                return .failure("Azure HTTP \(http.statusCode)，\(hint)",
                                retryable: SynthesisRetryPolicy
                                    .isRetryableHTTP(http.statusCode))
            }
            guard !data.isEmpty else {
                return .failure("Azure 返回空音频", retryable: true)
            }
            return .success(data)
        } catch let error as URLError where error.code == .timedOut {
            DebugLog.log("synth", "azure_timeout",
                "region=\(region)")
            return .failure("Azure 合成超时（30 秒），网络可能较慢",
                            retryable: true)
        } catch {
            DebugLog.log("synth", "azure_network_error",
                "region=\(region) error=\(error.localizedDescription)")
            return .failure("Azure 网络失败：\(error.localizedDescription)",
                            retryable: true)
        }
    }


    // MARK: - 网络降级/恢复（D-121）

    /// 最后一句缓存提醒守望（D-140）：本句是最后一句
    /// 缓存且临近句末、下一句仍未缓存且网络问题已
    /// 证实（失败记账/合成挂起）才混音提醒一次；
    /// 句还长时先间隔重置重试补缓存，补上不提醒，
    /// 不因一次请求错误就频繁提示。
    private func startWarnWatch(index: Int, generation gen: Int) {
        warnWatchTask?.cancel()
        guard settings.engine != .offline, !isPreviewPlayback,
              !isNetworkFallbackOffline else { return }
        warnWatchTask = Task { @MainActor [weak self] in
            var loggedNearEndEvaluation = false
            while !Task.isCancelled {
                guard let self, gen == self.generation,
                      self.currentSentenceIndex == index,
                      self.state == .playing else { return }
                let remaining = self.player.map {
                    max($0.duration - $0.currentTime, 0)
                } ?? 0
                let nextInFlight = self.inFlightStartedAt[
                    index + 1].map {
                    Date().timeIntervalSince($0)
                }
                if remaining <= 6, !loggedNearEndEvaluation {
                    loggedNearEndEvaluation = true
                    DebugLog.log("warn", "near_end_evaluation",
                        "idx=\(index) next=\(index + 1) "
                        + "nextCached=\(self.effectiveCachedIndices.contains(index + 1)) "
                        + "remainingSec=\(String(format: "%.2f", remaining)) "
                        + "nextInFlightSec=\(nextInFlight.map { String(format: "%.1f", $0) } ?? "-") "
                        + self.debugSnapshot)
                }
                if NetworkFallbackPolicy.warnEpisodeRearmed(
                    nextCached: self.effectiveCachedIndices
                        .contains(index + 1)) {
                    self.warnEpisodeActive = false
                }
                if !self.warnEpisodeActive,
                   self.warnedLastCachedIndex != index,
                   NetworkFallbackPolicy
                    .shouldWarnLastCachedNearEnd(
                       currentIndex: index,
                       sentenceCount: self.sentences.count,
                       cachedIndices: self.effectiveCachedIndices,
                       retryableFailedIndices:
                           self.failedRetryableIndices,
                       nextInFlightSeconds: nextInFlight,
                       remainingSeconds: remaining,
                       sentenceLengths:
                           self.sentences.map(\.count)) {
                    self.warnedLastCachedIndex = index
                    self.warnEpisodeActive = true
                    DebugLog.log("warn", "last_cached_prompt",
                        "idx=\(index) next=\(index + 1) "
                        + "nextCached=\(self.effectiveCachedIndices.contains(index + 1)) "
                        + "remainingSec=\(String(format: "%.2f", remaining)) "
                        + "nextInFlightSec=\(nextInFlight.map { String(format: "%.1f", $0) } ?? "-") "
                        + self.debugSnapshot)
                    self.playMixedPrompt(
                        text: "网络不稳定，即将切换本地语音",
                        ascending: false)
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// 降级探活：每 3 秒 refillCache，失败句按间隔
    /// 重置重试补满窗口（preCacheChars，D-140 不再
    /// 无条件清记账锤请求）；补满后在当前本地句上
    /// 混音提醒，下一句恢复在线（不重复已读句）。
    private func startFallbackProbe() {
        guard fallbackProbeTask == nil else {
            DebugLog.log("fallback", "probe_already_running",
                debugSnapshot)
            return
        }
        DebugLog.log("fallback", "probe_start", debugSnapshot)
        let gen = generation
        let token = UUID()
        fallbackProbeToken = token
        fallbackProbeTask = Task { @MainActor [weak self] in
            // 自退必须清理句柄（D-142）：宣布恢复/
            // 代际作废后任务结束但句柄非空，后续
            // startFallbackProbe 永久被挡，降级再
            // 也起不了探活。只清自己这一代句柄，
            // 不误删 stop/跳句后新起的探活。
            defer {
                DebugLog.log("fallback", "probe_exit",
                    "announced=\(self?.recoveryAnnounced ?? false) "
                    + "degraded=\(self?.isNetworkFallbackOffline ?? false)")
                if self?.fallbackProbeToken == token {
                    self?.fallbackProbeTask = nil
                    self?.fallbackProbeToken = nil
                }
            }
            while !Task.isCancelled {
                guard let self, gen == self.generation,
                      self.isNetworkFallbackOffline else { return }
                // 暂停时探活停摆（D-151）：不 refill
                // 不重置失败句，口径与 D-149 重置
                // 守望一致；手动恢复播放强制重试
                // +refill 补上，任务保活不退出
                guard NetworkFallbackPolicy
                    .fallbackProbeShouldWork(
                        stateIsPaused: self.state == .paused)
                else {
                    try? await Task.sleep(
                        nanoseconds: 3_000_000_000)
                    continue
                }
                self.refillCache()
                let ready = NetworkFallbackPolicy.recoveryReady(
                    sentenceLengths: self.sentences.map(\.count),
                    currentIndex: self.currentSentenceIndex,
                    cachedIndices: self.effectiveCachedIndices,
                    targetChars: self.settings.preCacheChars)
                DebugLog.log("fallback", "probe_evaluation",
                    "ready=\(ready) state=\(self.state) "
                    + "nextCached=\(self.effectiveCachedIndices.contains(self.currentSentenceIndex + 1)) "
                    + self.debugSnapshot)
                if !self.recoveryAnnounced, self.state == .playing,
                   NetworkFallbackPolicy.recoveryReady(
                       sentenceLengths: self.sentences.map(\.count),
                       currentIndex: self.currentSentenceIndex,
                       cachedIndices: self.effectiveCachedIndices,
                       targetChars: self.settings.preCacheChars) {
                    self.recoveryAnnounced = true
                    // 没发过降级提醒（孤立短句洞静默
                    // 离线 D-149）就不发恢复提醒，
                    // 防双提示噪音；发过才成对提示
                    if self.warnedLastCachedIndex != nil {
                        DebugLog.log("fallback",
                            "recovery_announced",
                            self.debugSnapshot)
                        self.playMixedPrompt(
                            text: "网络已恢复，恢复在线语音",
                            ascending: true)
                    } else {
                        DebugLog.log("fallback",
                            "recovery_announced_silent",
                            self.debugSnapshot)
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// 混音提醒：双音提示（降=警告/升=恢复）+ 短语音，
    /// 整体调小、提示语音音量小于正文（srv 2026-12-27
    /// 试听反馈）：正文只压至 60%，提示语音音量取设置
    /// promptVolumePercent（默认 50，听书高级滑杆可调），
    /// 提示音为其一半；提醒后恢复原音量口径。本地句
    /// 系统合成器无中途音量控制，提醒按设置音量混入。
    private func playMixedPrompt(text: String, ascending: Bool) {
        DebugLog.log("warn", "mixed_prompt",
            "kind=\(ascending ? "recovery" : "last_cached") "
            + debugSnapshot)
        promptTask?.cancel()
        let mainPlayer = player
        let restoreVolume = Float(currentMinuteFadeVolume())
        mainPlayer?.setVolume(restoreVolume * 0.6,
                              fadeDuration: 0.25)
        let promptVolume = Float(min(max(
            settings.promptVolumePercent, 0), 100)) / 100
        if let data = Self.chimeData(ascending: ascending),
           let chime = try? AVAudioPlayer(data: data) {
            promptPlayer = chime
            chime.volume = promptVolume * 0.5
            chime.prepareToPlay()
            chime.play()
        }
        promptTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            utterance.volume = promptVolume
            self.promptSynthesizer.speak(utterance)
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            mainPlayer?.setVolume(restoreVolume, fadeDuration: 0.3)
        }
    }

    /// 双音提示 WAV（程序生成，无音频资源文件）：
    /// 警告 880→660Hz，恢复 660→880Hz，各 0.22 秒正弦包络。
    private nonisolated static func chimeData(ascending: Bool) -> Data? {
        let sampleRate = 44_100
        let toneSeconds = 0.22
        let gapSeconds = 0.05
        let freqs = ascending ? [660.0, 880.0] : [880.0, 660.0]
        var samples: [Int16] = []
        for (idx, freq) in freqs.enumerated() {
            if idx > 0 {
                samples += [Int16](repeating: 0,
                                    count: Int(gapSeconds
                                               * Double(sampleRate)))
            }
            let count = Int(toneSeconds * Double(sampleRate))
            for n in 0..<count {
                let t = Double(n) / Double(sampleRate)
                let envelope = pow(sin(Double.pi * t / toneSeconds), 2)
                let value = 0.35 * envelope
                    * sin(2 * Double.pi * freq * t)
                samples.append(Int16(value * 32_767))
            }
        }
        var data = Data()
        let byteCount = samples.count * 2
        func append32(_ v: UInt32) {
            var x = v.littleEndian
            data.append(Data(bytes: &x, count: 4))
        }
        func append16(_ v: UInt16) {
            var x = v.littleEndian
            data.append(Data(bytes: &x, count: 2))
        }
        data.append(Data("RIFF".utf8)); append32(UInt32(36 + byteCount))
        data.append(Data("WAVEfmt ".utf8)); append32(16)
        append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2))
        append16(2); append16(16)
        data.append(Data("data".utf8)); append32(UInt32(byteCount))
        for sample in samples { append16(UInt16(bitPattern: sample)) }
        return data
    }

    /// 配置并激活音频会话，返回是否成功（D-141）：
    /// 中断恢复靠它判重试，其余调用方忽略返回值。
    @discardableResult
    private func configureAudioSession() -> Bool {
        let session = AVAudioSession.sharedInstance()
        // 独占音频（D-79）+通知混音（D-154）：
        // 混音开=mixWithOthers+duckOthers 播报共存
        // 不暂停（优先于独占）；关按独占口径
        let wanted = AudioInterruptionPolicy.sessionOptions(
            exclusiveAudio: settings.exclusiveAudio,
            notificationMix:
                settings.notificationMixPlayback)
        var options: AVAudioSession.CategoryOptions = []
        if wanted.mixWithOthers {
            options.insert(.mixWithOthers)
        }
        if wanted.duckOthers {
            options.insert(.duckOthers)
        }
        do {
            try session.setCategory(.playback, mode: .spokenAudio,
                                    options: options)
            try session.setActive(true)
            return true
        } catch {
            DebugLog.log("play", "audio_session_failed",
                "error=\(error.localizedDescription)")
            return false
        }
    }

    /// 朗读中改按章睡眠（第十五波 D-54 审计：旧实现
    /// remaining 只在起播时定格，朗读中改按章停对当前
    /// 会话无效）：ReaderView 重置 remaining 后同步
    /// 本章是否最后一章，淡出随之重排/撤销。
    func updateFinalSleepChapter(_ isFinal: Bool) {
        isFinalSleepChapter = isPreviewPlayback ? false : isFinal
        guard state == .playing, let player else { return }
        applySleepFade(to: player,
                       isLastSentence: currentSentenceIsLast,
                       audioRemaining: max(
                           player.duration - player.currentTime, 0))
    }

    /// 当前分钟淡出口径音量（无截止/淡出关为 1）
    private func currentMinuteFadeVolume(now: Date = Date()) -> Double {
        guard let sleepDeadline else { return 1 }
        return SleepFadePolicy.minuteVolume(
            remaining: sleepDeadline.timeIntervalSince(now),
            enabled: settings.sleepFadeEnabled)
    }

    /// 给一句的播放器排睡眠淡出（第十五波 D-54）：
    /// 分钟截止在最后 30 秒内则从当前口径音量渐弱到 0
    /// （截止即停）；按章停最后一章的最后一句、且分钟
    /// 截止不在本句内先到时，最后至多 5 秒渐弱到 0。
    /// 用 AVAudioPlayer 原生 setVolume fadeDuration，
    /// 不靠定时器逐帧改音量。
    private func applySleepFade(to audioPlayer: AVAudioPlayer,
                                isLastSentence: Bool,
                                audioRemaining: TimeInterval) {
        sleepFadeTask?.cancel()
        sleepFadeTask = nil
        let now = Date()
        let minuteRemaining = sleepDeadline?
            .timeIntervalSince(now)
        audioPlayer.setVolume(Float(
            AudioInterruptionPolicy.outputVolume(
                baseVolume: currentMinuteFadeVolume(now: now),
                mixDucked: mixDucked)),
            fadeDuration: 0)
        guard settings.sleepFadeEnabled, !isPreviewPlayback
        else { return }
        let chapterFade = SleepFadePolicy.chapterFadeDuration(
            audioDuration: audioRemaining, enabled: true,
            isFinalSleepChapter: isFinalSleepChapter
                && isLastSentence)
        let minuteEndsWithinSentence = minuteRemaining.map {
            $0 > 0 && $0 <= audioRemaining
        } ?? false
        if chapterFade > 0, !minuteEndsWithinSentence {
            // 延迟到最后一句尾部再渐弱；任务带播放器身份
            // 校验，换句/暂停/停止后旧任务不误改音量
            let delay = max(audioRemaining - chapterFade, 0)
            let gen = generation
            sleepFadeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self,
                      gen == self.generation,
                      self.player === audioPlayer,
                      self.state == .playing else { return }
                audioPlayer.setVolume(
                    0, fadeDuration: chapterFade)
            }
        } else if let minuteRemaining, minuteRemaining > 0 {
            if SleepFadePolicy.isInMinuteFadeWindow(
                remaining: minuteRemaining, enabled: true) {
                audioPlayer.setVolume(0,
                                      fadeDuration: minuteRemaining)
            } else {
                // 本句可能跨过淡出窗口起点（长句）：排
                // 任务在窗口起点对当前播放器起渐弱，
                // 换句时 applySleepFade 会取消重排（D-54）
                let delay = minuteRemaining
                    - SleepFadePolicy.minuteFadeSeconds
                let gen = generation
                sleepFadeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(
                        delay * 1_000_000_000))
                    guard !Task.isCancelled, let self,
                          gen == self.generation,
                          self.player === audioPlayer,
                          self.state == .playing,
                          let deadline = self.sleepDeadline
                    else { return }
                    let remaining = deadline.timeIntervalSinceNow
                    if remaining > 0 {
                        audioPlayer.setVolume(
                            0, fadeDuration: remaining)
                    }
                }
            }
        }
    }

    private func armSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        sleepTask = nil
        guard minutes > 0 else {
            sleepDeadline = nil
            // 取消定时必须撤销已排的分钟渐弱并恢复音量
            // （D-54 自查：否则音量继续渐弱到无声）；
            // 按章淡出若仍适用由 applySleepFade 重排
            sleepFadeTask?.cancel()
            sleepFadeTask = nil
            if state == .playing, let player {
                applySleepFade(
                    to: player,
                    isLastSentence: currentSentenceIsLast,
                    audioRemaining: max(
                        player.duration - player.currentTime, 0))
            } else {
                player?.setVolume(1, fadeDuration: 0)
            }
            return
        }
        let deadline = Date().addingTimeInterval(Double(minutes) * 60)
        sleepDeadline = deadline
        armSleepTask(until: deadline)
        // 播放中改定时：当前句按新截止重排淡出（D-54），
        // 窗口内立即渐弱、窗口外排到窗口起点
        if state == .playing, let player {
            applySleepFade(to: player,
                           isLastSentence: currentSentenceIsLast,
                           audioRemaining: max(
                               player.duration - player.currentTime, 0))
        }
    }

    private func armSleepTask(until deadline: Date) {
        sleepTask?.cancel()
        let interval = max(deadline.timeIntervalSinceNow, 0)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.sleepDeadline == deadline else { return }
                self.onNaturalFinish = nil
                self.onRemoteResumeWhenIdle = nil
                self.sleepDeadline = nil
                self.stop()
            }
        }
    }
}

extension AzureTTSPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            // 只认当前播放器：跳句/停止后旧播放器的
            // 迟到回调不放行新句的等待（D-141 同形扫）
            guard player === self.player else {
                DebugLog.log("play", "delegate_stale_player",
                    "flag=\(flag)")
                return
            }
            DebugLog.log("play", "delegate_online_finish",
                "flag=\(flag) pauseRequested=\(self.pauseRequested) "
                + "idx=\(self.currentSentenceIndex)")
            if !flag, self.pauseRequested {
                // 跳句停掉的旧句不记重读（D-151），
                // 目标句由播放循环接管
                if self.pendingJump == nil {
                    // 中断/暂停期间被系统停掉：不推进
                    // 下一句，resume 时从句首重播本句
                    self.onlinePlayerFailedWhilePaused = true
                }
                return
            }
            self.playbackContinuation?.resume()
            self.playbackContinuation = nil
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard player === self.player else { return }
            DebugLog.log("play", "delegate_decode_error",
                "error=\(error?.localizedDescription ?? "-") "
                + "idx=\(self.currentSentenceIndex)")
            if self.pauseRequested {
                // 跳句停掉的旧句不记重读（D-151）
                if self.pendingJump == nil {
                    self.onlinePlayerFailedWhilePaused = true
                }
                return
            }
            self.playbackContinuation?.resume()
            self.playbackContinuation = nil
        }
    }
}

extension AzureTTSPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard utterance === self.currentUtterance else { return }
            DebugLog.log("play", "delegate_offline_finish",
                "idx=\(self.currentSentenceIndex)")
            self.currentUtterance = nil
            self.playbackContinuation?.resume()
            self.playbackContinuation = nil
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard utterance === self.currentUtterance else { return }
            DebugLog.log("play", "delegate_offline_cancel",
                "idx=\(self.currentSentenceIndex) "
                + "pauseRequested=\(self.pauseRequested)")
            if self.pauseRequested {
                // 跳句取消的旧句不记重读（D-151），
                // 目标句由播放循环接管
                if self.pendingJump == nil {
                    // 中断/暂停期间本句被系统取消：
                    // 不推进下一句，resume 重读（D-141）
                    self.offlineUtteranceCancelledWhilePaused
                        = true
                }
                self.currentUtterance = nil
                return
            }
            self.currentUtterance = nil
            self.playbackContinuation?.resume()
            self.playbackContinuation = nil
        }
    }
}

/// 网络接口监测（D-79 仅 WiFi 合成）：NWPathMonitor
/// 实时更新当前路径是否走 WiFi；未启动/无路径按非
/// WiFi 处理（宁可暂停合成也不偷跑蜂窝流量）
final class NetworkReachability: @unchecked Sendable {
    static let shared = NetworkReachability()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var wifi = false
    private var started = false

    var isWiFi: Bool {
        lock.lock(); defer { lock.unlock() }
        return wifi
    }

    func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let newWiFi = path.status == .satisfied
                && path.usesInterfaceType(.wifi)
            self.lock.lock()
            let changed = self.wifi != newWiFi
            self.wifi = newWiFi
            self.lock.unlock()
            if changed {
                DebugLog.log("network", "path_changed",
                    "status=\(path.status) isWiFi=\(newWiFi) "
                    + "wifiIface=\(path.usesInterfaceType(.wifi)) "
                    + "cellularIface=\(path.usesInterfaceType(.cellular)) "
                    + "expensive=\(path.isExpensive)")
            }
        }
        monitor.start(queue: DispatchQueue(
            label: "NovelReader.NetworkReachability"))
    }
}
