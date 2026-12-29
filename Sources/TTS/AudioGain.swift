import AVFoundation
import Foundation

/// 正音量播放端增益（D-139）：Azure/Edge SSML
/// prosody volume 绝对值 0...100、默认即 100 上限，
/// 相对 +100% 被引擎钳到上限，与 +0% 同响——旧链
/// 滑杆/SSML/缓存键都通，但正值实际不生效（离线
/// utterance.volume 同样钳 1.0）。修：音量 >0 时
/// 播放前把合成音频解码 PCM 做增益（+100% = 2 倍
/// 振幅，tanh 软限幅防削波），编码 WAV 交
/// AVAudioPlayer；落盘缓存仍是引擎原音，不重复
/// 增益、换音量不串。音量 <=0 不走这里：负值由
/// 引擎 SSML/参数降低（旧口径不变），0 原样。
/// 解码失败回原音频播放（不因增益失败停播）。
enum AudioGainPolicy {
    /// 音量百分比 → 播放增益倍数：<=0 为 1（不增益），
    /// +50% = 1.5，+100% = 2，超界夹到 100
    static func gain(volumePercent: Double) -> Double {
        guard volumePercent > 0 else { return 1 }
        return 1 + min(volumePercent, 100) / 100
    }

    /// 单样本增益 + tanh 软限幅：小信号近线性放大，
    /// 大信号渐近 ±1 不硬削波
    static func amplifiedSample(_ sample: Float,
                                gain: Double) -> Float {
        guard gain > 1 else { return sample }
        return Float(tanh(Double(sample) * gain))
    }

    /// PCM16 WAV 编码（纯函数）：channels 为每声道
    /// Float 样本（-1...1），声道数/采样率原样保留
    static func wavData(channels: [[Float]],
                        sampleRate: Int) -> Data? {
        guard let frames = channels.first?.count, frames > 0,
              !channels.isEmpty,
              channels.allSatisfy({ $0.count == frames }),
              sampleRate > 0 else { return nil }
        let channelCount = channels.count
        let bytesPerSample = 2
        let dataBytes = frames * channelCount * bytesPerSample
        var data = Data()
        data.reserveCapacity(44 + dataBytes)
        func append32(_ value: UInt32) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 4))
        }
        func append16(_ value: UInt16) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 2))
        }
        data.append(Data("RIFF".utf8))
        append32(UInt32(36 + dataBytes))
        data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8))
        append32(16)
        append16(1) // PCM
        append16(UInt16(channelCount))
        append32(UInt32(sampleRate))
        append32(UInt32(sampleRate * channelCount
                        * bytesPerSample))
        append16(UInt16(channelCount * bytesPerSample))
        append16(16)
        data.append(Data("data".utf8))
        append32(UInt32(dataBytes))
        for frame in 0..<frames {
            for channel in channels {
                let clamped = min(max(channel[frame], -1), 1)
                var v = Int16(clamped * 32_767).littleEndian
                data.append(Data(bytes: &v, count: 2))
            }
        }
        return data
    }
}

enum AudioGain {
    /// 音量 >0 时返回增益后的 WAV 数据，否则原数据。
    /// 每句播放前调用；句音频几秒、24kHz 单声道，
    /// 解码+编码开销远小于一句播放时长。
    static func amplified(_ data: Data,
                          volumePercent: Double) -> Data {
        let gain = AudioGainPolicy.gain(
            volumePercent: volumePercent)
        guard gain > 1 else { return data }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "nr-gain-\(UUID().uuidString).audio")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        do {
            try data.write(to: tempURL)
            let file = try AVAudioFile(forReading: tempURL)
            let format = file.processingFormat
            guard file.length > 0,
                  file.length <= AVAudioFramePosition(
                    Int32.max) else { return data }
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(file.length))
            else { return data }
            try file.read(into: buffer)
            guard let channelData = buffer.floatChannelData,
                  buffer.frameLength > 0 else { return data }
            let channels = (0..<Int(format.channelCount)).map {
                channel in
                (0..<Int(buffer.frameLength)).map { frame in
                    AudioGainPolicy.amplifiedSample(
                        channelData[channel][frame], gain: gain)
                }
            }
            return AudioGainPolicy.wavData(
                channels: channels,
                sampleRate: Int(format.sampleRate)) ?? data
        } catch {
            return data
        }
    }
}
