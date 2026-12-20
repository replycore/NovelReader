import Foundation
import Network

// MARK: - WiFi 传书（第十二波 D-50）
//
// App 内本地 HTTP 服务：同局域网浏览器打开地址上传书籍文件，
// 走现有 importBooks 管线。默认关、页面离开自动关；仅监听
// 本机局域网地址，无鉴权——只应在可信局域网开启，页面与
// App 内文案均明示。HTTP/multipart 解析为纯逻辑可单测。

struct WiFiUploadPart: Equatable {
    var filename: String
    var data: Data
}

enum WiFiHTTP {
    struct Head: Equatable {
        var method: String
        var path: String
        var headers: [String: String]  // 键小写
        var bodyStart: Int              // 头结束在原始数据中的偏移
    }

    /// 解析请求头（\r\n\r\n 分隔）；数据不足返回 nil。
    static func parseHead(_ data: Data) -> Head? {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: separator) else { return nil }
        let headData = data[..<range.lowerBound]
        guard let text = String(data: headData, encoding: .utf8) else {
            return nil
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return Head(method: String(parts[0]), path: String(parts[1]),
                    headers: headers, bodyStart: range.upperBound)
    }

    /// multipart/form-data 解析：取带 filename 的 part（文件字段）。
    static func multipartParts(body: Data, boundary: String) -> [WiFiUploadPart] {
        let delimiter = Data("--\(boundary)".utf8)
        var parts: [WiFiUploadPart] = []
        var searchStart = body.startIndex
        while let delimRange = body.range(of: delimiter,
                                          in: searchStart..<body.endIndex) {
            let afterDelim = delimRange.upperBound
            // 结尾分隔 --boundary--
            if body[afterDelim...].starts(with: Data("--".utf8)) { break }
            guard let nextRange = body.range(
                of: delimiter, in: afterDelim..<body.endIndex) else { break }
            var segment = Data(body[afterDelim..<nextRange.lowerBound])
            // 去掉段首尾的 \r\n
            if segment.starts(with: Data("\r\n".utf8)) {
                segment = Data(segment.dropFirst(2))
            }
            if segment.suffix(2) == Data("\r\n".utf8) {
                segment = Data(segment.dropLast(2))
            }
            if let part = parsePart(segment) { parts.append(part) }
            searchStart = nextRange.lowerBound
        }
        return parts
    }

    private static func parsePart(_ segment: Data) -> WiFiUploadPart? {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = segment.range(of: separator),
              let headText = String(data: segment[..<range.lowerBound],
                                    encoding: .utf8) else { return nil }
        // Content-Disposition: form-data; name="file"; filename="x.txt"
        guard let filename = dispositionFilename(headText),
              !filename.isEmpty else { return nil }
        return WiFiUploadPart(filename: filename,
                              data: Data(segment[range.upperBound...]))
    }

    static func dispositionFilename(_ headText: String) -> String? {
        for line in headText.components(separatedBy: "\r\n")
        where line.lowercased().hasPrefix("content-disposition:") {
            for field in line.components(separatedBy: ";") {
                let trimmed = field.trimmingCharacters(in: .whitespaces)
                if trimmed.lowercased().hasPrefix("filename=") {
                    var value = String(trimmed.dropFirst("filename=".count))
                    if value.hasPrefix("\""), value.hasSuffix("\""),
                       value.count >= 2 {
                        value = String(value.dropFirst().dropLast())
                    }
                    return value
                }
            }
        }
        return nil
    }

