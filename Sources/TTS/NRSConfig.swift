import CryptoKit
import Foundation

/// 爱阅记听书配置 .nrs 兼容（D-43）。
/// schema（JxdAdvCustomTTS，公开生成器 yy4382/ms-ra-forwarder /
/// tts-importer 核实）：顶层 {_ClassName, _TTSConfigID, _TTSName,
/// loginUrl, httpConfigs:{headers}, ttsHandles:[...]}；每 handle
/// {forGetMethod:1=GET/0=POST, processType, url, params:{text:"%@"},
/// parser:{playData:"ResponseData"}, httpConfigs:{useCookies, headers}}。
/// 文本占位符 %@；多步时前步 parser 提取字段供后步参数引用。
/// 解析层做 JSON 直读 + 数组 + 顶层包装键探测；zip 容器
/// （.itts）由 ITTSArchive 先取包内 configs.json 再进来（D-44）。

/// params 值保真：字符串/数字/布尔（POST JSON 体时不全变字符串）
enum NRSValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)

    // 裸值编解码（"text":"{{text}}" / "speed":1.5 / "vip":true），
    // 与自有格式手写 JSON、旧版落盘 params 的形态一致。合成
    // Codable 会编成 {"string":{"_0":…}} 字典，裸字符串解码
    // typeMismatch（旧落盘/混合数组自有项全挂，run 26 定案）；
    // 已落盘的字典形态仍兼容解码，不丢已存配置。
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            let legacy = try container.decode(LegacyForm.self)
            if let value = legacy.string {
                self = .string(value._0)
            } else if let value = legacy.number {
                self = .number(value._0)
            } else if let value = legacy.bool {
                self = .bool(value._0)
            } else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "params 值不是字符串/数字/布尔")
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        }
    }

    /// 合成 Codable 时期的落盘形态 {"string":{"_0":…}} 等
    private struct LegacyBox<T: Decodable>: Decodable { var _0: T }
    private struct LegacyForm: Decodable {
        var string: LegacyBox<String>?
        var number: LegacyBox<Double>?
        var bool: LegacyBox<Bool>?
    }

    var stringValue: String {
        switch self {
        case .string(let s): return s
        case .number(let n):
            return n == n.rounded() && abs(n) < 1e15
                ? String(Int64(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        }
    }

    var jsonObject: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        }
    }

    init?(jsonObject value: Any) {
        // NSNumber 先判：JSONSerialization 的布尔是 NSNumber 子类
        // （objCType "c"），且 NSNumber(1) 也能桥接成 Bool，不能先判 Bool
        if let n = value as? NSNumber {
            self = String(cString: n.objCType) == "c"
                ? .bool(n.boolValue) : .number(n.doubleValue)
        } else if let s = value as? String {
            self = .string(s)
        } else if let b = value as? Bool {
            self = .bool(b)
        } else {
            return nil
        }
    }
}

struct NRSHandle: Codable, Equatable {
    var isGET: Bool
    var processType: Int?
    var url: String
    var params: [String: NRSValue]
    /// 字段名 -> 解析规则（playData 为音频字段，其余供后步引用）
    var parser: [String: String]
    var headers: [String: String]
    var useCookies: Bool?
    /// 原始请求体模板（SSML 等，D-63）：爱阅记 customFormatParams
    /// 与阅读 body 转换而来；非空时 POST 体用它不走 params 编码
    var bodyTemplate: String? = nil
}

/// 配置自带音色表一项（voiceList）：name 是发给服务端的
/// 音色标识，display 是展示名（缺省同 name）。
struct NRSVoice: Codable, Equatable, Identifiable {
    var name: String
    var display: String
    var id: String { name }
}

struct NRSConfig: Codable, Equatable, Identifiable {
    var id: String            // _TTSConfigID，缺失时按名称+首步 URL 哈希
    var name: String          // _TTSName
    var loginUrl: String?
    var headers: [String: String]  // 顶层 httpConfigs.headers
    var handles: [NRSHandle]
    var sourceFileName: String?    // 导入来源文件名（展示用）
    /// ttsConfigGroup 分组名（展示用，可空）
    var group: String?
    /// voiceList 音色表（可空）；params 里 "@json:voiceName"
    /// 占位替换为用户在该配置下选的音色，默认第一个
    var voiceList: [NRSVoice] = []

    init(id: String, name: String, loginUrl: String?,
         headers: [String: String], handles: [NRSHandle],
         sourceFileName: String?, group: String? = nil,
         voiceList: [NRSVoice] = []) {
        self.id = id; self.name = name; self.loginUrl = loginUrl
        self.headers = headers; self.handles = handles
        self.sourceFileName = sourceFileName
        self.group = group; self.voiceList = voiceList
    }

