import XCTest
@testable import NovelReader

/// D-43：爱阅记 .nrs 听书配置解析与执行（构造样本，schema 见 NRSConfig）
final class Wave8NRSTests: XCTestCase {

    /// ms-ra-forwarder 形态的 GET 配置：text=%@、playData=ResponseData
    private let getConfigJSON = #"""
    {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"cfg-get","_TTSName":"晓晓在线",
     "loginUrl":"","httpConfigs":{"headers":{}},
     "ttsHandles":[{"forGetMethod":1,"processType":0,
       "url":"https://tts.example.com/api/aiyue",
       "params":{"text":"%@","voiceName":"zh-CN-XiaoxiaoNeural"},
       "parser":{"playData":"ResponseData"},
       "httpConfigs":{"useCookies":1,"headers":{"authorization":"Bearer tok"}}}]}
    """#

    func testParseSingleGETConfig() throws {
        let configs = try NRSConfigParser.parse(
            data: Data(getConfigJSON.utf8), sourceFileName: "晓晓.nrs")
        XCTAssertEqual(configs.count, 1)
        let config = configs[0]
        XCTAssertEqual(config.id, "cfg-get")
        XCTAssertEqual(config.name, "晓晓在线")
        XCTAssertEqual(config.sourceFileName, "晓晓.nrs")
        XCTAssertEqual(config.handles.count, 1)
        XCTAssertTrue(config.handles[0].isGET)
        XCTAssertEqual(config.handles[0].params["text"], .string("%@"))
        XCTAssertEqual(config.handles[0].headers["authorization"], "Bearer tok")
        XCTAssertEqual(config.handles[0].useCookies, true)
    }

    func testMakeGETRequestSubstitutesAndEncodes() throws {
        let config = try NRSConfigParser.parse(data: Data(getConfigJSON.utf8))[0]
        let request = try NRSExecutor.makeRequest(
            handle: config.handles[0], step: 1, text: "雾桥 & 夜话",
            variables: [:], globalHeaders: config.headers)
        XCTAssertEqual(request.httpMethod, "GET")
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(url.hasPrefix("https://tts.example.com/api/aiyue?"), url)
        XCTAssertTrue(url.contains("voiceName=zh-CN-XiaoxiaoNeural"), url)
        // & 被编码，不拆成第二个参数
        XCTAssertFalse(url.contains("text=雾桥 &"), url)
        XCTAssertEqual(request.value(forHTTPHeaderField: "authorization"),
                       "Bearer tok")
    }

    func testMakePOSTFormRequest() throws {
        let json = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSName":"表单源",
         "ttsHandles":[{"forGetMethod":0,"url":"https://tts.example.com/speak",
           "params":{"text":"%@","speed":1.5,"vip":true},
           "parser":{"playData":"ResponseData"},"httpConfigs":{"headers":{}}}]}
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        XCTAssertFalse(config.handles[0].isGET)
        // 数字/布尔 params 保真，不全变字符串
        XCTAssertEqual(config.handles[0].params["speed"], .number(1.5))
        XCTAssertEqual(config.handles[0].params["vip"], .bool(true))
        let request = try NRSExecutor.makeRequest(
            handle: config.handles[0], step: 1, text: "你好 世界",
            variables: [:], globalHeaders: [:])
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"),
                       "application/x-www-form-urlencoded")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("speed=1.5"), body)
        XCTAssertTrue(body.contains("vip=true"), body)
        XCTAssertFalse(body.contains("你好 世界"), body) // 已百分号编码
    }

    func testMakePOSTJSONRequest() throws {
        let json = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSName":"JSON源",
         "ttsHandles":[{"forGetMethod":0,"url":"https://tts.example.com/v1",
           "params":{"text":"%@","rate":2},
           "parser":{"playData":"data.audio"},
           "httpConfigs":{"headers":{"Content-Type":"application/json"}}}]}
        """#
        let config = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        let request = try NRSExecutor.makeRequest(
            handle: config.handles[0], step: 1, text: "雾桥夜话",
            variables: [:], globalHeaders: [:])
        let body = try XCTUnwrap(request.httpBody)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["text"] as? String, "雾桥夜话")
        XCTAssertEqual((object["rate"] as? NSNumber)?.intValue, 2)
    }

    func testExtractPlayDataJSONPathBase64AndURL() throws {
        let audio = Data([0xFF, 0xFB, 0x90, 0x00])
        let body = try JSONSerialization.data(withJSONObject: [
            "data": ["audio": audio.base64EncodedString(),
                     "list": [["url": "https://cdn.example.com/a.mp3"]]],
        ])
        guard case .audio(let extracted) = try NRSExecutor.extractPlayData(
            body: body, rule: "data.audio", step: 1) else {
            return XCTFail("应提取 base64 音频")
        }
        XCTAssertEqual(extracted, audio)
        guard case .url(let url) = try NRSExecutor.extractPlayData(
            body: body, rule: "$.data.list[0].url", step: 1) else {
            return XCTFail("应提取音频链接")
        }
        XCTAssertEqual(url.absoluteString, "https://cdn.example.com/a.mp3")
    }

    func testExtractPlayDataResponseDataAndJSONErrorBody() throws {
        let mp3 = Data([0xFF, 0xFB, 0x90, 0x00, 0x01])
        guard case .audio(let data) = try NRSExecutor.extractPlayData(
            body: mp3, rule: "ResponseData", step: 1) else {
            return XCTFail("ResponseData 应直返响应体")
        }
        XCTAssertEqual(data, mp3)
        // 200 返回 JSON 错误体冒充音频：明确报错
        XCTAssertThrowsError(try NRSExecutor.extractPlayData(
            body: Data(#"{"error":"unauthorized"}"#.utf8),
            rule: "ResponseData", step: 2)) { error in
            XCTAssertTrue(error.localizedDescription.contains("不是音频"),
                          error.localizedDescription)
        }
        // 不支持的解析规则明确报错
        XCTAssertThrowsError(try NRSExecutor.extractPlayData(
            body: mp3, rule: "//audio/@src", step: 1)) { error in
            XCTAssertTrue(error.localizedDescription.contains("暂不支持"),
                          error.localizedDescription)
        }
    }

    func testParseArrayAndWrapper() throws {
        let secondJSON = getConfigJSON.replacingOccurrences(
            of: "cfg-get", with: "cfg-2")
        let arrayJSON = "[\(getConfigJSON),\(secondJSON)]"
        let fromArray = try NRSConfigParser.parse(data: Data(arrayJSON.utf8))
        XCTAssertEqual(fromArray.map(\.id), ["cfg-get", "cfg-2"])

        let wrapperJSON = #"{"configs":[\#(getConfigJSON)]}"#
        let fromWrapper = try NRSConfigParser.parse(data: Data(wrapperJSON.utf8))
        XCTAssertEqual(fromWrapper.map(\.id), ["cfg-get"])
    }

    func testParseBadFilesReportField() {
        // zip 包装：明确说包装格式需样本
        XCTAssertThrowsError(try NRSConfigParser.parse(
            data: Data([0x50, 0x4B, 0x03, 0x04, 0x00]))) { error in
            XCTAssertTrue(error.localizedDescription.contains("zip"),
                          error.localizedDescription)
        }
        // _ClassName 不对
        XCTAssertThrowsError(try NRSConfigParser.parse(data: Data(
            #"{"_ClassName":"Other","ttsHandles":[]}"#.utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("_ClassName"),
                          error.localizedDescription)
        }
        // 缺 ttsHandles
        XCTAssertThrowsError(try NRSConfigParser.parse(data: Data(
            #"{"_ClassName":"JxdAdvCustomTTS","_TTSName":"x"}"#.utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("ttsHandles"),
                          error.localizedDescription)
        }
        // handle 缺 url
        XCTAssertThrowsError(try NRSConfigParser.parse(data: Data(
            #"{"_ClassName":"JxdAdvCustomTTS","ttsHandles":[{"forGetMethod":1}]}"#.utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("url"),
                          error.localizedDescription)
        }
        // 不是 JSON
        XCTAssertThrowsError(try NRSConfigParser.parse(
            data: Data("hello".utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("样本"),
                          error.localizedDescription)
        }
    }

    func testVariableSubstitutionForMultiStep() {
        let variables = ["token": "abc123", "audioUrl": "https://x/y.mp3"]
        XCTAssertEqual(
            NRSExecutor.substitute("Bearer {token}", text: "句", variables: variables),
            "Bearer abc123")
        XCTAssertEqual(
            NRSExecutor.substitute("$token", text: "句", variables: variables),
            "abc123")
        XCTAssertEqual(
            NRSExecutor.substitute("audioUrl", text: "句", variables: variables),
            "https://x/y.mp3")
        XCTAssertEqual(
            NRSExecutor.substitute("读：%@", text: "雾桥", variables: variables),
            "读：雾桥")
    }

    func testUnsupportedProcessTypeErrors() throws {
        let handle = NRSHandle(isGET: true, processType: 7,
                               url: "https://tts.example.com/",
                               params: [:], parser: [:], headers: [:],
                               useCookies: nil)
        XCTAssertThrowsError(try NRSExecutor.makeRequest(
            handle: handle, step: 3, text: "句", variables: [:],
            globalHeaders: [:])) { error in
            XCTAssertTrue(error.localizedDescription.contains("processType=7"),
                          error.localizedDescription)
        }
    }

    func testEngineSelectionOldJSONAndCacheKeySeparation() throws {
        // 旧 settings JSON 无 engine 字段默认 Azure
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data(#"{"region":"eastasia"}"#.utf8))
        XCTAssertEqual(old.engine, .azure)
        XCTAssertNil(old.nrsConfigID)

        var settings = TTSSettings()
        settings.engine = .nrs
        settings.nrsConfigID = "cfg-get"
        let roundTrip = try JSONDecoder().decode(
            TTSSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(roundTrip.engine, .nrs)
        XCTAssertEqual(roundTrip.nrsConfigID, "cfg-get")
        // 恢复默认保留引擎选择
        settings.resetToDefaultsKeepingVoice()
        XCTAssertEqual(settings.engine, .nrs)

        // 缓存键含引擎指纹：同句不同引擎/配置不串音
        var azureSettings = TTSSettings()
        azureSettings.voice = "v"
        var nrsSettings = azureSettings
        nrsSettings.engine = .nrs
        let azureKey = TTSAudioCache.key(
            text: "雾桥。", settings: azureSettings,
            engineFingerprint: "azure:eastasia")
        let nrsKey = TTSAudioCache.key(
            text: "雾桥。", settings: nrsSettings,
            engineFingerprint: "nrs:abc")
        XCTAssertNotEqual(azureKey, nrsKey)
    }

    func testConfigFingerprintChangesWithContent() throws {
        let a = try NRSConfigParser.parse(data: Data(getConfigJSON.utf8))[0]
        var b = a
        b.handles[0].params["voiceName"] = .string("zh-CN-YunxiNeural")
        XCTAssertNotEqual(a.fingerprint, b.fingerprint)
        // Codable 往返不丢字段（沙盒持久化）：落盘统一自有
        // 格式（D-62），%@ 转 {{text}} 是既定规格，往返后
        // 期望转换后形态、其余字段全等；指纹归一占位语法，
        // 往返前后相同（重启不换缓存键）
        let restored = try JSONDecoder().decode(
            NRSConfig.self, from: JSONEncoder().encode(a))
        var expected = a
        expected.handles[0].params["text"] = .string("{{text}}")
        XCTAssertEqual(restored, expected)
        XCTAssertEqual(restored.fingerprint, a.fingerprint)
    }
}
