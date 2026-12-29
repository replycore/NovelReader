import XCTest
@testable import NovelReader

/// D-137：中文五调 āáǎàa，轻声无调
final class Wave96NeutralToneTests: XCTestCase {

    func testNeutralToneAllVowelsRoundtrip() {
        // 全元音轻声：显示无调，sapi 标 5
        let neutral = "a e i o u ü"
        let sapi = "a5 e5 i5 o5 u5 v5"
        XCTAssertEqual(PinyinTone.sapi(neutral), sapi)
        XCTAssertEqual(PinyinTone.marked(sapi), neutral)
        XCTAssertEqual(PinyinTone.marked(neutral), neutral)
        // 五调同列往返
        XCTAssertEqual(
            PinyinTone.sapi("ā á ǎ à a"),
            "a1 a2 a3 a4 a5")
        XCTAssertEqual(
            PinyinTone.marked("a1 a2 a3 a4 a5"),
            "ā á ǎ à a")
    }

    func testNeutralToneWords() {
        // 的/了/吗/子/们轻声
        for word in ["de", "le", "ma", "zi", "men"] {
            XCTAssertEqual(PinyinTone.marked(word), word)
            XCTAssertEqual(PinyinTone.sapi(word), word + "5")
            XCTAssertEqual(
                PinyinTone.marked(word + "5"), word)
            // 旧 0 调归一轻声
            XCTAssertEqual(
                PinyinTone.sapi(word + "0"), word + "5")
        }
        let rule = PronunciationRule(
            character: "的", pinyin: "de")
        XCTAssertTrue(rule.isValid)
        XCTAssertEqual(rule.pinyin, "de")
        XCTAssertEqual(rule.summary, "的 · de")
    }

    func testNeutralToneSSMLCarriesTone5() {
        let rule = PronunciationRule(
            character: "的", contextWord: "好的",
            pinyin: "de")
        let ssml = SSMLBuilder.buildSentence(
            "好的", settings: TTSSettings(),
            pronunciation: [rule])
        XCTAssertTrue(ssml.contains(
            "ph=\"de5\">的</phoneme>"))
        // 数字调输入 de5 存显示无调
        let numeric = PronunciationRule(
            character: "的", pinyin: "de5")
        XCTAssertEqual(numeric.pinyin, "de")
        XCTAssertTrue(numeric.isValid)
    }

    func testLegacyNeutralDecode() throws {
        let json = """
        {"word":"的","pinyin":"de5","scope":"全文（所有书）"}
        """
        let rule = try JSONDecoder().decode(
            PronunciationRule.self, from: Data(json.utf8))
        XCTAssertEqual(rule.pinyin, "de")
        XCTAssertTrue(rule.isValid)
    }
}