    // 自有格式（D-62）：内部存储与导出统一 NovelReader 格式
    // {format:"NovelReaderTTS", version:1, id, name, group,
    //  loginUrl, headers, voices:[{name,display}],
    //  steps:[{method,url,params,headers,response,processType,
    //          useCookies}], source}
    // 占位 {{text}}/{{voice}}/{{rate}}/{{pitch}}/{{volume}}。
    // 解码兼容旧版落盘格式（handles/voiceList 键）不丢配置；
    // 爱阅记 JxdAdvCustomTTS 由解析器转换进来（见 parser）。
    private enum CodingKeys: String, CodingKey {
        case format, version, id, name, group, loginUrl, headers
        case voices, steps, source
        // 旧版落盘键（仅解码）
        case handles, voiceList, sourceFileName
    }
    private struct StepDTO: Codable {
        var method: String
        var url: String
        var params: [String: NRSValue]
        var headers: [String: String]
        var response: [String: String]
        var processType: Int?
        var useCookies: Bool?
        var body: String?
        // 手写自有格式可省略 params/headers/response/method（审计 D-64）
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            method = try c.decodeIfPresent(String.self, forKey: .method) ?? "GET"
            url = try c.decode(String.self, forKey: .url)
            params = try c.decodeIfPresent([String: NRSValue].self, forKey: .params) ?? [:]
            headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
            response = try c.decodeIfPresent([String: String].self, forKey: .response) ?? [:]
            processType = try c.decodeIfPresent(Int.self, forKey: .processType)
            useCookies = try c.decodeIfPresent(Bool.self, forKey: .useCookies)
            body = try c.decodeIfPresent(String.self, forKey: .body)
        }
        init(method: String, url: String, params: [String: NRSValue],
             headers: [String: String], response: [String: String],
             processType: Int?, useCookies: Bool?, body: String?) {
            self.method = method; self.url = url; self.params = params
            self.headers = headers; self.response = response
            self.processType = processType; self.useCookies = useCookies
            self.body = body
        }
        private enum CodingKeys: String, CodingKey {
            case method, url, params, headers, response
            case processType, useCookies, body
        }
    }
    /// 占位转自有语法（导出/存储表达）：%@ 与 @json: 映射
    static func ownPlaceholderSyntax(_ value: String) -> String {
        var result = value
            .replacingOccurrences(of: "%@content&", with: "{{text}}")
            .replacingOccurrences(of: "%@voiceName&", with: "{{voice}}")
            .replacingOccurrences(of: "{{speakText}}", with: "{{text}}")
            .replacingOccurrences(of: "%@", with: "{{text}}")
        for (key, own) in [("voiceName", "voice"), ("rate", "rate"),
                           ("pitch", "pitch"), ("volume", "volume")] {
            result = result.replacingOccurrences(
                of: "@json:\(key)", with: "{{\(own)}}")
        }
        return result
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let version = try c.decodeIfPresent(Int.self, forKey: .version),
           version > 1 {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: c,
                debugDescription: "自有格式 version=\(version) 高于本应用支持的 1，请升级应用")
        }
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        loginUrl = try c.decodeIfPresent(String.self, forKey: .loginUrl)
        headers = try c.decodeIfPresent([String: String].self,
                                        forKey: .headers) ?? [:]
        sourceFileName = try c.decodeIfPresent(String.self, forKey: .source)
            ?? c.decodeIfPresent(String.self, forKey: .sourceFileName)
        if let steps = try c.decodeIfPresent([StepDTO].self,
                                             forKey: .steps) {
            handles = steps.map {
                NRSHandle(isGET: $0.method.uppercased() != "POST",
                          processType: $0.processType, url: $0.url,
                          params: $0.params, parser: $0.response,
                          headers: $0.headers, useCookies: $0.useCookies,
                          bodyTemplate: $0.body)
            }
            voiceList = try c.decodeIfPresent([NRSVoice].self,
                                              forKey: .voices) ?? []
        } else {
            handles = try c.decode([NRSHandle].self, forKey: .handles)
            voiceList = try c.decodeIfPresent([NRSVoice].self,
                                              forKey: .voiceList) ?? []
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode("NovelReaderTTS", forKey: .format)
        try c.encode(1, forKey: .version)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(group, forKey: .group)
        try c.encodeIfPresent(loginUrl, forKey: .loginUrl)
        try c.encode(headers.mapValues(Self.ownPlaceholderSyntax),
                     forKey: .headers)
        try c.encode(voiceList, forKey: .voices)
        try c.encode(handles.map { handle in
            StepDTO(
                method: handle.isGET ? "GET" : "POST",
                url: Self.ownPlaceholderSyntax(handle.url),
                params: handle.params.mapValues { value in
                    if case .string(let text) = value {
                        return .string(Self.ownPlaceholderSyntax(text))
                    }
                    return value
                },
                headers: handle.headers
                    .mapValues(Self.ownPlaceholderSyntax),
                response: handle.parser,
                processType: handle.processType,
                useCookies: handle.useCookies,
                body: handle.bodyTemplate.map(Self.ownPlaceholderSyntax))
        }, forKey: .steps)
        try c.encodeIfPresent(sourceFileName, forKey: .source)
    }

    /// 导出自有格式 JSON（可再导入本应用；含配置凭据时
    /// 导出文件即含凭据，UI 导出前明示）。
    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// 本配置实际吃哪些 App 听书设置（通用占位口径）：
    /// params/url/headers 里出现 @json:<key>、{{<own>}} 占位，
    /// 或 rate/pitch/volume/voiceName 参数为空串（爱阅记语义：
    /// 空=用 App 设置填充）。固定非空值不吃 App 设置。
    /// 缓存指纹只带用到的设置，改无关滑杆不误清缓存。
    var appSettingKeysUsed: Set<String> {
        let ownToKey = ["voice": "voiceName", "rate": "rate",
                        "pitch": "pitch", "volume": "volume"]
        var used = Set<String>()
        func scan(_ value: String) {
            for (own, key) in ownToKey {
                if value.contains("@json:\(key)")
                    || value.contains("{{\(own)}}") {
                    used.insert(key)
                }
            }
        }
        for handle in handles {
            scan(handle.url)
            if let body = handle.bodyTemplate {
                scan(body)
                if body.contains("speakSpeed") { used.insert("rate") }
                if body.contains("%@voiceName&") { used.insert("voiceName") }
            }
            for value in handle.headers.values { scan(value) }
            for (key, value) in handle.params {
                if case .string(let text) = value {
                    scan(text)
                    if text.contains("speakSpeed") { used.insert("rate") }
                    if text.isEmpty, ownToKey.values.contains(key) {
                        used.insert(key)
                    }
                }
            }
        }
        for value in headers.values { scan(value) }
        return used
    }

    func effectiveVoiceName(selected: String?) -> String? {
        if let selected, voiceList.contains(where: { $0.name == selected }) {
            return selected
        }
        return voiceList.first?.name
    }

    /// 配置指纹：进音频缓存键，配置内容变了不串旧音。
    /// 第十三波 D-52 收窄：只含真正参与合成请求的字段
    /// （登录地址/顶层请求头/各步 handle），id/名称/来源
    /// 文件名只是标识与展示，改名不换键、不失效缓存。
    var fingerprint: String {
        struct AudioRelevant: Encodable {
            var loginUrl: String?
            var headers: [String: String]
            var handles: [NRSHandle]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // 占位先归一自有语法再哈希：导入时 %@/@json: 与落盘
        // 再读回的 {{text}}/{{voice}} 语义相同，指纹须相同，
        // 否则重启一次缓存键全换、旧音全失效
        let normalizedHandles = handles.map { handle in
            var copy = handle
            copy.url = Self.ownPlaceholderSyntax(handle.url)
            copy.params = handle.params.mapValues { value in
                if case .string(let text) = value {
                    return .string(Self.ownPlaceholderSyntax(text))
                }
                return value
            }
            copy.headers = handle.headers
                .mapValues(Self.ownPlaceholderSyntax)
            copy.bodyTemplate = handle.bodyTemplate
                .map(Self.ownPlaceholderSyntax)
            return copy
        }
        let data = (try? encoder.encode(AudioRelevant(
            loginUrl: loginUrl,
            headers: headers.mapValues(Self.ownPlaceholderSyntax),
            handles: normalizedHandles))) ?? Data()
        return "nrs:" + SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }
}

enum NRSParseError: LocalizedError, Equatable {
    case notJSON(String)
    case wrongClassName(String)
    case missingField(String)
    case invalidField(String)

    var errorDescription: String? {
        switch self {
        case .notJSON(let detail):
            return "不是可识别的听书配置：\(detail)。若这是爱阅记导出的 .nrs 包装格式，请把样本文件发来再补兼容。"
        case .wrongClassName(let name):
            return "_ClassName 是「\(name)」，不是爱阅记听书配置（JxdAdvCustomTTS）"
        case .missingField(let field):
            return "配置缺字段：\(field)"
        case .invalidField(let detail):
            return "配置字段不合法：\(detail)"
        }
    }
}

