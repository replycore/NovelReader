import XCTest
@testable import NovelReader

/// D-146：正音量增益变色破音——tanh 全波形整形
/// 改前瞻限幅，阈下严格线性、峰值平滑降增益
final class Wave105AudioLimiterTests: XCTestCase {

    /// 阈下波形严格线性：正弦峰值 0.4 x2 = 0.8
    /// 不到天花板，逐样本应恰为 2 倍（tanh 旧法
    /// 0.4 会被压到 0.664 而非 0.8，波形变色）
    func testBelowCeilingStrictlyLinear() {
        let frames = 2400
        let sine = (0..<frames).map {
            Float(0.4 * sin(2 * Double.pi * Double($0) / 240))
        }
        let out = AudioGainPolicy.limited(
            channels: [sine], gain: 2, sampleRate: 24_000)[0]
        for i in 0..<frames {
            XCTAssertEqual(out[i], sine[i] * 2,
                           accuracy: 0.0001, "frame \(i)")
        }
    }

    /// 峰值限幅不削波且不压扁邻近小信号：
    /// 静默底 0.1 中一个 0.9 峰值，远处小信号
    /// 仍 2 倍，峰值不超天花板，峰后增益释放
    /// 平滑回升（不瞬间跳回、不抽吸）
    func testPeakLimitedNeighborsLinear() {
        var input = [Float](repeating: 0.1, count: 24_000)
        input[12_000] = 0.9
        let out = AudioGainPolicy.limited(
            channels: [input], gain: 2,
            sampleRate: 24_000)[0]
        XCTAssertLessThanOrEqual(
            out[12_000], AudioGainPolicy.ceiling)
        // 峰值前 0.4 秒：严格 2 倍
        XCTAssertEqual(out[2400], 0.2, accuracy: 0.0001)
        // 峰后紧邻：增益被压住，未跳回 2 倍
        XCTAssertLessThan(out[12_001], 0.15)
        // 峰后 0.4 秒：释放完成回到 2 倍
        XCTAssertEqual(out[21_600], 0.2, accuracy: 0.005)
        // 全程不超天花板
        XCTAssertLessThanOrEqual(
            out.max() ?? 0, AudioGainPolicy.ceiling)
    }

    /// 多声道 linked：同一帧左右声道共用增益，
    /// 声像比例不变
    func testStereoLinkedGain() {
        let out = AudioGainPolicy.limited(
            channels: [[0.9, 0.9], [0.3, 0.3]],
            gain: 2, sampleRate: 24_000)
        XCTAssertEqual(out[0][0] / out[1][0], 3,
                       accuracy: 0.001)
        XCTAssertLessThanOrEqual(
            out[0][0], AudioGainPolicy.ceiling)
    }

    /// 持续大信号（峰值 0.8 正弦 x2 本应 1.6）：
    /// 输出峰值贴天花板不超，增益在一个周期内
    /// 近恒定（限幅降的是整体增益，不压波形）
    func testSustainedLoudSine() {
        let frames = 24_000
        let sine = (0..<frames).map {
            Float(0.8 * sin(2 * Double.pi * Double($0) / 240))
        }
        let out = AudioGainPolicy.limited(
            channels: [sine], gain: 2, sampleRate: 24_000)[0]
        XCTAssertLessThanOrEqual(
            out.max() ?? 0, AudioGainPolicy.ceiling)
        XCTAssertGreaterThan(out.max() ?? 0, 0.85)
        // 一个周期内增益近恒定（实测 1.150...1.167，
        // 变化 1.4%）：波形形状保留。tanh 旧法同
        // 周期增益比从近 2 压到 0.95，逐周期压扁
        // 即变色破音——以此为判别量
        let ratios = (12_000..<12_240)
            .filter { abs(sine[$0]) > 0.2 }
            .map { out[$0] / sine[$0] }
        XCTAssertFalse(ratios.isEmpty)
        XCTAssertLessThan(
            (ratios.max() ?? 0) / (ratios.min() ?? 1), 1.15)
    }
}
