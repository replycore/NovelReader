import AVFoundation
import Foundation
import MediaPlayer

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
        case failure(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentSentenceIndex: Int = -1
    @Published private(set) var sentences: [String] = []

    private var settings = TTSSettings()
    /// 当前 .nrs 配置（engine=.nrs 时由 play/updateSettings 传入，D-43）
    private var nrsConfig: NRSConfig?
    /// 最近一次合成失败原因（播到失败句时明确报错，不只说 Azure）
    private var lastSynthesisError: String?
    private var player: AVAudioPlayer?
    /// Now Playing 显示（书名/章名），play 时传入
    private var nowPlayingTitle = ""
    private var nowPlayingChapter = ""
    /// 句后停顿覆盖（段落档/标题档，毫秒）：下标→停顿，play 时传入（D-40）
    private var pauseOverrides: [Int: Int] = [:]
    /// 用户/后台/中断暂停请求：合成中暂停也生效，播前等待（D-40）
    private var pauseRequested = false
    private var pauseContinuation: CheckedContinuation<Void, Never>?
    /// 远程命令上下句跳转目标，播放循环下一圈消费（D-40）
    private var pendingJump: Int?
    private var wasPlayingBeforeInterruption = false
    private var sleepTask: Task<Void, Never>?
    private var generation = 0 // stop/重播时作废旧回调

    // 提前缓存：已合成音频 / 合成中任务 / 待合成队列 / 预合成失败句
    private var audioCache: [Int: Data] = [:]
    private var inFlight: [Int: Task<SynthesisOutcome, Never>] = [:]
    private var pendingQueue: [Int] = []
    private var failedIndices: Set<Int> = []
    private var retriedIndices: Set<Int> = []
    private var runningCount = 0
    private static let maxConcurrentSynthesis = 2

    var isActive: Bool { state == .playing || state == .paused || state == .synthesizing }

    override init() {
        super.init()
        registerRemoteCommands()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
    }

    /// 锁屏/控制中心远程命令：播放/暂停/上下句（D-40）。
    /// 容器内宿主进程存活时同样注册；宿主被挂起则系统不投递。
    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.state == .paused { self.resume() } else { self.pause() }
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

    /// 音频中断（来电等）：中断开始若在播则暂停记账，
    /// 中断结束且系统建议续播、此前在播则续播（D-40）。
    @objc private nonisolated func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        let shouldResume = (info[AVAudioSessionInterruptionOptionKey] as? UInt)
            .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
        Task { @MainActor in
            switch type {
            case .began:
                self.wasPlayingBeforeInterruption =
                    self.state == .playing || self.state == .synthesizing
                if self.wasPlayingBeforeInterruption { self.pause() }
            case .ended:
                if shouldResume, self.wasPlayingBeforeInterruption {
                    self.configureAudioSession()
                    self.resume()
                }
                self.wasPlayingBeforeInterruption = false
            @unknown default:
                break
            }
        }
    }

    /// 进后台处理（App scenePhase 调用，D-40）：后台播放关则自动暂停，
    /// 开则不暂停——容器内能否真后台取决于宿主保活，宿主被系统
    /// 挂起时本代码不运行，救不了（设置文案已注明）。
    func handleEnterBackground(backgroundPlaybackEnabled: Bool) {
        guard !backgroundPlaybackEnabled else { return }
        pause()
    }

    /// 远程命令上下句：停当前句音频放行播放循环，循环消费跳转目标。
    func jumpToSentence(_ index: Int) {
        guard isActive, sentences.indices.contains(index) else { return }
        pendingJump = index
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
        guard isActive else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = nowPlayingTitle.isEmpty ? "朗读" : nowPlayingTitle
        if !nowPlayingChapter.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = nowPlayingChapter
            info[MPMediaItemPropertyArtist] = nowPlayingChapter
        }
        // 进度以句为单位映射：总句数作时长、当前句作已播，锁屏进度条成比例
        info[MPMediaItemPropertyPlaybackDuration] = Double(max(sentences.count, 1))
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] =
            Double(max(currentSentenceIndex, 0))
        info[MPNowPlayingInfoPropertyPlaybackRate] = state == .playing ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 从指定句开始朗读（sentences 应为已过滤文本的句子）。
    /// 换章/重播走这里：旧缓存全部失效。
    func play(sentences: [String], from startIndex: Int = 0, settings: TTSSettings,
              title: String = "", chapterTitle: String = "",
              pauseOverrides: [Int: Int] = [:], nrsConfig: NRSConfig? = nil) {
        stop()
        guard !sentences.isEmpty else { return }
        self.sentences = sentences
        self.settings = settings
        self.nrsConfig = nrsConfig
        lastSynthesisError = nil
        nowPlayingTitle = title
        nowPlayingChapter = chapterTitle
        self.pauseOverrides = pauseOverrides
        generation += 1
        let gen = generation
        configureAudioSession()
        startSleepTimer(minutes: settings.sleepMinutes, generation: gen)
        Task { await playFrom(index: startIndex, generation: gen) }
    }

    func pause() {
        guard state == .playing || state == .synthesizing else { return }
        pauseRequested = true
        player?.pause()
        state = .paused
        updateNowPlaying()
        // 暂停保留缓存，预合成继续补满
    }

    func resume() {
        guard state == .paused else { return }
        pauseRequested = false
        configureAudioSession()
        if player != nil {
            player?.play()
            state = .playing
        } else {
            state = .synthesizing
        }
        pauseContinuation?.resume()
        pauseContinuation = nil
        updateNowPlaying()
    }

    /// 播前暂停等待：合成中被暂停时在此挂起，resume/跳句放行。
    private func waitIfPaused(generation gen: Int) async {
        while pauseRequested, pendingJump == nil, gen == generation {
            await withCheckedContinuation { continuation in
                pauseContinuation = continuation
            }
        }
    }

    func stop() {
        generation += 1
        clearCache()
        sleepTask?.cancel()
        sleepTask = nil
        player?.stop()
        player = nil
        playbackContinuation?.resume() // stop 不触发 delegate，手动放行等待中的循环
        playbackContinuation = nil
        currentSentenceIndex = -1
        pauseRequested = false
        pendingJump = nil
        wasPlayingBeforeInterruption = false
        pauseContinuation?.resume()
        pauseContinuation = nil
        if state != .idle { state = .idle }
        updateNowPlaying()
    }

    /// 设置变更同步（TTSView 调用）：音色/语速/音调/区域变了则失效
    /// 已缓存与合成中音频并按新设置补缓存；只改提前缓存字符数则
    /// 保留已有缓存、按新目标补齐。当前正在播的音频不受影响。
    func updateSettings(_ newSettings: TTSSettings, nrsConfig: NRSConfig? = nil) {
        let synthesisChanged = newSettings.region != settings.region
            || newSettings.effectiveVoice != settings.effectiveVoice
            || newSettings.rate != settings.rate
            || newSettings.pitch != settings.pitch
            || newSettings.engine != settings.engine
            || newSettings.nrsConfigID != settings.nrsConfigID
            || nrsConfig?.fingerprint != self.nrsConfig?.fingerprint
            || newSettings.prosody.fingerprint != settings.prosody.fingerprint
        settings = newSettings
        self.nrsConfig = nrsConfig
        guard isActive else { return }
        if synthesisChanged {
            clearCache()
        }
        refillCache()
    }

    /// 过滤规则变更时失效缓存（规则对已切句文本的完整生效在下次朗读；
    /// 已缓存音频先作废重合成，不播旧规则的预合成结果）。
    func invalidateCache() {
        guard isActive else { return }
        clearCache()
        refillCache()
    }

    private func clearCache() {
        for task in inFlight.values { task.cancel() }
        inFlight = [:]
        pendingQueue = []
        audioCache = [:]
        failedIndices = []
        retriedIndices = []
        runningCount = 0
    }

    // MARK: - 提前缓存调度

    /// 按 preCacheChars 目标把后续句子排进合成队列（最多 2 并行）。
    private func refillCache() {
        guard currentSentenceIndex >= 0, !sentences.isEmpty else { return }
        let end = PreCachePlanner.cacheEndIndex(
            sentenceLengths: sentences.map(\.count),
            currentIndex: currentSentenceIndex,
            targetChars: settings.preCacheChars)
        // 正在播/暂停的当前句音频已在播放器里，不重复合成
        let start = (state == .playing || state == .paused)
            ? currentSentenceIndex + 1 : currentSentenceIndex
        guard start < end else { return }
        for index in start..<end
        where audioCache[index] == nil && inFlight[index] == nil
            && !pendingQueue.contains(index) && !failedIndices.contains(index) {
            pendingQueue.append(index)
        }
        pumpQueue()
    }

    private func pumpQueue() {
        while runningCount < Self.maxConcurrentSynthesis, !pendingQueue.isEmpty {
            let index = pendingQueue.removeFirst()
            guard sentences.indices.contains(index),
                  audioCache[index] == nil, inFlight[index] == nil else { continue }
            runningCount += 1
            let sentence = sentences[index]
            let snapshot = settings
            let configSnapshot = nrsConfig
            let gen = generation
            inFlight[index] = Task { [weak self] in
                let result = await Self.synthesize(sentence: sentence,
                                                   settings: snapshot,
                                                   nrsConfig: configSnapshot)
                await self?.synthesisFinished(index: index, result: result,
                                              generation: gen)
                return result
            }
        }
    }

    private func synthesisFinished(index: Int, result: SynthesisOutcome,
                                   generation gen: Int) {
        // 缓存已被 clearCache 作废（stop/换设置）时 inFlight 已清空，
        // 旧任务完成不再动计数与缓存
        guard inFlight[index] != nil else { return }
        inFlight[index] = nil
        runningCount = max(runningCount - 1, 0)
        if gen == generation {
            switch result {
            case .success(let data):
                audioCache[index] = data
            case .failure(let message):
                // 预合成失败先记账：已缓存的继续播，播到该句再明确报错
                failedIndices.insert(index)
                lastSynthesisError = message
            }
        }
        pumpQueue()
    }

    /// 取某句音频：缓存命中直返；合成中/排队中等待；预合成失败过的
    /// 句到播时再试一次，仍失败返回 nil 由播放循环明确报错。
    private func audioData(for index: Int, generation gen: Int) async -> Data? {
        while gen == generation {
            if let data = audioCache[index] { return data }
            if failedIndices.contains(index) {
                // 播到失败句重试一次（走队列限流）；再失败明确报错不跳过
                guard !retriedIndices.contains(index) else { return nil }
                retriedIndices.insert(index)
                failedIndices.remove(index)
            }
            if let task = inFlight[index] {
                let result = await task.value
                if case .success(let data) = result { return data }
                continue // 失败已记账，下一圈走重试/报错路径
            }
            // 尚未排进队列（如目标字符数刚调大）：插队首优先合成当前句
            if !pendingQueue.contains(index) {
                pendingQueue.insert(index, at: 0)
            } else if let queued = pendingQueue.firstIndex(of: index), queued > 0 {
                pendingQueue.remove(at: queued)
                pendingQueue.insert(index, at: 0)
            }
            pumpQueue()
            if inFlight[index] == nil, audioCache[index] == nil,
               !failedIndices.contains(index) {
                // 队列被 2 个并行占满，等任一完成后再看
                if let anyTask = inFlight.values.first {
                    _ = await anyTask.value
                } else {
                    return nil
                }
            }
        }
        return nil // stop/换章作废
    }

    // MARK: - 播放循环

    private func playFrom(index: Int, generation gen: Int) async {
        var i = index
        while i < sentences.count {
            guard gen == generation else { return }
            // 远程命令跳句优先消费（D-40）
            if let jump = pendingJump {
                pendingJump = nil
                i = jump
                continue
            }
            currentSentenceIndex = i
            if audioCache[i] == nil, !pauseRequested { state = .synthesizing }
            updateNowPlaying()
            refillCache()
            let data = await audioData(for: i, generation: gen)
            guard gen == generation else { return }
            if pendingJump != nil { continue }
            guard let data else {
                state = .failed("第 \(i + 1) 句合成失败："
                    + (lastSynthesisError ?? "请检查引擎配置与网络"))
                updateNowPlaying()
                return
            }
            // 合成中被暂停（手动/后台/中断）：播前挂起等 resume（D-40）
            await waitIfPaused(generation: gen)
            guard gen == generation else { return }
            if pendingJump != nil { continue }
            do {
                let audioPlayer = try AVAudioPlayer(data: data)
                audioPlayer.delegate = self
                player = audioPlayer
                audioPlayer.prepareToPlay()
                audioPlayer.play()
                state = .playing
                updateNowPlaying()
            } catch {
                state = .failed("音频播放失败：\(error.localizedDescription)")
                updateNowPlaying()
                return
            }
            // 播放期间持续补缓存（已播句的缓存随后淘汰）
            refillCache()
            await waitForPlaybackEnd(generation: gen)
            guard gen == generation else { return }
            player = nil
            if pendingJump != nil { continue }
            audioCache[i] = nil
            // 句间停顿：段落/标题档覆盖优先（D-40 接线），否则按句末标点选档
            let pauseMs = pauseOverrides[i] ?? pauseAfter(sentence: sentences[i])
            if pauseMs > 0, i + 1 < sentences.count {
                try? await Task.sleep(nanoseconds: UInt64(pauseMs) * 1_000_000)
            }
            i += 1
        }
        if gen == generation {
            state = .idle
            currentSentenceIndex = -1
            updateNowPlaying()
        }
    }

    private var playbackContinuation: CheckedContinuation<Void, Never>?

    private func waitForPlaybackEnd(generation gen: Int) async {
        await withCheckedContinuation { continuation in
            playbackContinuation = continuation
        }
        _ = gen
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
    private nonisolated static func synthesize(
        sentence: String, settings: TTSSettings,
        nrsConfig: NRSConfig?) async -> SynthesisOutcome {
        let engineFingerprint: String
        switch settings.engine {
        case .azure:
            engineFingerprint = "azure:\(settings.region)"
        case .nrs:
            guard let nrsConfig else {
                return .failure("未选中听书配置，或选中的配置已被删除，请在朗读面板重新选择引擎")
            }
            engineFingerprint = nrsConfig.fingerprint
        }
        let cacheKey = TTSAudioCache.key(text: sentence, settings: settings,
                                         engineFingerprint: engineFingerprint)
        if let cached = TTSAudioCache.load(key: cacheKey,
                                           days: settings.audioCacheDays) {
            return .success(cached)
        }
        let result: SynthesisOutcome
        switch settings.engine {
        case .azure:
            result = await synthesizeAzure(sentence: sentence, settings: settings)
        case .nrs:
            do {
                // 上面 switch 已 guard nrsConfig 非空，此处必有值
                result = .success(try await NRSExecutor.synthesize(
                    config: nrsConfig ?? NRSConfig(id: "", name: "", loginUrl: nil,
                                                   headers: [:], handles: [],
                                                   sourceFileName: nil),
                    text: sentence))
            } catch {
                result = .failure(error.localizedDescription)
            }
        }
        if case .success(let data) = result {
            TTSAudioCache.store(data: data, key: cacheKey,
                                days: settings.audioCacheDays)
        }
        return result
    }

    private nonisolated static func synthesizeAzure(
        sentence: String, settings: TTSSettings) async -> SynthesisOutcome {
        guard let key = Keychain.loadAzureKey(), !key.isEmpty else {
            return .failure("未填 Azure 密钥，请在朗读面板保存密钥")
        }
        let region = settings.region
        guard let url = URL(string: "https://\(region).tts.speech.microsoft.com/cognitiveservices/v1")
        else { return .failure("Azure 区域不合法：\(region)") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        request.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        request.setValue("NovelReader", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(SSMLBuilder.buildSentence(sentence, settings: settings).utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure("Azure 无响应")
            }
            guard http.statusCode == 200 else {
                return .failure("Azure HTTP \(http.statusCode)，请检查密钥与区域")
            }
            return .success(data)
        } catch {
            return .failure("Azure 网络失败：\(error.localizedDescription)")
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
    }

    private func startSleepTimer(minutes: Int, generation gen: Int) {
        sleepTask?.cancel()
        guard minutes > 0 else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.generation == gen else { return }
                self.stop()
            }
        }
    }
}

extension AzureTTSPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playbackContinuation?.resume()
            self.playbackContinuation = nil
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            self.playbackContinuation?.resume()
            self.playbackContinuation = nil
        }
    }
}
