import AVFoundation
import Foundation

/// Azure REST 逐句合成 + 顺序播放（D-05）。
/// 每句一个 SSML 请求；播放当前句时预合成下一句；句间按句末标点档位等待。
@MainActor
final class AzureTTSPlayer: NSObject, ObservableObject {
    enum State: Equatable { case idle, synthesizing, playing, paused, failed(String) }

    @Published private(set) var state: State = .idle
    @Published private(set) var currentSentenceIndex: Int = -1
    @Published private(set) var sentences: [String] = []

    private var settings = TTSSettings()
    private var player: AVAudioPlayer?
    private var prefetchTask: Task<Data?, Never>?
    private var prefetchedIndex: Int = -1
    private var sleepTask: Task<Void, Never>?
    private var generation = 0 // stop/重播时作废旧回调

    var isActive: Bool { state == .playing || state == .paused || state == .synthesizing }

    /// 从指定句开始朗读（sentences 应为已过滤文本的句子）
    func play(sentences: [String], from startIndex: Int = 0, settings: TTSSettings) {
        stop()
        guard !sentences.isEmpty else { return }
        self.sentences = sentences
        self.settings = settings
        generation += 1
        let gen = generation
        configureAudioSession()
        startSleepTimer(minutes: settings.sleepMinutes, generation: gen)
        Task { await playFrom(index: startIndex, generation: gen) }
    }

    func pause() {
        guard state == .playing else { return }
        player?.pause()
        state = .paused
    }

    func resume() {
        guard state == .paused else { return }
        player?.play()
        state = .playing
    }

    func stop() {
        generation += 1
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchedIndex = -1
        sleepTask?.cancel()
        sleepTask = nil
        player?.stop()
        player = nil
        playbackContinuation?.resume() // stop 不触发 delegate，手动放行等待中的循环
        playbackContinuation = nil
        currentSentenceIndex = -1
        if state != .idle { state = .idle }
    }

    // MARK: - 播放循环

    private func playFrom(index: Int, generation gen: Int) async {
        var i = index
        while i < sentences.count {
            guard gen == generation else { return }
            currentSentenceIndex = i
            state = .synthesizing
            let data: Data?
            if prefetchedIndex == i, let task = prefetchTask {
                data = await task.value
                prefetchTask = nil
                prefetchedIndex = -1
            } else {
                data = await synthesize(sentence: sentences[i])
            }
            guard gen == generation else { return }
            guard let data else {
                state = .failed("Azure 合成失败，请检查密钥、区域与网络")
                return
            }
            // 预合成下一句
            if i + 1 < sentences.count {
                let next = sentences[i + 1]
                prefetchedIndex = i + 1
                prefetchTask = Task { [weak self] in
                    await self?.synthesize(sentence: next)
                }
            }
            do {
                let audioPlayer = try AVAudioPlayer(data: data)
                audioPlayer.delegate = self
                player = audioPlayer
                audioPlayer.prepareToPlay()
                audioPlayer.play()
                state = .playing
            } catch {
                state = .failed("音频播放失败：\(error.localizedDescription)")
                return
            }
            await waitForPlaybackEnd(generation: gen)
            guard gen == generation else { return }
            // 句间停顿：按句末标点选档（逗号句/分号句/句号句/省略号句）
            let pauseMs = pauseAfter(sentence: sentences[i])
            if pauseMs > 0, i + 1 < sentences.count {
                try? await Task.sleep(nanoseconds: UInt64(pauseMs) * 1_000_000)
            }
            i += 1
        }
        if gen == generation {
            state = .idle
            currentSentenceIndex = -1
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

    // MARK: - Azure REST

    private func synthesize(sentence: String) async -> Data? {
        guard let key = Keychain.loadAzureKey(), !key.isEmpty else { return nil }
        let region = settings.region
        guard let url = URL(string: "https://\(region).tts.speech.microsoft.com/cognitiveservices/v1")
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("application/ssml+xml", forHTTPHeaderField: "Content-Type")
        request.setValue("audio-24khz-48kbitrate-mono-mp3", forHTTPHeaderField: "X-Microsoft-OutputFormat")
        request.setValue("NovelReader", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(SSMLBuilder.buildSentence(sentence, settings: settings).utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return data
        } catch {
            return nil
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