enum NRSConfigParser {
    /// 解析 .nrs/.json 数据：单对象、数组、顶层包装键均可。
    static func parse(data: Data, sourceFileName: String? = nil) throws -> [NRSConfig] {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) } // BOM
        if bytes.starts(with: [0x50, 0x4B]) { // PK zip
            throw NRSParseError.notJSON("文件是 zip 包装（PK 头），内部结构未知")
        }
        if bytes.starts(with: Array("bplist".utf8)) {
            throw NRSParseError.notJSON("文件是二进制 plist 包装，内部结构未知")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: bytes)
        } catch {
            throw NRSParseError.notJSON("JSON 解析失败（\(error.localizedDescription)）")
        }
        // 混合数组（自有/爱阅记/阅读混排）：逐项递归解析再合并，
        // 不因首项形态误判整批（审计 D-64）；同 ID 重复明确报错
        if let array = object as? [Any], array.count > 1 {
            var merged: [NRSConfig] = []
            for (index, element) in array.enumerated() {
                guard element is [String: Any] else {
                    throw NRSParseError.invalidField(
                        "数组第 \(index + 1) 项不是配置对象")
                }
                let elementData = try JSONSerialization.data(
                    withJSONObject: element)
                merged += try parse(data: elementData,
                                    sourceFileName: sourceFileName)
            }
            var seen = Set<String>()
            for config in merged where !seen.insert(config.id).inserted {
                throw NRSParseError.invalidField(
                    "同一文件内配置 ID 重复：\(config.id)（「\(config.name)」），已中止导入防静默覆盖")
            }
            return merged
        }
        // 自有格式（导出再导入）：顶层 format 标记或数组首项标记
        let isOwnFormat: Bool = {
            if let dict = object as? [String: Any] {
                return dict["format"] as? String == "NovelReaderTTS"
            }
            if let array = object as? [Any],
               let first = array.first as? [String: Any] {
                return first["format"] as? String == "NovelReaderTTS"
            }
            return false
        }()
        if isOwnFormat {
            let configs: [NRSConfig]
            do {
                if object is [Any] {
                    configs = try JSONDecoder().decode(
                        [NRSConfig].self, from: bytes)
                } else {
                    configs = [try JSONDecoder().decode(
                        NRSConfig.self, from: bytes)]
                }
            } catch {
                throw NRSParseError.invalidField(
                    "自有格式配置解码失败（\(error.localizedDescription)）")
            }
            for config in configs {
                guard !config.handles.isEmpty,
                      config.handles.allSatisfy({ !$0.url.isEmpty })
                else {
                    throw NRSParseError.missingField(
                        "steps（配置「\(config.name)」无有效请求步）")
                }
            }
            return configs
        }
        // 阅读（legado）格式（D-63，tts.yfi.moe 实测）：{name,url,id}
        // 或其数组，url 可带 ,{method,body,headers} 后缀（Azure）
        if let legado = try parseLegadoConfigs(object) { return legado }
        let dicts = try collectConfigDicts(object)
        guard !dicts.isEmpty else {
            throw NRSParseError.missingField("ttsHandles（顶层及包装键里都没找到听书配置）")
        }
        return try dicts.enumerated().map { index, dict in
            try parseConfig(dict, index: index, sourceFileName: sourceFileName)
        }
    }

    /// 顶层收集配置字典：数组逐个；单对象含 ttsHandles 直接用；
    /// 否则探测包装键（configs/list/data/items/ttsConfigs 等）与
    /// 值中嵌套的配置字典（只探一层，探不到报错不猜）。
    private static func collectConfigDicts(_ object: Any) throws -> [[String: Any]] {
        if let array = object as? [Any] {
            return try array.enumerated().map { index, element in
                guard let dict = element as? [String: Any] else {
                    throw NRSParseError.invalidField("数组第 \(index + 1) 项不是配置对象")
                }
                return dict
            }
        }
        guard let dict = object as? [String: Any] else {
            throw NRSParseError.notJSON("顶层不是对象或数组")
        }
        if dict["ttsHandles"] != nil { return [dict] }
        let wrapperKeys = ["configs", "list", "data", "items",
                           "ttsConfigs", "tts", "result"]
        for key in wrapperKeys {
            guard let value = dict[key] else { continue }
            if let array = value as? [Any] {
                let dicts = array.compactMap { $0 as? [String: Any] }
                if dicts.contains(where: { $0["ttsHandles"] != nil }) { return dicts }
            }
            if let nested = value as? [String: Any], nested["ttsHandles"] != nil {
                return [nested]
            }
        }
        let nested = dict.values.compactMap { $0 as? [String: Any] }
            .filter { $0["ttsHandles"] != nil }
        if !nested.isEmpty { return nested }
        return [dict] // 交给 parseConfig 报缺哪个字段
    }

    private static func parseConfig(_ dict: [String: Any], index: Int,
                                    sourceFileName: String?) throws -> NRSConfig {
        if let className = dict["_ClassName"] as? String,
           className != "JxdAdvCustomTTS" {
            throw NRSParseError.wrongClassName(className)
        }
        guard let rawHandles = dict["ttsHandles"] as? [Any], !rawHandles.isEmpty else {
            throw NRSParseError.missingField("ttsHandles（第 \(index + 1) 个配置）")
        }
        var handles = try rawHandles.enumerated().map { handleIndex, raw in
            try parseHandle(raw, configIndex: index, handleIndex: handleIndex)
        }
        // 顶层 httpConfigs.useCookies 作各步缺省（审计 D-64 防丢字段）
        if let topCookies = ((dict["httpConfigs"] as? [String: Any])?["useCookies"] as? NSNumber)?.boolValue {
            for i in handles.indices where handles[i].useCookies == nil {
                handles[i].useCookies = topCookies
            }
        }
        let name = (dict["_TTSName"] as? String)
            ?? (dict["name"] as? String)
            ?? sourceFileName.map { ($0 as NSString).deletingPathExtension }
            ?? "听书配置 \(index + 1)"
        let id = (dict["_TTSConfigID"] as? String)
            ?? (dict["_TTSConfigID"] as? NSNumber).map { $0.stringValue }
            ?? "nrs-" + SHA256.hash(data: Data("\(name)|\(handles[0].url)".utf8))
                .prefix(8).map { String(format: "%02x", $0) }.joined()
        return NRSConfig(
            id: id, name: name,
            loginUrl: dict["loginUrl"] as? String,
            headers: stringDict((dict["httpConfigs"] as? [String: Any])?["headers"]),
            handles: handles, sourceFileName: sourceFileName,
            group: (dict["ttsConfigGroup"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 },
            voiceList: parseVoiceList(dict["voiceList"]))
    }

    private static func parseHandle(_ raw: Any, configIndex: Int,
                                    handleIndex: Int) throws -> NRSHandle {
        let whereabouts = "第 \(configIndex + 1) 个配置第 \(handleIndex + 1) 步"
        guard let dict = raw as? [String: Any] else {
            throw NRSParseError.invalidField("\(whereabouts) ttsHandles 项不是对象")
        }
        guard let url = dict["url"] as? String, !url.isEmpty else {
            throw NRSParseError.missingField("\(whereabouts) url")
        }
        // forGetMethod: 1=GET / 0=POST，容忍布尔与字符串写法
        let isGET: Bool
        switch dict["forGetMethod"] {
        case let n as NSNumber: isGET = n.intValue != 0
        case let s as String: isGET = s == "1" || s.lowercased() == "true" || s.uppercased() == "GET"
        case nil: isGET = true
        default:
            throw NRSParseError.invalidField("\(whereabouts) forGetMethod 不是 0/1")
        }
        var params: [String: NRSValue] = [:]
        var bodyTemplate: String?
        let customFormat = (dict["httpConfigs"] as? [String: Any])?["customFormatParams"] as? String
        if let rawParams = dict["params"] as? [String: Any] {
            for (key, value) in rawParams {
                if let array = value as? [Any] {
                    // 爱阅记 Azure 形态（tts.yfi.moe 实测）：
                    // params.text=["@dyn:正则规则", SSML模板]，
                    // customFormatParams=params[text] 表示整段
                    // 作为原始请求体。@dyn 规则无法执行，取模板
                    // 作 bodyTemplate，文本 XML 转义（见执行器）。
                    // 审计 D-64：只有 customFormatParams 指向的
                    // 键（或无声明时的 text）才作请求体，其余
                    // 数组参数明确报错不静默吞/覆盖。
                    let isBodyKey = customFormat.map {
                        $0 == "params[\(key)]" || $0 == key
                    } ?? (key == "text")
                    guard isBodyKey else {
                        throw NRSParseError.invalidField(
                            "\(whereabouts) params.\(key) 是数组且未被 customFormatParams 声明为请求体，暂不支持")
                    }
                    guard bodyTemplate == nil else {
                        throw NRSParseError.invalidField(
                            "\(whereabouts) 有多个数组请求体参数，暂不支持")
                    }
                    guard let template = array.last as? String else {
                        throw NRSParseError.invalidField(
                            "\(whereabouts) params.\(key) 数组末项不是模板字符串")
                    }
                    bodyTemplate = template
                    continue
                }
                guard let parsed = NRSValue(jsonObject: value) else {
                    throw NRSParseError.invalidField(
                        "\(whereabouts) params.\(key) 不是字符串/数字/布尔")
                }
                params[key] = parsed
            }
        }
        let httpConfigs = dict["httpConfigs"] as? [String: Any]
        return NRSHandle(
            isGET: isGET,
            processType: (dict["processType"] as? NSNumber)?.intValue
                ?? (dict["processType"] as? String).flatMap(Int.init),
            url: url, params: params,
            parser: stringDict(dict["parser"]),
            headers: stringDict(httpConfigs?["headers"]),
            useCookies: (httpConfigs?["useCookies"] as? NSNumber)?.boolValue,
            bodyTemplate: bodyTemplate)
    }

    /// voiceList：[{name, display}]，容忍纯字符串项与
    /// display 缺失；name 空/重复项丢弃，顺序保留。
    private static func parseVoiceList(_ raw: Any?) -> [NRSVoice] {
        guard let array = raw as? [Any] else { return [] }
        var seen = Set<String>()
        var voices: [NRSVoice] = []
        for item in array {
            let name: String?
            var display: String?
            if let dict = item as? [String: Any] {
                name = dict["name"] as? String
                display = dict["display"] as? String
            } else {
                name = item as? String
            }
            guard let name, !name.isEmpty, seen.insert(name).inserted
            else { continue }
            voices.append(NRSVoice(
                name: name,
                display: (display?.isEmpty == false) ? display! : name))
        }
        return voices
    }


    /// 阅读（legado）听书配置转自有模型（D-63）：单对象/数组，
    /// {name,url,id?,header?(JSON字符串)}；url 两种形态：
    /// 1) GET 合成地址，query 含 {{encodeURIComponent(speakText)}}
    ///    /{{String(speakText).replace…}} 文本模板与
    ///    {{speakSpeed/10}} 语速模板（Read Aloud）；
    /// 2) 地址后跟 ,{method:"POST",body:SSML,headers:{…}}
    ///    （Azure，body 含 {{speakText}}）。
    /// 非阅读形态返回 nil 交回爱阅记解析。
    static func parseLegadoConfigs(_ object: Any) throws -> [NRSConfig]? {
        let dicts: [[String: Any]]
        if let dict = object as? [String: Any] { dicts = [dict] }
        else if let array = object as? [Any] {
            dicts = array.compactMap { $0 as? [String: Any] }
            guard dicts.count == array.count, !dicts.isEmpty else { return nil }
        } else { return nil }
        guard dicts.allSatisfy({ $0["ttsHandles"] == nil
            && $0["name"] is String && $0["url"] is String }) else {
            return nil
        }
        return try dicts.enumerated().map { index, dict in
            let name = dict["name"] as? String ?? "听书配置 \(index + 1)"
            let rawURL = dict["url"] as? String ?? ""
            var headers: [String: String] = [:]
            if let headerJSON = dict["header"] as? String,
               let data = headerJSON.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) {
                headers = stringDict(parsed)
            } else if dict["header"] != nil {
                headers = stringDict(dict["header"])
            }
            // 阅读 contentType 是期望响应类型，落 Accept 头不丢（D-64）
            if let contentType = dict["contentType"] as? String,
               !contentType.isEmpty,
               !headers.keys.contains(where: { $0.lowercased() == "accept" }) {
                headers["Accept"] = contentType
            }
            var isGET = true
            var url = rawURL
            var params: [String: NRSValue] = [:]
            var bodyTemplate: String?
            // url,{"method":…} 后缀：第一个 ",{" 处切分
            if let cut = rawURL.range(of: ",{"),
               let suffixData = String(rawURL[cut.lowerBound...]
                   .dropFirst()).data(using: .utf8),
               let suffix = try? JSONSerialization.jsonObject(
                   with: suffixData) as? [String: Any] {
                url = String(rawURL[..<cut.lowerBound])
                isGET = (suffix["method"] as? String)?.uppercased() != "POST"
                bodyTemplate = suffix["body"] as? String
                for (k, v) in stringDict(suffix["headers"]) {
                    headers[k] = v
                }
            } else if let components = URLComponents(string: rawURL),
                      let query = components.queryItems, !query.isEmpty {
                // GET query 拆 params，模板转自有占位
                var base = components
                base.queryItems = nil
                url = base.url?.absoluteString ?? rawURL
                for item in query {
                    params[item.name] = .string(
                        legadoTemplate(item.value ?? ""))
                }
            }
            let id = (dict["id"] as? NSNumber).map { "legado-\($0.stringValue)" }
                ?? (dict["id"] as? String).flatMap { $0.isEmpty ? nil : "legado-\($0)" }
                ?? "legado-" + SHA256.hash(
                    data: Data("\(name)|\(rawURL)".utf8))
                    .prefix(8).map { String(format: "%02x", $0) }.joined()
            return NRSConfig(
                id: id, name: name, loginUrl: dict["loginUrl"] as? String,
                headers: [:],
                handles: [NRSHandle(
                    isGET: isGET, processType: 1, url: url,
                    params: params, parser: ["playData": "ResponseData"],
                    headers: headers, useCookies: nil,
                    bodyTemplate: bodyTemplate)],
                sourceFileName: "阅读格式导入")
        }
    }

    /// 阅读模板转自有占位：文本两式→{{text}}；
    /// {{speakSpeed/10}} 保留 token 执行时换算倍率。
    static func legadoTemplate(_ value: String) -> String {
        var result = value
        result = result.replacingOccurrences(
            of: #"\{\{encodeURIComponent\(speakText\)\}\}"#,
            with: "{{text}}", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"\{\{String\(speakText\)[^}]*\}\}"#,
            with: "{{text}}", options: .regularExpression)
        result = result.replacingOccurrences(
            of: "{{speakText}}", with: "{{text}}")
        // {{speakSpeed/10}} 保留原 token，执行时换算倍率
        // （审计 D-64：转 {{rate}} 会把倍率 1.0 发成 +0%）
        return result
    }

    private static func stringDict(_ raw: Any?) -> [String: String] {
        guard let dict = raw as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in dict {
            if let parsed = NRSValue(jsonObject: value) {
                result[key] = parsed.stringValue
            }
        }
        return result
    }
}

