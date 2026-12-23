import XCTest
@testable import NovelReader

/// D-78：听书设置页重设计，配置分组筛选纯逻辑
final class Wave40TTSSettingsRedesignTests: XCTestCase {

    private func config(_ name: String, group: String?) -> NRSConfig {
        NRSConfig(id: name, name: name, loginUrl: nil, headers: [:],
                  handles: [], sourceFileName: nil, group: group)
    }

    func testGroupsOrderAndUngroupedLast() {
        let configs = [config("a", group: "Azure"),
                       config("b", group: nil),
                       config("c", group: "Edge"),
                       config("d", group: "Azure"),
                       config("e", group: "  ")]
        XCTAssertEqual(NRSConfigGrouping.groups(configs),
                       ["Azure", "Edge", ""])
        XCTAssertEqual(NRSConfigGrouping.label(""), "未分组")
        XCTAssertEqual(NRSConfigGrouping.groups(
            [config("a", group: "Azure")]), ["Azure"])
        XCTAssertTrue(NRSConfigGrouping.groups([]).isEmpty)
    }

    func testFilteredByGroup() {
        let configs = [config("a", group: "Azure"),
                       config("b", group: nil),
                       config("c", group: " Azure ")]
        XCTAssertEqual(NRSConfigGrouping.filtered(configs, group: nil)
            .map(\.name), ["a", "b", "c"])
        XCTAssertEqual(NRSConfigGrouping.filtered(configs, group: "Azure")
            .map(\.name), ["a", "c"])
        XCTAssertEqual(NRSConfigGrouping.filtered(configs, group: "")
            .map(\.name), ["b"])
        XCTAssertTrue(NRSConfigGrouping.filtered(
            configs, group: "不存在").isEmpty)
    }
}
