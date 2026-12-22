import XCTest
@testable import NovelReader

/// D-62：爱阅记 voiceList/ttsConfigGroup/@json: 占位通用映射
/// 与 NovelReader 自有格式（脱敏构造样本，假 token/假域名）。
final class Wave26NRSVoiceListTests: XCTestCase {

    private let sampleJSON = #"""
    {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"cfg-voice",
     "ttsConfigGroup":"示例分组","_TTSName":"示例全中文",
     "ttsHandles":[{"forGetMethod":1,"processType":1,
       "params":{"pitch":"","rate":"","format":"audio-24khz-48kbitrate-mono-mp3",
                 "volume":"","voiceName":"@json:voiceName",
                 "token":"fake-token-for-test","text":"%@"},
       "url":"https://tts.example.com/api/synthesis",
       "parser":{"playData":"ResponseData"}}],
     "voiceList":[{"name":"zh-CN-XiaoxiaoNeural","display":"晓晓"},
                  {"name":"zh-CN-YunxiNeural","display":"云希"}]}
    """#

    func testParseGroupAndVoiceList() throws {
        let config = try NRSConfigParser.parse(
            data: Data(sampleJSON.utf8))[0]
        XCTAssertEqual(config.group, "示例分组")
        XCTAssertEqual(config.voiceList.map(\.name),
                       ["zh-CN-XiaoxiaoNeural", "zh-CN-YunxiNeural"])
        XCTAssertEqual(config.voiceList[0].display, "晓晓")
        // 默认第一个，用户选的须在表内
        XCTAssertEqual(config.effectiveVoiceName(selected: nil),
                       "zh-CN-XiaoxiaoNeural")
        XCTAssertEqual(
            config.effectiveVoiceName(selected: "zh-CN-YunxiNeural"),
            "zh-CN-YunxiNeural")
        XCTAssertEqual(config.effectiveVoiceName(selected: "不存在"),
                       "zh-CN-XiaoxiaoNeural")
    }

    func testPlaceholderAndEmptyParamsMapToAppSettings() throws {
        let config = try NRSConfigParser.parse(
            data: Data(sampleJSON.utf8))[0]
        var settings = TTSSettings()
        settings.rate = 10; settings.pitch = -5; settings.volume = 20
        let variables = settings.nrsAppVariables(
            voiceName: "zh-CN-YunxiNeural")
        let request = try NRSExecutor.makeRequest(
            handle: config.handles[0], step: 1, text: "你好",
            variables: variables, globalHeaders: config.headers)
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(url.contains("voiceName=zh-CN-YunxiNeural"), url)
        // 空串 rate/pitch/volume 用 App 设置填充（带符号百分比，
        // URL 编码后 %2B10%25 等），不省略参数
        XCTAssertTrue(url.contains("rate=%2B10%25"), url)
        XCTAssertTrue(url.contains("pitch=-5%25"), url)
        XCTAssertTrue(url.contains("volume=%2B20%25"), url)
        XCTAssertTrue(url.contains("format=audio-24khz"), url)
        XCTAssertFalse(url.contains("@json"), url)
        // 本配置吃到的 App 设置四项全中
        XCTAssertEqual(config.appSettingKeysUsed,
                       ["voiceName", "rate", "pitch", "volume"])
    }

    func testFixedParamsNotOverridden() throws {
        // 固定非空值不吃 App 设置；未知 @json: 占位清掉
        let handle = NRSHandle(
            isGET: true, processType: 1,
            url: "https://tts.example.com/x",
            params: ["text": .string("{{text}}"),
                     "voiceName": .string("{{voice}}"),
                     "rate": .string("+30%"),
                     "other": .string("@json:unknown")],
            parser: ["playData": "ResponseData"],
            headers: [:], useCookies: nil)
        let request = try NRSExecutor.makeRequest(
            handle: handle, step: 1, text: "雾桥",
            variables: ["voiceName": "V1", "rate": "+10%"],
            globalHeaders: [:])
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(url.contains("voiceName=V1"), url)
        XCTAssertTrue(url.contains("rate=%2B30%25"), url)
        XCTAssertFalse(url.contains("@json"), url)
        XCTAssertFalse(url.contains("%7B%7B"), url)
    }

    func testExportOwnFormatAndReimport() throws {
        let config = try NRSConfigParser.parse(
            data: Data(sampleJSON.utf8))[0]
        let exported = try config.exportData()
        let text = String(decoding: exported, as: UTF8.self)
        XCTAssertTrue(text.contains("\"NovelReaderTTS\""), text)
        XCTAssertTrue(text.contains("{{voice}}"), text)
        XCTAssertTrue(text.contains("{{text}}"), text)
        XCTAssertFalse(text.contains("@json:"), text)
        XCTAssertFalse(text.contains("ttsHandles"), text)
        let reimported = try NRSConfigParser.parse(data: exported)
        XCTAssertEqual(reimported.count, 1)
        XCTAssertEqual(reimported[0].id, config.id)
        XCTAssertEqual(reimported[0].group, "示例分组")
        XCTAssertEqual(reimported[0].voiceList.count, 2)
        XCTAssertEqual(reimported[0].handles[0].params["voiceName"],
                       .string("{{voice}}"))
        XCTAssertEqual(reimported[0].appSettingKeysUsed,
                       config.appSettingKeysUsed)
    }

    func testLegacyStoredConfigStillDecodes() throws {
        // 旧版落盘格式（handles/voiceList 键）不丢配置
        let legacy = #"""
        [{"id":"old1","name":"旧配置","headers":{},
          "handles":[{"isGET":true,"url":"https://tts.example.com/x",
                      "params":{"text":"%@","speed":1.5,
                                "count":2,"vip":true},"parser":{},
                      "headers":{}}]}]
        """#
        let configs = try JSONDecoder().decode(
            [NRSConfig].self, from: Data(legacy.utf8))
        XCTAssertEqual(configs[0].name, "旧配置")
        XCTAssertEqual(configs[0].voiceList, [])
        XCTAssertNil(configs[0].group)
        // params 裸值三型保真（合成 Codable 字典形态曾全挂）
        XCTAssertEqual(configs[0].handles[0].params["text"],
                       .string("%@"))
        XCTAssertEqual(configs[0].handles[0].params["speed"],
                       .number(1.5))
        XCTAssertEqual(configs[0].handles[0].params["count"],
                       .number(2))
        XCTAssertEqual(configs[0].handles[0].params["vip"],
                       .bool(true))
    }

    func testSettingsVoiceSelectionPersistenceAndOldJSON() throws {
        var settings = TTSSettings()
        settings.nrsVoiceByConfigID["cfg-voice"] = "zh-CN-YunxiNeural"
        settings.volume = 15
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(
            TTSSettings.self, from: data)
        XCTAssertEqual(decoded.nrsVoiceByConfigID["cfg-voice"],
                       "zh-CN-YunxiNeural")
        XCTAssertEqual(decoded.volume, 15)
        // 旧 JSON 无新字段取默认
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data(#"{"engine":"azure"}"#.utf8))
        XCTAssertEqual(old.nrsVoiceByConfigID, [:])
        XCTAssertEqual(old.volume, 0)
    }
}