// MARK: - 执行引擎

enum NRSExecuteError: LocalizedError, Equatable {
    case unsupportedProcessType(Int, step: Int)
    case unsupportedParserRule(String, step: Int)
    case badURL(String, step: Int)
    case httpStatus(Int, step: Int, snippet: String)
    case network(String, step: Int)
    case extractFailed(String, step: Int)
    case emptyAudio(step: Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedProcessType(let type, let step):
            return "听书配置第 \(step) 步 processType=\(type) 暂不支持"
        case .unsupportedParserRule(let rule, let step):
            return "听书配置第 \(step) 步解析规则「\(rule)」暂不支持（只支持 ResponseData 与 JSON 路径）"
        case .badURL(let url, let step):
            return "听书配置第 \(step) 步地址不合法：\(url)"
        case .httpStatus(let code, let step, let snippet):
            return "听书配置第 \(step) 步请求失败 HTTP \(code)\(snippet.isEmpty ? "" : "：\(snippet)")"
        case .network(let detail, let step):
            return "听书配置第 \(step) 步网络失败：\(detail)"
        case .extractFailed(let detail, let step):
            return "听书配置第 \(step) 步取音频失败：\(detail)"
        case .emptyAudio(let step):
            return "听书配置第 \(step) 步返回空音频"
        }
    }

    /// 可重试性（第十一波）：网络/超时/429/5xx/空音频重试；
    /// 配置本身问题（地址/规则/processType/提取）重试无用
    var isRetryable: Bool {
        switch self {
        case .network, .emptyAudio: return true
        case .httpStatus(let code, _, _):
            return SynthesisRetryPolicy.isRetryableHTTP(code)
        case .unsupportedProcessType, .unsupportedParserRule,
             .badURL, .extractFailed:
            return false
        }
    }
}