    /// boundary 从 Content-Type 取（可带引号）。
    static func boundary(contentType: String?) -> String? {
        guard let contentType else { return nil }
        for field in contentType.components(separatedBy: ";") {
            let trimmed = field.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                if value.hasPrefix("\""), value.hasSuffix("\""),
                   value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// 上传文件名清洗：只取基名，拒绝路径穿越与隐藏文件。
    static func sanitizedFilename(_ raw: String) -> String? {
        let base = (raw.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !base.hasPrefix("."),
              !base.contains("/"), !base.contains("\\") else { return nil }
        return base
    }

    static func isSupportedBook(filename: String) -> Bool {
        BookFormat.allImportable.contains(
            (filename as NSString).pathExtension.lowercased())
    }

    static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 上传页（浏览器端）：多文件选择 + 结果回显。
    static func uploadPage(message: String? = nil) -> String {
        let formats = BookFormat.allImportable
            .map { "." + $0 }.joined(separator: ",")
        let messageHTML = message.map {
            "<p class=\"msg\">\(htmlEscape($0))</p>"
        } ?? ""
        return """
        <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>书房 WiFi 传书</title><style>
        body{font-family:-apple-system,sans-serif;margin:40px auto;max-width:520px;padding:0 20px;color:#222}
        h1{font-size:22px}.msg{background:#eef6f1;border:1px solid #bcd8c8;padding:12px;border-radius:10px;white-space:pre-line}
        input[type=file]{margin:16px 0}button{background:#1f6b52;color:#fff;border:0;padding:12px 28px;border-radius:10px;font-size:16px}
        .note{color:#777;font-size:13px;line-height:1.6}</style></head><body>
        <h1>书房 WiFi 传书</h1>\(messageHTML)
        <form method="post" action="/upload" enctype="multipart/form-data">
        <input type="file" name="file" multiple accept="\(formats)"><br>
        <button type="submit">上传到书架</button></form>
        <p class="note">支持 TXT / EPUB / MOBI / AZW3 / PDF / DOCX / CBZ / CBR 等格式，可多选。
        本服务无鉴权，同一局域网内任何设备均可上传；传完请在 App 里关闭服务。</p>
        </body></html>
        """
    }

    static func response(status: Int, body: String) -> Data {
        let reason = status == 200 ? "OK" : "Error"
        let bodyData = Data(body.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\n"
            + "Connection: close\r\n\r\n"
        return Data(head.utf8) + bodyData
    }
}

/// 本机局域网 IPv4（en0 优先，其次任意非回环 IPv4）。
enum LocalNetworkAddress {
    static func ipv4() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else {
            return nil
        }
        defer { freeifaddrs(interfaces) }
        var fallback: String?
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                              &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("127.") { continue }
            if name == "en0" { return ip }
            if fallback == nil { fallback = ip }
        }
        return fallback
    }
}

/// WiFi 传书服务：NWListener 收 HTTP 请求，上传文件经
/// onUpload 回调进现有导入管线，返回逐文件结果文案。
@MainActor
final class WiFiTransferServer: ObservableObject {
    @Published private(set) var isRunning = false
    /// 启动中/等待网络（审计 M6）：开关据此保持开态可取消重试
    @Published private(set) var isStarting = false
    @Published private(set) var address: String?
    @Published private(set) var uploadedMessages: [String] = []
    @Published private(set) var lastError: String?

    /// (文件名, 数据) -> 结果文案（成功/失败原因），由视图
    /// 注入走导入管线。异步（第十五波 D-54 审计）：旧同步
    /// 回调在主线程解析大书，上传期间 UI 卡死，与 D-53
    /// 导入后台化声明不符
    var onUpload: ((String, Data) async -> String)?

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// 单请求体上限 300MB，防局域网误传超大文件撑爆内存
    private static let maxBodyBytes = 300 * 1024 * 1024
    private static let maxHeadBytes = 64 * 1024

    func start() {
        if listener != nil {
            if isRunning { return }
            stop()  // waiting/失败残留：先清再重建（审计 M6）
        }
        lastError = nil
        isStarting = true
        do {
            // 只监听 WiFi 接口（审计 B M-4）：蜂窝/VPN/Tailscale
            // 网段不暴露上传口，与文案「同一局域网」一致
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .wifi
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .waiting(let error):
                        self.isStarting = true
                        self.lastError = "等待网络/本地网络权限：\(error.localizedDescription)。确认已连 WiFi 并允许本地网络后，关开开关重试。"
                    case .ready:
                        self.isStarting = false
                        self.isRunning = true
                        if let ip = LocalNetworkAddress.ipv4(),
                           let port = listener.port {
                            self.address = "http://\(ip):\(port.rawValue)"
                        } else {
                            self.address = nil
                            self.lastError = "取不到局域网地址，请确认已连 WiFi"
                        }
                    case .failed(let error):
                        self.lastError = "服务启动失败：\(error.localizedDescription)"
                        self.stop()
                    default:
                        break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            isStarting = false
            lastError = "服务启动失败：\(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        isRunning = false
        isStarting = false
        address = nil
    }

    private func accept(_ connection: NWConnection) {
        // 连接数上限（审计 B M-3）：慢速多连接不耗内存占服务
        guard listener != nil, connections.count < 4 else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.start(queue: .main)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1,
                           maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                if error != nil || (isComplete && buffer.isEmpty) {
                    self.finish(connection)
                    return
                }
                if let head = WiFiHTTP.parseHead(buffer) {
                    let contentLength = Int(head.headers["content-length"] ?? "0") ?? -1
                    if contentLength < 0 {
                        self.respond(connection, status: 400,
                                     body: WiFiHTTP.uploadPage(
                                        message: "请求长度不合法。"))
                        return
                    }
                    if contentLength > Self.maxBodyBytes {
                        self.respond(connection, status: 413,
                                     body: WiFiHTTP.uploadPage(
                                        message: "文件过大（上限 300MB），未接收。"))
                        return
                    }
                    if buffer.count - head.bodyStart >= contentLength {
                        self.handle(connection, head: head,
                                    body: Data(buffer[head.bodyStart...]
                                        .prefix(contentLength)))
                        return
                    }
                } else if buffer.count > Self.maxHeadBytes {
                    self.finish(connection)
                    return
                }
                if isComplete {
                    self.finish(connection)
                    return
                }
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func handle(_ connection: NWConnection, head: WiFiHTTP.Head,
                        body: Data) {
        if head.method == "GET" {
            respond(connection, status: 200, body: WiFiHTTP.uploadPage())
            return
        }
        guard head.method == "POST", head.path.hasPrefix("/upload"),
              let boundary = WiFiHTTP.boundary(
                contentType: head.headers["content-type"]) else {
            respond(connection, status: 400,
                    body: WiFiHTTP.uploadPage(message: "请求无法识别。"))
            return
        }
        let parts = WiFiHTTP.multipartParts(body: body, boundary: boundary)
        guard !parts.isEmpty else {
            respond(connection, status: 400,
                    body: WiFiHTTP.uploadPage(message: "没有收到文件，请重新选择。"))
            return
        }
        // 逐文件异步导入（解析在后台），全部完成再回
        // 浏览器结果页；连接在此期间保持，respond 收尾
        Task { @MainActor in
            var messages: [String] = []
            for part in parts {
                guard let filename = WiFiHTTP.sanitizedFilename(
                    part.filename) else {
                    messages.append(
                        "\(part.filename)：文件名不合法，已跳过")
                    continue
                }
                guard WiFiHTTP.isSupportedBook(filename: filename)
                else {
                    messages.append("\(filename)：格式不支持，已跳过")
                    continue
                }
                if let onUpload = self.onUpload {
                    messages.append(await onUpload(filename, part.data))
                } else {
                    messages.append("\(filename)：导入通道未就绪")
                }
            }
            self.uploadedMessages = messages + self.uploadedMessages
            self.respond(connection, status: 200,
                    body: WiFiHTTP.uploadPage(
                        message: messages.joined(separator: "\n")))
        }
    }

    private func respond(_ connection: NWConnection, status: Int, body: String) {
        connection.send(content: WiFiHTTP.response(status: status, body: body),
                        completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.finish(connection) }
        })
    }

    private func finish(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
}
