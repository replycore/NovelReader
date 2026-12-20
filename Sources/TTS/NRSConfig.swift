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
}

struct NRSConfig: Codable, Equatable, Identifiable {
    var id: String            // _TTSConfigID，缺失时按名称+首步 URL 哈希
    var name: String          // _TTSName
    var loginUrl: String?
    var headers: [String: String]  // 顶层 httpConfigs.headers
    var handles: [NRSHandle]
    var sourceFileName: String?    // 导入来源文件名（展示用）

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
        let data = (try? encoder.encode(AudioRelevant(
            loginUrl: loginUrl, headers: headers,
            handles: handles))) ?? Data()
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
        let handles = try rawHandles.enumerated().map { handleIndex, raw in
            try parseHandle(raw, configIndex: index, handleIndex: handleIndex)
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
            handles: handles, sourceFileName: sourceFileName)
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
        if let rawParams = dict["params"] as? [String: Any] {
            for (key, value) in rawParams {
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
            useCookies: (httpConfigs?["useCookies"] as? NSNumber)?.boolValue)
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
    static func substitute(_ value: String, text: String,
                           variables: [String: String]) -> String {
        var result = value.replacingOccurrences(of: "%@", with: text)
        for (name, variable) in variables {
            if result == name { return variable }
            result = result
                .replacingOccurrences(of: "{\(name)}", with: variable)
                .replacingOccurrences(of: "$\(name)", with: variable)
        }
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
        // 需百分号编码，故替换时用编码后的文本
        let encodedText = text.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? text
        var urlString = handle.url.replacingOccurrences(of: "%@", with: encodedText)
        for (name, variable) in variables {
            urlString = urlString
                .replacingOccurrences(of: "{\(name)}", with: variable)
                .replacingOccurrences(of: "$\(name)", with: variable)
        }
        guard var components = URLComponents(string: urlString),
              components.scheme == "http" || components.scheme == "https",
              components.host != nil else {
            throw NRSExecuteError.badURL(handle.url, step: step)
        }

        let substitutedParams: [(String, NRSValue)] = handle.params
            .sorted { $0.key < $1.key }
            .map { key, value in
                if case .string(let s) = value {
                    return (key, .string(substitute(s, text: text, variables: variables)))
                }
                return (key, value)
            }

        var request: URLRequest
        if handle.isGET {
            var query = components.queryItems ?? []
            query += substitutedParams.map {
                URLQueryItem(name: $0.0, value: $0.1.stringValue)
            }
            components.queryItems = query.isEmpty ? nil : query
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

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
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
    static func synthesize(config: NRSConfig, text: String) async throws -> Data {
        var variables: [String: String] = [:]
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
                for (key, value) in headers
                where key.lowercased() != "content-type" {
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
