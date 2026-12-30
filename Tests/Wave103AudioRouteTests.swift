import XCTest
@testable import NovelReader

final class Wave103AudioRouteTests: XCTestCase {
    private func action(
        reason: Int, prevPrivate: Bool, currPrivate: Bool,
        prevCh: Int = 2, currCh: Int = 2,
        playing: Bool = true, awaiting: Bool = false)
        -> AudioRoutePolicy.Action {
        AudioRoutePolicy.action(
            reason: reason,
            previousHadPrivateOutput: prevPrivate,
            currentHasPrivateOutput: currPrivate,
            previousBluetoothChannels: prevCh,
            currentBluetoothChannels: currCh,
            isPlayingOrSynthesizing: playing,
            awaitingReconnectResume: awaiting)
    }

    func testHeadphonesDisconnectedPauses() {
        // 两只都取下/耳机断开：私密输出消失暂停，
        // 不改走扬声器
        XCTAssertEqual(
            action(reason: 2, prevPrivate: true,
                   currPrivate: false, currCh: 0),
            .pauseAwaitReconnect)
        // 已暂停时不重复记等待
        XCTAssertEqual(
            action(reason: 2, prevPrivate: true,
                   currPrivate: false, currCh: 0,
                   playing: false),
            .none)
        // 原本扬声器播放断开无关设备不暂停
        XCTAssertEqual(
            action(reason: 2, prevPrivate: false,
                   currPrivate: false, prevCh: 0, currCh: 0),
            .none)
    }

    func testOneEarbudRemovedChannelDropPauses() {
        // 取下一只：路由仍在蓝牙、声道 2→1
        XCTAssertEqual(
            action(reason: 8, prevPrivate: true,
                   currPrivate: true, prevCh: 2, currCh: 1),
            .pauseAwaitReconnect)
        // 声道不变的配置变化不暂停
        XCTAssertEqual(
            action(reason: 8, prevPrivate: true,
                   currPrivate: true, prevCh: 2, currCh: 2),
            .none)
    }

    func testWearBackResumes() {
        // 重连新设备
        XCTAssertEqual(
            action(reason: 1, prevPrivate: false,
                   currPrivate: true, prevCh: 0,
                   playing: false, awaiting: true),
            .resume)
        // 两只都戴上声道 1→2
        XCTAssertEqual(
            action(reason: 8, prevPrivate: true,
                   currPrivate: true, prevCh: 1, currCh: 2,
                   playing: false, awaiting: true),
            .resume)
        // 没在等恢复时戴耳机不擅自播放
        XCTAssertEqual(
            action(reason: 1, prevPrivate: false,
                   currPrivate: true, prevCh: 0,
                   playing: false, awaiting: false),
            .none)
        // 等恢复但仍单耳不恢复
        XCTAssertEqual(
            action(reason: 8, prevPrivate: true,
                   currPrivate: true, prevCh: 1, currCh: 1,
                   playing: false, awaiting: true),
            .none)
    }

    func testPrivateOutputPortTypes() {
        XCTAssertTrue(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "BluetoothA2DPOutput"))
        XCTAssertTrue(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "Headphones"))
        XCTAssertFalse(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "Speaker"))
        XCTAssertFalse(AudioRoutePolicy.isPrivateOutput(
            portTypeRawValue: "Receiver"))
    }
}
