import XCTest
@testable import NovelReader

/// D-66：页脚双百分比去重（章末正文内上一章/下一章行已删，
/// 底栏保留，属布局层靠真机清单验证）
final class Wave30FooterDedupTests: XCTestCase {

    func testDefaultComboShowsOnePercent() {
        // 默认组合正是截图的双 0% 来源
        let s = ReaderSettings()
        XCTAssertEqual(s.footerContent, .progress)
        XCTAssertEqual(s.progressStyle, .percent)
        XCTAssertFalse(FooterProgressDedup.showsContentText(
            content: s.footerContent, style: s.progressStyle))
        XCTAssertFalse(FooterProgressDedup.showsContentText(
            content: .progress, style: .percentAndBar))
    }

    func testComplementaryCombosKeepBoth() {
        // 进度条/圆环与百分比文本互补；样式不显示靠内容文本
        for style in [ProgressStyle.bar, .ring, .none] {
            XCTAssertTrue(FooterProgressDedup.showsContentText(
                content: .progress, style: style))
        }
        // 内容非进度时文本照常显示
        for content in HeaderFooterContent.allCases where content != .progress {
            for style in ProgressStyle.allCases {
                XCTAssertTrue(FooterProgressDedup.showsContentText(
                    content: content, style: style))
            }
        }
    }
}
