import XCTest
@testable import NovelReader

/// D-63：听书配置 UI 编辑器草稿校验/构建、导入链接解析、
/// tts.yfi.moe 实测格式（爱阅记 Azure 数组 params、阅读
/// legado GET/POST 两式）转换。脱敏构造样本。
final class Wave27ConfigEditorTests: XCTestCase {

    func testDraftValidation() {
        var draft = NRSConfigDraft()
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("名称") })
        draft.name = "测试"
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("URL") })
        draft.steps[0].url = "ftp://example.com/x"
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("不合法") })
        draft.steps[0].url = "https://tts.example.com/api"
        XCTAssertTrue(draft.validationErrors.isEmpty)
        // 去掉文本占位
        draft.steps[0].params = [.init(key: "voice", value: "{{voice}}")]
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("占位") })
        // 重复键/重复音色
        draft.steps[0].params = [.init(key: "text", value: "{{text}}"),
                                 .init(key: "text", value: "x")]
        draft.voices = [NRSVoice(name: "a", display: "a"),
                        NRSVoice(name: "a", display: "b")]
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("重复键") })
        XCTAssertTrue(draft.validationErrors.contains { $0.contains("音色") })
    }

    func testDraftBuildAndEditRoundTrip() throws {
        var draft = NRSConfigDraft()
        draft.name = " 我的配置 "
        draft.group = "分组"
        draft.voices = [NRSVoice(name: "v1", display: "")]
        draft.steps[0].url = "https://tts.example.com/api"
        draft.steps[0].params = [
            .init(key: "text", value: "{{text}}"),
            .init(key: "voiceName", value: "{{voice}}"),
            .init(key: "", value: "丢弃")]
        let config = draft.build()
        XCTAssertEqual(config.name, "我的配置")
        XCTAssertEqual(config.group, "分组")
        XCTAssertEqual(config.voiceList[0].display, "v1")
        XCTAssertEqual(config.handles[0].params.count, 2)
        // 编辑往返：id/字段保留，导出再导入一致
        let edit = NRSConfigDraft(config: config)
        XCTAssertEqual(edit.id, config.id)
        XCTAssertTrue(edit.validationErrors.isEmpty)
        let rebuilt = edit.build()
        XCTAssertEqual(rebuilt.id, config.id)
        let reparsed = try NRSConfigParser.parse(
            data: rebuilt.exportData())[0]
        XCTAssertEqual(reparsed.name, config.name)
        XCTAssertEqual(reparsed.handles[0].url, config.handles[0].url)
    }

    func testImportLinkResolve() {
        XCTAssertEqual(
            NRSImportLink.resolve(
                "iReadNote://import/itts=https://tts.yfi.moe/api/ifreetime?k=1")?
                .absoluteString,
            "https://tts.yfi.moe/api/ifreetime?k=1")
        XCTAssertEqual(
            NRSImportLink.resolve(
                "legado://import/httpTTS?src=https%3A%2F%2Ftts.yfi.moe%2Fapi%2Flegado%3Fk%3D1")?
                .absoluteString,
            "https://tts.yfi.moe/api/legado?k=1")
        XCTAssertEqual(
            NRSImportLink.resolve("https://example.com/cfg.json")?.host,
            "example.com")
        XCTAssertNil(NRSImportLink.resolve("{\"not\":\"a link\"}"))
        XCTAssertNil(NRSImportLink.resolve("legado://import/httpTTS"))
    }

    func testIreadnoteAzureArrayParamsBecomeBodyTemplate() throws {
        let json = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"az1",
         "_TTSName":"Azure 示例","ttsConfigGroup":"☁️ Azure",
         "ttsHandles":[{"processType":1,"forGetMethod":0,
           "parser":{"playData":"ResponseData"},
           "url":"https://eastasia.tts.speech.microsoft.com/cognitiveservices/v1",
           "params":{"text":["@dyn:rule",
             "<speak><voice name=\"%@voiceName&\">%@content&</voice></speak>"]},
           "httpConfigs":{"customFormatParams":"params[text]",
             "headers":{"Content-Type":"application/ssml+xml",
                        "ocp-apim-subscription-key":"fake-key"}}}],
         "voiceList":[{"name":"zh-CN-XiaoxiaoNeural","display":"晓晓"}]}
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        XCTAssertFalse(config.handles[0].isGET)
        XCTAssertNotNil(config.handles[0].bodyTemplate)
        XCTAssertTrue(config.handles[0].params.isEmpty)
        let request = try NRSExecutor.makeRequest(
            handle: config.handles[0], step: 1, text: "你好<世界>",
            variables: ["voiceName": "zh-CN-XiaoxiaoNeural"],
            globalHeaders: config.headers)
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("zh-CN-XiaoxiaoNeural"))
        XCTAssertTrue(body.contains("你好&lt;世界&gt;"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"),
                       "application/ssml+xml")
    }

    func testLegadoReadAloudGET() throws {
        let json = #"""
        [{"name":"☁️ Read Aloud zh-CN-XiaoxiaoNeural",
          "url":"https://ra.example.com/api/synthesis?voiceName=zh-CN-XiaoxiaoNeural&token=fake&rate={{speakSpeed/10}}&text={{encodeURIComponent(speakText)}}",
          "id":123}]
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        XCTAssertEqual(config.id, "legado-123")
        XCTAssertTrue(config.handles[0].isGET)
        XCTAssertEqual(config.handles[0].url,
                       "https://ra.example.com/api/synthesis")
        XCTAssertEqual(config.handles[0].params["text"],
                       .string("{{text}}"))
        // D-64：speakSpeed 保留 token 执行时换算倍率，
        // 不转 {{rate}}（会把倍率发成带符号百分比）
        XCTAssertEqual(config.handles[0].params["rate"],
                       .string("{{speakSpeed/10}}"))
        XCTAssertEqual(config.handles[0].params["voiceName"],
                       .string("zh-CN-XiaoxiaoNeural"))
    }

    func testLegadoAzurePOST() throws {
        let json = #"""
        [{"name":"晓晓","id":456,"header":"{\"Ocp-Apim-Subscription-Key\":\"fake\"}",
          "url":"https://eastasia.tts.speech.microsoft.com/cognitiveservices/v1,{\"method\":\"POST\",\"body\":\"<speak><voice name=\\\"zh-CN-XiaoxiaoNeural\\\"><prosody rate=\\\"{{speakSpeed/10}}\\\">{{speakText}}</prosody></voice></speak>\",\"headers\":{\"Content-Type\":\"application/ssml+xml\"}}"}]
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        XCTAssertFalse(config.handles[0].isGET)
        XCTAssertEqual(config.handles[0].url,
                       "https://eastasia.tts.speech.microsoft.com/cognitiveservices/v1")
        let request = try NRSExecutor.makeRequest(
            handle: config.handles[0], step: 1, text: "测试",
            variables: ["rate": "+50%"], globalHeaders: [:])
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("rate=\"1.50\""))
        XCTAssertTrue(body.contains("测试"))
    }
}