/// 按 ttsHandles 顺序执行：%@ 替换过滤后句文本，前步 parser 字段
/// 供后步引用（{字段} / $字段 / 整值等于字段名 三种写法都替换）。
enum NRSExecutor {
    /// App 设置占位键（与 parser 字段引用区分：{rate}/$rate/
    /// 整值 "rate" 是固定值字面量，不当字段引用替换，D-64）
    private static let appVariableKeys: Set<String> =
        ["voiceName", "rate", "pitch", "volume"]

    /// 单遍占位替换（审计 D-64）：只扫模板本身，插入的句文本/
    /// 变量值不再被二次扫描——正文含 {{voice}}/@json:rate/
    /// {字段} 字面量不会被误替换。未知 @json: 占位清掉。
    static func substitute(_ value: String, text: String,
                           variables: [String: String]) -> String {
        // 整值等于 parser 字段名（后步引用前步字段）
        if !appVariableKeys.contains(value), let variable = variables[value] {
            return variable
        }
        let ownToKey = ["voice": "voiceName", "rate": "rate",
                        "pitch": "pitch", "volume": "volume"]
        let ratePercent = Double((variables["rate"] ?? "+0%")
            .filter { $0.isNumber || $0 == "-" || $0 == "." }) ?? 0
        let pattern = #"\{\{speakSpeed[^}]*\}\}|\{\{(text|voice|rate|pitch|volume)\}\}|@json:[A-Za-z0-9_]+|%@|\{[A-Za-z0-9_]+\}|\$[A-Za-z0-9_]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let ns = value as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(
            in: value, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(
                with: NSRange(location: cursor,
                              length: match.range.location - cursor))
            let token = ns.substring(with: match.range)
            switch token {
            case "{{text}}", "%@":
                result += text
            case "{{voice}}", "{{rate}}", "{{pitch}}", "{{volume}}":
                let own = String(token.dropFirst(2).dropLast(2))
                result += variables[ownToKey[own] ?? own] ?? ""
            default:
                if token.hasPrefix("{{speakSpeed") {
                    result += String(format: "%.2f", 1 + ratePercent / 100)
                } else if token.hasPrefix("@json:") {
                    result += variables[String(token.dropFirst(6))] ?? ""
                } else if token.hasPrefix("{") {
                    let name = String(token.dropFirst().dropLast())
                    result += appVariableKeys.contains(name)
                        ? token : (variables[name] ?? token)
                } else if token.hasPrefix("$") {
                    let name = String(token.dropFirst())
                    result += appVariableKeys.contains(name)
                        ? token : (variables[name] ?? token)
                } else {
                    result += token
                }
            }
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    /// 构造一步请求（纯函数，单测覆盖 GET/POST form/POST JSON）。
    static func makeRequest(handle: NRSHandle, step: Int, text: String,
                            variables: [String: String],
                            globalHeaders: [String: String]) throws -> URLRequest {
        if let processType = handle.processType, processType != 0, processType != 1 {
            throw NRSExecuteError.unsupportedProcessType(processType, step: step)
        }
        var headers = globalHeaders
        for (key, value) in handle.headers { headers[key] = value }
        headers = headers.mapValues { substitute($0, text: text, variables: variables) }

        // URL 中 %@ 与变量先占位替换再整体校验；占位文本含中文/空格
        // 需百分号编码，故替换时用严格编码后的文本（urlQueryAllowed
        // 会漏 ?/;/+ 等，文本里的 ? 会拆出新 query）
        let encodedText = URLComponents.strictQueryEncode(text)
        // App 设置变量进 URL 同样严格编码（rate 的 +→%2B，
        // 否则服务端解成空格）；parser 字段变量可能是整段
        // 链接，原样保留不编码
        var urlVariables = variables
        for key in appVariableKeys {
            if let value = urlVariables[key] {
                urlVariables[key] =
                    URLComponents.strictQueryEncode(value)
            }
        }
        // 单遍替换（D-64）：编码后文本不被二次扫描
        let urlString = substitute(handle.url, text: encodedText,
                                   variables: urlVariables)
        guard var components = URLComponents(string: urlString),
              components.scheme == "http" || components.scheme == "https",
              components.host != nil else {
            throw NRSExecuteError.badURL(handle.url, step: step)
        }
        // URL 模板自带 query 先取下（已百分号解码），拼接时
        // 严格重编码：模板里的 + 保留字面义不被解成空格，
        // GET/POST 一致
        let templateQuery = components.queryItems ?? []
        if !templateQuery.isEmpty {
            components.setStrictQueryItems(templateQuery)
        }

        let substitutedParams: [(String, NRSValue)] = handle.params
            .sorted { $0.key < $1.key }
            .map { key, value in
                if case .string(let s) = value {
                    // 空串的 rate/pitch/volume/voiceName 按爱阅记
                    // 语义用 App 设置填充；其余空串原样发送不省略
                    if s.isEmpty, let fill = variables[key],
                       ["rate", "pitch", "volume", "voiceName"]
                        .contains(key) {
                        return (key, .string(fill))
                    }
                    return (key, .string(substitute(s, text: text, variables: variables)))
                }
                return (key, value)
            }

        var request: URLRequest
        if handle.isGET {
            // 严格编码拼接：queryItems setter 不编码 +，
            // rate=+10% 会被服务端解成 " 10%"（run 26 定案）
            var query = templateQuery
            query += substitutedParams.map {
                URLQueryItem(name: $0.0, value: $0.1.stringValue)
            }
            if query.isEmpty {
                components.queryItems = nil
            } else {
                components.setStrictQueryItems(query)
            }
            guard let url = components.url else {
                throw NRSExecuteError.badURL(handle.url, step: step)
            }
            request = URLRequest(url: url)
            request.httpMethod = "GET"
        } else {
            guard let url = components.url else {
                throw NRSExecuteError.badURL(handle.url, step: step)
            }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            if let template = handle.bodyTemplate {
                // 原始体模板（SSML）：文本 XML 转义，音色/语速占位替换
                request.httpBody = Data(Self.substituteBody(
                    template, text: text, variables: variables).utf8)
                for (key, value) in headers {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                if request.value(forHTTPHeaderField: "User-Agent") == nil {
                    request.setValue("NovelReader",
                                     forHTTPHeaderField: "User-Agent")
                }
                return request
            }
            let contentType = headers.first {
                $0.key.lowercased() == "content-type"
            }?.value.lowercased() ?? ""
            if contentType.contains("json") {
                let body = Dictionary(uniqueKeysWithValues:
                    substitutedParams.map { ($0.0, $0.1.jsonObject) })
                request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            } else {
                // 默认 form：依 headers 的 Content-Type 判断，无则 form
                if contentType.isEmpty {
                    headers["Content-Type"] = "application/x-www-form-urlencoded"
                }
                request.httpBody = Data(substitutedParams.map {
                    "\(formEncode($0.0))=\(formEncode($0.1.stringValue))"
                }.joined(separator: "&").utf8)
            }
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue("NovelReader", forHTTPHeaderField: "User-Agent")
        }
        return request
    }

    /// 原始体模板替换：%@content&/{{text}}/{{speakText}} 为
    /// XML 转义后句文本，%@voiceName&/{{voice}} 为选定音色，
    /// {{speakSpeed/10}} 语速模板按 App 语速百分比换算倍率。
    static func substituteBody(_ template: String, text: String,
                               variables: [String: String]) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        // 先把爱阅记/阅读专用 token 归一为自有占位，再单遍
        // 替换（D-64：转义后正文不被二次扫描）
        let normalized = template
            .replacingOccurrences(of: "%@content&", with: "{{text}}")
            .replacingOccurrences(of: "{{speakText}}", with: "{{text}}")
            .replacingOccurrences(of: "%@voiceName&", with: "{{voice}}")
        return substitute(normalized, text: escaped, variables: variables)
    }

    private static func formEncode(_ value: String) -> String {
        // 与 query 同一严格口径（旧 alphanumerics 含中文不编码，
        // form 体里中文裸奔靠服务端猜编码）
        URLComponents.strictQueryEncode(value)
    }

    enum PlayData {
        case audio(Data)
        case url(URL)
    }

    /// playData 提取（纯函数）：ResponseData=响应体即音频；
    /// JSON 路径（a.b[0].c / $.a.b）提取字符串，http(s) 链接或 base64。
    static func extractPlayData(body: Data, rule: String,
                                step: Int) throws -> PlayData {
        let trimmed = rule.trimmingCharacters(in: .whitespaces)
        if trimmed == "ResponseData" || trimmed.isEmpty {
            guard !body.isEmpty else { throw NRSExecuteError.emptyAudio(step: step) }
            // 200 返回 JSON 错误体冒充音频时明确报错，不喂播放器
            if body.first == UInt8(ascii: "{") || body.first == UInt8(ascii: "[") {
                let snippet = String(decoding: body.prefix(120), as: UTF8.self)
                throw NRSExecuteError.extractFailed(
                    "响应是 JSON 不是音频：\(snippet)", step: step)
            }
            return .audio(body)
        }
        guard isJSONPath(trimmed) else {
            throw NRSExecuteError.unsupportedParserRule(rule, step: step)
        }
        let value = try jsonValue(body: body, path: trimmed, step: step)
        guard let string = value as? String, !string.isEmpty else {
            throw NRSExecuteError.extractFailed(
                "路径 \(rule) 取到的不是非空字符串", step: step)
        }
        if let url = URL(string: string),
           url.scheme == "http" || url.scheme == "https" {
            return .url(url)
        }
        let base64 = string.hasPrefix("data:")
            ? String(string.drop(while: { $0 != "," }).dropFirst())
            : string
        let cleaned = base64.filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: cleaned), !data.isEmpty else {
            throw NRSExecuteError.extractFailed(
                "路径 \(rule) 的值既不是音频链接也不是 base64", step: step)
        }
        return .audio(data)
    }

