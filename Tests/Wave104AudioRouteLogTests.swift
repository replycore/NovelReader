import XCTest
@testable import NovelReader

/// D-145：2026-12-30 真机调试日志耳机信号定案。
/// 取下：reason=2 prev=[BluetoothA2DPOutput(ch=2)]
/// curr=[Speaker(ch=2)]，紧跟 interrupt began 暂停；
/// 戴回：reason=1 prev=[Speaker(ch=2)]
/// curr=[BluetoothA2DPOutput(ch=2)]。
/// 旧 action 恒 none，根因端口原始值写错
/// （BluetoothA2DP ≠ BluetoothA2DPOutput）。
final class Wave104AudioRouteLogTests: XCTestCase {
    func testBluetoothA2DPRawValueFromDeviceLog() {
        XCTAssertTrue(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "BluetoothA2DPOutput"))
        // 旧错误写法不再认，防回潮
        XCTAssertFalse(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "BluetoothA2DP"))
        XCTAssertFalse(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "Speaker"))
    }

    func testDeviceLogRemovalPausesAndWearBackResumes() {
        // 日志 #79 取下：playing 中私密输出消失
        XCTAssertEqual(
            AudioRoutePolicy.action(
                reason: 2,
                previousHadPrivateOutput:
                    AudioRoutePolicy.isPrivateOutput(
                        portTypeRawValue:
                            "BluetoothA2DPOutput"),
                currentHasPrivateOutput:
                    AudioRoutePolicy.isPrivateOutput(
                        portTypeRawValue: "Speaker"),
                previousBluetoothChannels: 2,
                currentBluetoothChannels: 0,
                isPlayingOrSynthesizing: true,
                awaitingReconnectResume: false),
            .pauseAwaitReconnect)
        // 日志 #86 戴回：等待中私密输出回来
        XCTAssertEqual(
            AudioRoutePolicy.action(
                reason: 1,
                previousHadPrivateOutput: false,
                currentHasPrivateOutput:
                    AudioRoutePolicy.isPrivateOutput(
                        portTypeRawValue:
                            "BluetoothA2DPOutput"),
                previousBluetoothChannels: 0,
                currentBluetoothChannels: 2,
                isPlayingOrSynthesizing: false,
                awaitingReconnectResume: true),
            .resume)
    }

    func testInterruptionPausedThenRouteStillAwaits() {
        // 中断先到已暂停、路由后到：中断前在播
        // 仍记等待重连，防 ended 走扬声器恢复
        XCTAssertEqual(
            AudioRoutePolicy.action(
                reason: 2,
                previousHadPrivateOutput: true,
                currentHasPrivateOutput: false,
                previousBluetoothChannels: 2,
                currentBluetoothChannels: 0,
                isPlayingOrSynthesizing: false,
                awaitingReconnectResume: false,
                interruptionPausedWasPlaying: true),
            .pauseAwaitReconnect)
        // 手动暂停（非中断暂停）取下耳机不记等待，
        // 戴回不擅自续
        XCTAssertEqual(
            AudioRoutePolicy.action(
                reason: 2,
                previousHadPrivateOutput: true,
                currentHasPrivateOutput: false,
                previousBluetoothChannels: 2,
                currentBluetoothChannels: 0,
                isPlayingOrSynthesizing: false,
                awaitingReconnectResume: false,
                interruptionPausedWasPlaying: false),
            .none)
    }
}
