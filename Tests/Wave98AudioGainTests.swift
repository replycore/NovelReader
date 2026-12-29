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

    func testAmplifiedSampleLouderNoClip() {
        // 小信号近 2 倍，大信号软限幅不超 ±1
        let small = AudioGainPolicy.amplifiedSample(
            0.1, gain: 2)
        XCTAssertGreaterThan(small, 0.19)
        XCTAssertLessThan(small, 0.21)
        let large = AudioGainPolicy.amplifiedSample(
            0.9, gain: 2)
        XCTAssertGreaterThan(large, 0.9)
        XCTAssertLessThanOrEqual(large, 1)
        let negative = AudioGainPolicy.amplifiedSample(
            -0.9, gain: 2)
        XCTAssertLessThan(negative, -0.9)
        XCTAssertGreaterThanOrEqual(negative, -1)
        // gain 1 原样
        XCTAssertEqual(
            AudioGainPolicy.amplifiedSample(0.5, gain: 1),
            0.5)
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
