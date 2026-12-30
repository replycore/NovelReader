import XCTest
@testable import NovelReader

/// D-139：正音量播放端增益（引擎 SSML 上限钳制）
final class Wave98AudioGainTests: XCTestCase {

    func testGainMapping() {
        XCTAssertEqual(
            AudioGainPolicy.gain(volumePercent: -50), 1)
        XCTAssertEqual(
            AudioGainPolicy.gain(volumePercent: 0), 1)
        XCTAssertEqual(
            AudioGainPolicy.gain(volumePercent: 50), 1.5)
        XCTAssertEqual(
            AudioGainPolicy.gain(volumePercent: 100), 2)
        XCTAssertEqual(
            AudioGainPolicy.gain(volumePercent: 200), 2)
    }

    func testLimitedLouderNoClip() {
        // 小信号严格线性 2 倍（D-146 前瞻限幅，
        // 不再 tanh 全波形整形）
        let small = AudioGainPolicy.limited(
            channels: [[0.1, -0.1, 0.1]], gain: 2,
            sampleRate: 24_000)
        XCTAssertEqual(small[0][0], 0.2, accuracy: 0.0001)
        XCTAssertEqual(small[0][1], -0.2, accuracy: 0.0001)
        // 大信号峰值不超天花板
        let large = AudioGainPolicy.limited(
            channels: [[0.9, -0.9]], gain: 2,
            sampleRate: 24_000)
        XCTAssertLessThanOrEqual(
            large[0][0], AudioGainPolicy.ceiling)
        XCTAssertGreaterThanOrEqual(
            large[0][1], -AudioGainPolicy.ceiling)
        // gain 1 原样
        XCTAssertEqual(
            AudioGainPolicy.limited(
                channels: [[0.5]], gain: 1,
                sampleRate: 24_000),
            [[0.5]])
    }

    func testWavEncoding() {
        let wav = AudioGainPolicy.wavData(
            channels: [[0, 0.5, -0.5, 1]],
            sampleRate: 24_000)
        XCTAssertNotNil(wav)
        // 44 头 + 4 帧 * 1 声道 * 2 字节
        XCTAssertEqual(wav?.count, 44 + 8)
        XCTAssertEqual(
            wav.flatMap { String(data: $0.prefix(4),
                                 encoding: .ascii) },
            "RIFF")
        XCTAssertNil(AudioGainPolicy.wavData(
            channels: [], sampleRate: 24_000))
        XCTAssertNil(AudioGainPolicy.wavData(
            channels: [[0], [0, 1]], sampleRate: 24_000))
    }

    func testAmplifiedPassthroughNonPositive() {
        let data = Data([1, 2, 3])
        XCTAssertEqual(
            AudioGain.amplified(data, volumePercent: 0),
            data)
        XCTAssertEqual(
            AudioGain.amplified(data, volumePercent: -50),
            data)
        // 坏数据正音量解码失败回原数据不丢句
        XCTAssertEqual(
            AudioGain.amplified(data, volumePercent: 100),
            data)
    }
}