    static func isJSONPath(_ rule: String) -> Bool {
        // 只接受 $.a.b / a.b[0].c 形态；正则/xpath/JS 规则明确不支持
        let pattern = #"^\$?(\.[A-Za-z0-9_]+|\[[0-9]+\]|[A-Za-z0-9_]+)(\.[A-Za-z0-9_]+|\[[0-9]+\])*$"#
        return rule.range(of: pattern, options: .regularExpression) != nil
    }

    static func jsonValue(body: Data, path: String, step: Int) throws -> Any {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: body)
        } catch {
            throw NRSExecuteError.extractFailed("响应不是 JSON，无法按路径 \(path) 取值",
                                               step: step)
        }
        var current: Any = object
        var rest = path
        if rest.hasPrefix("$") { rest = String(rest.dropFirst()) }
        // 切成 key / [index] 段
        var segments: [String] = []
        var buffer = ""
        for char in rest {
            switch char {
            case ".":
                if !buffer.isEmpty { segments.append(buffer); buffer = "" }
            case "[":
                if !buffer.isEmpty { segments.append(buffer); buffer = "" }
                buffer = "["
            case "]":
                buffer += "]"
                segments.append(buffer); buffer = ""
            default:
                buffer.append(char)
            }
        }
        if !buffer.isEmpty { segments.append(buffer) }
        for segment in segments {
            if segment.hasPrefix("["), segment.hasSuffix("]"),
               let index = Int(segment.dropFirst().dropLast()) {
                guard let array = current as? [Any], array.indices.contains(index) else {
                    throw NRSExecuteError.extractFailed(
                        "路径 \(path) 在 [\(index)] 处取不到", step: step)
                }
                current = array[index]
            } else {
                guard let dict = current as? [String: Any],
                      let next = dict[segment] else {
                    throw NRSExecuteError.extractFailed(
                        "路径 \(path) 在 \(segment) 处取不到", step: step)
                }
                current = next
            }
        }
        return current
    }

    /// 执行整条配置取一句音频。失败抛带步号的明确错误，不静默。
    static func synthesize(config: NRSConfig, text: String,
                           appVariables: [String: String] = [:])
        async throws -> Data {
        var variables = appVariables
        // 任一步 useCookies=false 则整条用无 cookie 会话
        // 任一步 useCookies=false 则整条用无 cookie 会话；
        // 允许 cookie 时用 shared 保登录态跨句（第十一波超时
        // 走单请求 timeoutInterval，不换 session 丢 cookie）
        let session: URLSession = config.handles.contains { $0.useCookies == false }
            ? URLSession(configuration: .ephemeral)
            : .shared
        for (index, handle) in config.handles.enumerated() {
            let step = index + 1
            let isLast = index == config.handles.count - 1
            var request = try makeRequest(handle: handle, step: step, text: text,
                                          variables: variables,
                                          globalHeaders: config.headers)
            request.timeoutInterval = 20
            let body: Data
            let response: URLResponse
            do {
                (body, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .timedOut {
                throw NRSExecuteError.network(
                    "请求超时（20 秒），该听书来源可能较慢或已失效", step: step)
            } catch {
                throw NRSExecuteError.network(error.localizedDescription, step: step)
            }
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                let snippet = String(decoding: body.prefix(120), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw NRSExecuteError.httpStatus(http.statusCode, step: step,
                                                 snippet: snippet)
            }
            // 非 playData 字段提取进变量表供后步引用
            for (field, rule) in handle.parser where field != "playData" {
                if rule == "ResponseData" {
                    variables[field] = String(decoding: body, as: UTF8.self)
                } else if isJSONPath(rule) {
                    let value = try jsonValue(body: body, path: rule, step: step)
                    if let parsed = NRSValue(jsonObject: value) {
                        variables[field] = parsed.stringValue
                    } else {
                        throw NRSExecuteError.extractFailed(
                            "字段 \(field) 路径 \(rule) 取到的不是标量", step: step)
                    }
                } else {
                    throw NRSExecuteError.unsupportedParserRule(rule, step: step)
                }
            }
            guard isLast else {
                if let rule = handle.parser["playData"] {
                    // 中间步的 playData 也进变量表（后步可引用）
                    if rule == "ResponseData" {
                        variables["playData"] = String(decoding: body, as: UTF8.self)
                    } else if isJSONPath(rule) {
                        let value = try jsonValue(body: body, path: rule, step: step)
                        if let parsed = NRSValue(jsonObject: value) {
                            variables["playData"] = parsed.stringValue
                        }
                    } else {
                        throw NRSExecuteError.unsupportedParserRule(rule, step: step)
                    }
                }
                continue
            }
            // 最后一步：playData 缺省按 ResponseData（响应体即音频）
            let rule = handle.parser["playData"] ?? "ResponseData"
            switch try extractPlayData(body: body, rule: rule, step: step) {
            case .audio(let data):
                return data
            case .url(let audioURL):
                var audioRequest = URLRequest(url: audioURL)
                // 带上配置 headers（authorization 等），去掉 Content-Type
                var headers = config.headers
                for (key, value) in handle.headers { headers[key] = value }
                // 审计 D-64：响应给的音频链接若是异主机，不带
                // 配置凭据头（authorization 等）防外泄
                let sameHost = audioURL.host != nil
                    && audioURL.host == URL(string: handle.url)?.host
                for (key, value) in headers
                where key.lowercased() != "content-type" && sameHost {
                    audioRequest.setValue(
                        substitute(value, text: text, variables: variables),
                        forHTTPHeaderField: key)
                }
                audioRequest.timeoutInterval = 30
                do {
                    let (audio, audioResponse) = try await session.data(for: audioRequest)
                    if let http = audioResponse as? HTTPURLResponse,
                       !(200..<300).contains(http.statusCode) {
                        throw NRSExecuteError.httpStatus(http.statusCode, step: step,
                                                         snippet: "音频链接")
                    }
                    guard !audio.isEmpty else {
                        throw NRSExecuteError.emptyAudio(step: step)
                    }
                    return audio
                } catch let error as NRSExecuteError {
                    throw error
                } catch {
                    throw NRSExecuteError.network(
                        "取音频链接失败：\(error.localizedDescription)", step: step)
                }
            }
        }
        throw NRSExecuteError.emptyAudio(step: config.handles.count)
    }
}

// MARK: - UI 编辑器草稿（D-63）

/// 配置编辑草稿：UI 表单与自有模型之间的纯逻辑层。
/// 编辑已有配置时保留 loginUrl/顶层 headers/processType/
/// useCookies/来源，保存不丢字段；params 值统一按字符串编辑
/// （数字/布尔转字符串，服务端 GET/form 语义不变）。
struct NRSConfigDraft: Equatable {
    struct KV: Equatable, Identifiable {
        var id = UUID()
        var key: String = ""
        var value: String = ""
    }
    struct Step: Equatable, Identifiable {
        var id = UUID()
        var isGET = true
        var url = ""
        var params: [KV] = [KV(key: "text", value: "{{text}}")]
        var headers: [KV] = []
        var playData = "ResponseData"
        var bodyTemplate = ""
        var processType: Int? = 1
        var useCookies: Bool?
        /// 非 playData parser 字段随步走（审计 D-64：删/加步
        /// 不再按下标错位挂到别的步）
        var extraParser: [String: String] = [:]
    }
    var id: String?            // nil=新建
    /// 新建草稿的稳定 ID（审计 D-64：试听与保存同 ID，
    /// 不每次 build 随机换）
    var generatedID = "ui-" + UUID().uuidString.prefix(8).lowercased()
    var name = ""
    var group = ""
    var voices: [NRSVoice] = []
    var steps: [Step] = [Step()]
    // 编辑保留字段（UI 不展示）
    var loginUrl: String?
    var topHeaders: [String: String] = [:]
    var sourceFileName: String?

    init() {}
    init(config: NRSConfig) {
        id = config.id
        name = config.name
        group = config.group ?? ""
        voices = config.voiceList
        loginUrl = config.loginUrl
        topHeaders = config.headers
        sourceFileName = config.sourceFileName
        steps = config.handles.map { handle in
            Step(isGET: handle.isGET, url: handle.url,
                 params: handle.params.sorted { $0.key < $1.key }
                     .map { KV(key: $0.key, value: $0.value.stringValue) },
                 headers: handle.headers.sorted { $0.key < $1.key }
                     .map { KV(key: $0.key, value: $0.value) },
                 playData: handle.parser["playData"] ?? "ResponseData",
                 bodyTemplate: handle.bodyTemplate ?? "",
                 processType: handle.processType,
                 useCookies: handle.useCookies,
                 extraParser: handle.parser.filter { $0.key != "playData" })
        }
    }

    /// 保存校验：错误逐条返回（空=可保存）。text 占位缺失
    /// 只在无 bodyTemplate 且 params/url 都没有时报错——
    /// 服务端收不到文本必然失败，提前拦。
    var validationErrors: [String] {
        var errors: [String] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            errors.append("名称不能为空")
        }
        if steps.isEmpty { errors.append("至少需要一个请求步") }
        for (index, step) in steps.enumerated() {
            let label = "第 \(index + 1) 步"
            let url = step.url.trimmingCharacters(in: .whitespaces)
            // URL 含占位时先以假值替换再校验（执行器同样先替换）
            let urlForCheck = url
                .replacingOccurrences(of: "{{text}}", with: "x")
                .replacingOccurrences(of: "{{voice}}", with: "x")
                .replacingOccurrences(of: "{{rate}}", with: "x")
                .replacingOccurrences(of: "{{pitch}}", with: "x")
                .replacingOccurrences(of: "{{volume}}", with: "x")
                .replacingOccurrences(of: "%@", with: "x")
            if url.isEmpty {
                errors.append("\(label) URL 不能为空")
            } else if let components = URLComponents(string: urlForCheck),
                      components.scheme == "http"
                          || components.scheme == "https",
                      components.host != nil {
                // 合法
            } else {
                errors.append("\(label) URL 不合法（需 http/https 地址）")
            }
            let keys = step.params.map {
                $0.key.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
            if Set(keys).count != keys.count {
                errors.append("\(label) params 有重复键")
            }
            let headerKeys = step.headers.map {
                $0.key.trimmingCharacters(in: .whitespaces).lowercased()
            }.filter { !$0.isEmpty }
            if Set(headerKeys).count != headerKeys.count {
                errors.append("\(label) headers 有重复键")
            }
            if step.isGET,
               !step.bodyTemplate.trimmingCharacters(in: .whitespaces).isEmpty {
                errors.append("\(label) GET 不发送原始请求体，请改 POST 或清空模板")
            }
            if !step.bodyTemplate.trimmingCharacters(in: .whitespaces).isEmpty,
               step.params.contains(where: {
                   !$0.key.trimmingCharacters(in: .whitespaces).isEmpty }) {
                errors.append("\(label) 填了原始请求体后 params 不会发送，请清空 params 或模板")
            }
            let textTokens = ["{{text}}", "{{speakText}}", "%@"]
            let hasText = textTokens.contains {
                    step.bodyTemplate.contains($0) || step.url.contains($0)
                }
                || step.params.contains { kv in
                    textTokens.contains { kv.value.contains($0) }
                }
            if !hasText {
                errors.append("\(label) 缺文本占位 {{text}}（点占位按钮插入）")
            }
            if step.playData.trimmingCharacters(in: .whitespaces).isEmpty {
                errors.append("\(label) playData 不能为空（响应即音频填 ResponseData）")
            }
        }
        let voiceNames = voices.map {
            $0.name.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        if Set(voiceNames).count != voiceNames.count {
            errors.append("音色标识有重复")
        }
        return errors
    }

    func build() -> NRSConfig {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let configID = id ?? generatedID
        return NRSConfig(
            id: configID, name: trimmedName, loginUrl: loginUrl,
            headers: topHeaders,
            handles: steps.map { step in
                var parser = step.extraParser
                parser["playData"] = step.playData
                    .trimmingCharacters(in: .whitespaces)
                return NRSHandle(
                    isGET: step.isGET, processType: step.processType,
                    url: step.url.trimmingCharacters(in: .whitespaces),
                    params: Dictionary(
                        step.params.compactMap { kv in
                            let key = kv.key.trimmingCharacters(
                                in: .whitespaces)
                            return key.isEmpty
                                ? nil : (key, NRSValue.string(kv.value))
                        }, uniquingKeysWith: { _, last in last }),
                    parser: parser,
                    headers: Dictionary(
                        step.headers.compactMap { kv in
                            let key = kv.key.trimmingCharacters(
                                in: .whitespaces)
                            return key.isEmpty ? nil : (key, kv.value)
                        }, uniquingKeysWith: { _, last in last }),
                    useCookies: step.useCookies,
                    bodyTemplate: step.bodyTemplate.isEmpty
                        ? nil : step.bodyTemplate)
            },
            sourceFileName: sourceFileName ?? "UI 配置",
            group: group.trimmingCharacters(in: .whitespaces).isEmpty
                ? nil : group.trimmingCharacters(in: .whitespaces),
            voiceList: voices.compactMap { voice in
                let name = voice.name.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return nil }
                let display = voice.display
                    .trimmingCharacters(in: .whitespaces)
                return NRSVoice(name: name,
                                display: display.isEmpty ? name : display)
            })
    }
}

// MARK: - 导入链接解析（D-63，tts.yfi.moe 实测形态）

/// 粘贴内容识别：配置 JSON / 导入链接 / 配置直链。
/// 链接形态（站点源码实测）：
/// - iReadNote://import/itts=<https 配置地址>（爱阅记一键导入）
/// - legado://import/httpTTS?src=<url 编码的 https 配置地址>（阅读）
/// - https://…/api/ifreetime?… 或 /api/legado?… 配置直链
/// 解析出待抓取的 http(s) 地址；抓回 JSON 后走同一导入管线
/// （爱阅记/阅读/自有格式自动识别）。
enum NRSImportLink {
    static func resolve(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("iReadNote://import/itts=") {
            let inner = String(trimmed.dropFirst(
                "iReadNote://import/itts=".count))
            return httpURL(inner.removingPercentEncoding ?? inner)
        }
        if trimmed.lowercased().hasPrefix("legado://") {
            guard let components = URLComponents(string: trimmed),
                  let src = components.queryItems?
                      .first(where: { $0.name == "src" })?.value
            else { return nil }
            return httpURL(src)
        }
        return httpURL(trimmed)
    }

    private static func httpURL(_ string: String) -> URL? {
        guard let url = URL(string: string),
              url.scheme == "http" || url.scheme == "https",
              let host = url.host, !isBlockedHost(host) else { return nil }
        return url
    }

    /// SSRF 防护（审计 D-64）：导入链接不抓本机/局域网地址。
    /// 字面 IP 与 localhost/*.local 拦截；公网域名解析到
    /// 内网（DNS rebinding）无解析钉扎无法根除，记 DESIGN。
    /// 自托管局域网配置请改粘贴 JSON 导入。
    static func isBlockedHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") { return true }
        if h.contains(":") { // IPv6 字面
            return h == "::1" || h.hasPrefix("fe8") || h.hasPrefix("fe9")
                || h.hasPrefix("fea") || h.hasPrefix("feb")
                || h.hasPrefix("fc") || h.hasPrefix("fd") || h == "::"
        }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) })
        else { return false }
        switch (parts[0], parts[1]) {
        case (0, _), (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }

    /// 抓取配置直链：无 cookie 会话、重定向逐跳校验主机、
    /// 流式累积超 2MB 立即断开、20 秒超时（审计 D-64：
    /// 旧实现全量下载后才查大小且带 shared cookie）。
    static func fetch(_ url: URL) async throws -> Data {
        let delegate = NRSLinkFetchDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 20
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config,
                                 delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        return try await delegate.fetch(session: session, request: request)
    }
}

