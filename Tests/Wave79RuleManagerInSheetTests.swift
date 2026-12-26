import XCTest
@testable import NovelReader

/// D-120：多音字管理与修改读音同高 308 调度，
/// 编辑在同一 sheet 内切换，不收起重弹。
final class Wave79RuleManagerInSheetTests: XCTestCase {
    func testOpenEditorStaysInSameSheetState() {
        var state = ReaderLayoutPolicy
            .RuleManagerSheetState<String>()
        XCTAssertFalse(state.isEditing)
        state.openEditor("pronounce")
        XCTAssertTrue(state.isEditing)
        XCTAssertEqual(state.editor, "pronounce")
    }

    func testSaveAndCancelReturnToList() {
        var state = ReaderLayoutPolicy
            .RuleManagerSheetState<String>()
        state.openEditor("pronounce")
        state.finishEditor()
        XCTAssertFalse(state.isEditing)
        // 添加同样进编辑页，取消回列表
        state.openEditor("pronounce")
        state.finishEditor()
        XCTAssertNil(state.editor)
    }

    func testDismissResetReopensOnList() {
        var state = ReaderLayoutPolicy
            .RuleManagerSheetState<String>()
        state.openEditor("filter")
        state.reset()
        XCTAssertFalse(state.isEditing)
    }

    func testEditorSharesBottomMenuCompactHeight() {
        // 管理页/编辑页/独立编辑 sheet 共用
        // readerMenuDetents 的 308 紧凑高
        XCTAssertEqual(
            ReaderLayoutPolicy.bottomMenuCompactHeight, 308)
    }
}
