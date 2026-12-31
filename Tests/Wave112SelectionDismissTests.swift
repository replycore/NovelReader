import XCTest
@testable import NovelReader

/// D-153：长按选字菜单点外取消——捕获洞外扩拖柄
/// 余量夹屏、捕获条全屏减洞不重叠不漏、零矩形
/// 全屏捕获。视图点外/拖动/正文点按只取消不翻页
/// 由捕获条+performTap dismiss-only 兜底，真机验。
final class Wave112SelectionDismissTests: XCTestCase {
    private let screen = CGSize(width: 390, height: 844)

    func testCaptureHoleExpandsForHandlesAndClamps() {
        let hole = SelectionToolbarPolicy.captureHole(
            selectionRect: CGRect(x: 100, y: 200,
                                  width: 80, height: 30),
            screen: screen)
        XCTAssertEqual(hole, CGRect(x: 72, y: 172,
                                    width: 136, height: 86))
        // 贴边选区外扩夹回屏内，不出界
        let edge = SelectionToolbarPolicy.captureHole(
            selectionRect: CGRect(x: 0, y: 830,
                                  width: 50, height: 14),
            screen: screen)
        XCTAssertEqual(edge.minX, 0)
        XCTAssertEqual(edge.maxY, screen.height)
        XCTAssertGreaterThan(edge.width, 50)
    }

    func testCaptureHoleZeroRectMeansFullCapture() {
        let hole = SelectionToolbarPolicy.captureHole(
            selectionRect: .zero, screen: screen)
        XCTAssertEqual(hole, .zero)
        let strips = SelectionToolbarPolicy.captureStrips(
            hole: hole, screen: screen)
        XCTAssertEqual(strips, [CGRect(origin: .zero,
                                       size: screen)])
    }

    func testCaptureStripsCoverScreenMinusHole() {
        let hole = CGRect(x: 72, y: 172, width: 136, height: 86)
        let strips = SelectionToolbarPolicy.captureStrips(
            hole: hole, screen: screen)
        XCTAssertEqual(strips.count, 4)
        // 面积守恒：条总面积 = 全屏 - 洞
        let stripArea = strips.reduce(0.0) { $0 + Double($1.width * $1.height) }
        XCTAssertEqual(
            stripArea,
            Double(screen.width * screen.height - hole.width * hole.height),
            accuracy: 0.5)
        // 条不侵入洞内（拖柄区放行）
        for strip in strips {
            XCTAssertTrue(strip.intersection(hole).isEmpty
                          || strip.intersection(hole).width == 0
                          || strip.intersection(hole).height == 0)
        }
        // 四角与菜单外区域都在捕获条内
        for point in [CGPoint(x: 5, y: 5),
                      CGPoint(x: 385, y: 5),
                      CGPoint(x: 5, y: 839),
                      CGPoint(x: 385, y: 839),
                      CGPoint(x: 195, y: 500)] {
            XCTAssertTrue(strips.contains { $0.contains(point) },
                          "point \(point) 应被捕获")
        }
        // 洞中心（选区）不被捕获
        XCTAssertFalse(strips.contains {
            $0.contains(CGPoint(x: hole.midX, y: hole.midY))
        })
    }

    func testCaptureStripsHoleTouchingEdges() {
        // 洞贴顶贴左：只剩底/右两条
        let hole = CGRect(x: 0, y: 0, width: 100, height: 60)
        let strips = SelectionToolbarPolicy.captureStrips(
            hole: hole, screen: screen)
        XCTAssertEqual(strips.count, 2)
        let stripArea = strips.reduce(0.0) { $0 + Double($1.width * $1.height) }
        XCTAssertEqual(
            stripArea,
            Double(screen.width * screen.height - hole.width * hole.height),
            accuracy: 0.5)
        // 洞占满全屏：无捕获条
        let full = SelectionToolbarPolicy.captureStrips(
            hole: CGRect(origin: .zero, size: screen),
            screen: screen)
        XCTAssertTrue(full.isEmpty)
    }
}
