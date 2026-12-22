import XCTest
@testable import NovelReader

/// D-64 审计：占位单遍替换/指纹漏扫 body/转换丢字段/
/// 链接 SSRF/编辑器校验。脱敏构造样本。
final class Wave28AuditD64Tests: XCTestCase {

    func testTextNotRescannedForPlaceholders() {
        // 正文含占位字面量不被二次替换
        let out = NRSExecutor.substitute(
            "text={{text}}&v={{voice}}",
            text: "他说{{voice}}和@json:rate",
            variables: ["voiceName": "V1", "rate": "+10%"])
        XCTAssertEqual(out, "text=他说{{voice}}和@json:rate&v=V1")
        // 整值/花括号的 App 键名是固定字面量不当字段引用
        XCTAssertEqual(NRSExecutor.substitute(
            "rate", text: "x", variables: ["rate": "+10%"]), "rate")
        XCTAssertEqual(NRSExecutor.substitute(
            "{rate}", text: "x", variables: ["rate": "+10%"]), "{rate}")
        // parser 字段引用仍生效
        XCTAssertEqual(NRSExecutor.substitute(
            "{token}", text: "x", variables: ["token": "abc"]), "abc")
        // speakSpeed 换算倍率
        XCTAssertEqual(NRSExecutor.substitute(
            "{{speakSpeed/10}}", text: "x",
            variables: ["rate": "+50%"]), "1.50")
    }

    func testBodyTemplateSettingsInFingerprintKeys() throws {
        // SSML body 里的音色/语速占位必须进缓存指纹口径，
        // 否则换音色串旧音（审计高危）
        let json = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"az2",
         "_TTSName":"Azure 示例",
         "ttsHandles":[{"processType":1,"forGetMethod":0,
           "parser":{"playData":"ResponseData"},
           "url":"https://example.com/v1",
           "params":{"text":["@dyn:r",
             "<speak><voice name=\"%@voiceName&\">%@content&</voice></speak>"]},
           "httpConfigs":{"customFormatParams":"params[text]",
             "headers":{"Content-Type":"application/ssml+xml"}}}],
         "voiceList":[{"name":"v1","display":"v1"}]}
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        XCTAssertTrue(config.appSettingKeysUsed.contains("voiceName"))
    }

    func testArrayParamNotBodyRejectedAndTopCookiesKept() throws {
        let bad = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSName":"x",
         "ttsHandles":[{"forGetMethod":1,"url":"https://example.com/x",
           "params":{"text":"%@","tags":["a","b"]},
           "parser":{"playData":"ResponseData"}}]}
        """#
        XCTAssertThrowsError(
            try NRSConfigParser.parse(data: Data(bad.utf8)))
        let ok = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSName":"x",
         "httpConfigs":{"useCookies":false},
         "ttsHandles":[{"forGetMethod":1,"url":"https://example.com/x",
           "params":{"text":"%@"},
           "parser":{"playData":"ResponseData"}}]}
        """#
        let config = try NRSConfigParser.parse(data: Data(ok.utf8))[0]
        XCTAssertEqual(config.handles[0].useCookies, false)
    }

    func testMixedArrayAndDuplicateID() throws {
        let mixed = #"""
        [{"format":"NovelReaderTTS","version":1,"id":"own1",
          "name":"自有","steps":[{"url":"https://example.com/a",
          "params":{"text":"{{text}}"}}]},
         {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"iread1",
          "_TTSName":"爱阅记",
          "ttsHandles":[{"forGetMethod":1,
            "url":"https://example.com/b",
            "params":{"text":"%@"},
            "parser":{"playData":"ResponseData"}}]}]
        """#
        let configs = try NRSConfigParser.parse(data: Data(mixed.utf8))
        XCTAssertEqual(configs.map(\.id), ["own1", "iread1"])
        // 自有格式省略 method/headers/response 可解码
        XCTAssertTrue(configs[0].handles[0].isGET)
        let dup = #"""
        [{"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"same",
          "_TTSName":"一","ttsHandles":[{"forGetMethod":1,
            "url":"https://example.com/a","params":{"text":"%@"},
            "parser":{"playData":"ResponseData"}}]},
         {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"same",
          "_TTSName":"二","ttsHandles":[{"forGetMethod":1,
            "url":"https://example.com/b","params":{"text":"%@"},
            "parser":{"playData":"ResponseData"}}]}]
        """#
        XCTAssertThrowsError(
            try NRSConfigParser.parse(data: Data(dup.utf8)))
    }

    func testImportLinkBlocksPrivateHosts() {
        for link in ["https://127.0.0.1/cfg.json",
                     "https://192.168.1.1/cfg.json",
                     "https://10.0.0.5/cfg.json",
                     "https://172.16.0.1/cfg.json",
                     "https://localhost/cfg.json",
                     "https://nas.local/cfg.json",
                     "iReadNote://import/itts=https://127.0.0.1/x",
                     "legado://import/httpTTS?src=https%3A%2F%2F192.168.1.2%2Fx"] {
            XCTAssertNil(NRSImportLink.resolve(link), link)
        }
        XCTAssertNotNil(NRSImportLink.resolve(
            "https://tts.yfi.moe/api/ifreetime?k=1"))
        XCTAssertFalse(NRSImportLink.isBlockedHost("8.8.8.8"))
        XCTAssertTrue(NRSImportLink.isBlockedHost("100.64.1.1"))
    }

    func testDraftValidationAndStableID() {
        var draft = NRSConfigDraft()
        draft.name = "x"
        draft.steps[0].url = "https://example.com/x?v={{voice}}"
        XCTAssertTrue(draft.validationErrors.isEmpty,
                      draft.validationErrors.joined())
        // headers 重复键拦截（旧实现 build 直接崩）
        draft.steps[0].headers = [.init(key: "Authorization", value: "a"),
                                  .init(key: "authorization", value: "b")]
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("headers") })
        draft.steps[0].headers = []
        // GET + body 模板拦截；body+params 并存拦截
        draft.steps[0].bodyTemplate = "<speak>{{text}}</speak>"
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("GET") })
        draft.steps[0].isGET = false
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("params") })
        draft.steps[0].params = []
        XCTAssertTrue(draft.validationErrors.isEmpty,
                      draft.validationErrors.joined())
        // 试听与保存同 ID
        XCTAssertEqual(draft.build().id, draft.build().id)
    }

    func testDraftStepParserFollowsStep() throws {
        // 删第一步后第二步的 parser 字段不串位
        let json = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"two",
         "_TTSName":"两步",
         "ttsHandles":[
           {"forGetMethod":1,"url":"https://example.com/a",
            "params":{"text":"%@"},
            "parser":{"playData":"ResponseData","tokenA":"data.token"}},
           {"forGetMethod":1,"url":"https://example.com/b",
            "params":{"text":"%@","t":"{tokenA}"},
            "parser":{"playData":"ResponseData","tokenB":"data.other"}}]}
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        var draft = NRSConfigDraft(config: config)
        draft.steps.removeFirst()
        let rebuilt = draft.build()
        XCTAssertEqual(rebuilt.handles.count, 1)
        XCTAssertEqual(rebuilt.handles[0].parser["tokenB"], "data.other")
        XCTAssertNil(rebuilt.handles[0].parser["tokenA"])
    }
}