private final class NRSLinkFetchDelegate: NSObject,
    URLSessionDataDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Data, Error>?
    private var data = Data()
    private var statusCode = 0
    private let maxBytes = 2 * 1024 * 1024

    func fetch(session: URLSession, request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            session.dataTask(with: request).resume()
        }
    }
    private func finish(_ result: Result<Data, Error>) {
        let cont = continuation
        continuation = nil
        cont?.resume(with: result)
    }
    private func failure(_ message: String) -> NSError {
        NSError(domain: "NRSLink", code: -1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url,
              url.scheme == "http" || url.scheme == "https",
              let host = url.host, !NRSImportLink.isBlockedHost(host)
        else {
            completionHandler(nil)
            finish(.failure(failure("配置链接重定向到不允许的地址，已中止")))
            return
        }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if response.expectedContentLength > Int64(maxBytes) {
            completionHandler(.cancel)
            finish(.failure(failure("配置响应过大（超过 2MB），已中止")))
            return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive chunk: Data) {
        data.append(chunk)
        if data.count > maxBytes {
            dataTask.cancel()
            finish(.failure(failure("配置响应过大（超过 2MB），已中止")))
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        } else if !(200..<300).contains(statusCode) {
            finish(.failure(failure("配置链接返回 HTTP \(statusCode)")))
        } else {
            finish(.success(data))
        }
    }
}

/// 听书配置分组筛选（D-78，参考爱阅记语音库管理）：
/// group 空白归「未分组」（哨兵空串），筛选 nil=全部
enum NRSConfigGrouping {
    static let ungrouped = ""

    static func normalizedGroup(_ config: NRSConfig) -> String {
        (config.group ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// 分组 chips 顺序：首次出现序，未分组垫底（有才出现）
    static func groups(_ configs: [NRSConfig]) -> [String] {
        var seen: [String] = []
        for config in configs {
            let group = normalizedGroup(config)
            if group != ungrouped, !seen.contains(group) {
                seen.append(group)
            }
        }
        if configs.contains(where: { normalizedGroup($0) == ungrouped }) {
            seen.append(ungrouped)
        }
        return seen
    }

    static func filtered(_ configs: [NRSConfig],
                         group: String?) -> [NRSConfig] {
        guard let group else { return configs }
        return configs.filter { normalizedGroup($0) == group }
    }

    static func label(_ group: String) -> String {
        group == ungrouped ? "未分组" : group
    }
}
