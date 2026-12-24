import XCTest
@testable import NovelReader

/// D-99：多音字字+词条件、带调拼音、底栏入口
final class Wave59PolyphoneTests: XCTestCase {

    func testToneMarksAllVowelsRoundtrip() {
        let marked = "ā á ǎ à ē é ě è ī í ǐ ì ō ó ǒ ò ū ú ǔ ù ǖ ǘ ǚ ǜ"
        let sapi = "a1 a2 a3 a4 e1 e2 e3 e4 i1 i2 i3 i4 "
            + "o1 o2 o3 o4 u1 u2 u3 u4 v1 v2 v3 v4"
        XCTAssertEqual(PinyinTone.sapi(marked), sapi)
        XCTAssertEqual(PinyinTone.marked(sapi), marked)
        XCTAssertEqual(PinyinTone.marked("chong2"), "chóng")
        XCTAssertEqual(PinyinTone.marked("lv4"), "lǜ")
        XCTAssertEqual(PinyinTone.marked("liu2"), "liú")
        XCTAssertEqual(PinyinTone.marked("shui3"), "shuǐ")
        XCTAssertEqual(PinyinTone.marked("hou4"), "hòu")
        XCTAssertNil(PinyinTone.marked("chong\"/>"))
    }

    func testContextWordPositions() {
        // 字在词前/中/后
        let front = PronunciationRule(
            character: "重", contextWord: "重复",
            pinyin: "chóng")
        let middle = PronunciationRule(
            character: "行", contextWord: "银行行长",
            pinyin: "háng")
        let back = PronunciationRule(
            character: "长", contextWord: "行长",
            pinyin: "zhǎng")
        let ssml = SSMLBuilder.buildSentence(
            "重复去银行行长家，重要行走长大",
            settings: TTSSettings(),
            pronunciation: [front, middle, back])
        XCTAssertTrue(ssml.contains(
            "ph=\"chong2\">重</phoneme>复"))
        XCTAssertTrue(ssml.contains(
            "银<phoneme alphabet=\"sapi\" ph=\"hang2\">行</phoneme>"))
        XCTAssertTrue(ssml.contains(
            "ph=\"zhang3\">长</phoneme>家"))
        // 词境外不标
        XCTAssertFalse(ssml.contains("ph=\"chong2\">重</phoneme>要"))
    }

    func testNoContextAppliesEverywhereAndLongContextWins() {
        let all = PronunciationRule(
            character: "重", pinyin: "zhòng")
        let context = PronunciationRule(
            character: "重", contextWord: "重复",
            pinyin: "chóng")
        let ssml = SSMLBuilder.buildSentence(
            "重要重复", settings: TTSSettings(),
            pronunciation: [all, context])
        XCTAssertTrue(ssml.contains("ph=\"zhong4\">重</phoneme>要"))
        XCTAssertTrue(ssml.contains("ph=\"chong2\">重</phoneme>复"))
    }

    func testLegacyDecodeMigratesNumericTone() throws {
        let json = """
        {"word":"行","pinyin":"hang2","scope":"全文（所有书）"}
        """
        let rule = try JSONDecoder().decode(
            PronunciationRule.self, from: Data(json.utf8))
        XCTAssertEqual(rule.character, "行")
        XCTAssertEqual(rule.contextWord, "")
        XCTAssertEqual(rule.pinyin, "háng")
        XCTAssertTrue(rule.isValid)
        let bad = PronunciationRule(
            character: "重", contextWord: "银行",
            pinyin: "chóng")
        XCTAssertFalse(bad.isValid)
    }

    func testBottomBarHasPolyphone() {
        XCTAssertEqual(
            ReaderBottomBarAction.allCases.map(\.rawValue),
            ["目录", "睡眠", "布局", "多音字"])
    }
}
