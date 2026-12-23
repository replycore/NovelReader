import XCTest
@testable import NovelReader

/// D-83：封面裁剪 sheet 空白根治。裁剪数据必须随
/// sheet item 携带，内容不读跨呈现的外部 @State。
final class Wave47CoverCropSheetTests: XCTestCase {
    func testCropSheetCarriesImageData() {
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let sheet = BookInfoEditorView.CoverSheet.crop(data)
        XCTAssertEqual(sheet.id, "crop")
        guard case .crop(let carried) = sheet else {
            return XCTFail("crop 应携带图片数据")
        }
        XCTAssertEqual(carried, data)
    }

    func testCoverSheetIDsDistinct() {
        typealias Sheet = BookInfoEditorView.CoverSheet
        let ids = [Sheet.photo.id, Sheet.file.id,
                   Sheet.search.id, Sheet.crop(Data()).id]
        XCTAssertEqual(Set(ids).count, ids.count)
    }
}
