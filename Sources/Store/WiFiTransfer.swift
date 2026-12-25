import Foundation
import Network

// MARK: - WiFi 传书（第十二波 D-50）
//
// App 内本地 HTTP 服务：同局域网浏览器打开地址上传书籍文件
// （走现有 importBooks 管线）并管理书架（D-86：列书/下载
// 原书/删除/改书名作者）。默认关、D-101 起常驻手动关；仅监听
// 本机局域网地址，无鉴权——只应在可信局域网开启，页面与
// App 内文案均明示。HTTP/multipart 解析为纯逻辑可单测。

struct WiFiUploadPart: Equatable {
    var filename: String
    var data: Data
}

/// 浏览器书架管理的一行（D-86）：视图从 LibraryStore 组装，
/// 服务层只渲染/回调，不直接碰书库与文件路径。
struct WiFiBookEntry: Equatable, Identifiable {
    var id: UUID
    var title: String
    var author: String
    var format: String
    var sizeBytes: Int64
    var currentChapter: Int
    var totalChapters: Int
    var progress: Double
    var hasCover: Bool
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
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// 路径与查询拆分："/download?id=x" -> ("/download", ["id":"x"])。
    static func parsePathQuery(_ raw: String) -> (path: String,
                                                  query: [String: String]) {
        guard let q = raw.firstIndex(of: "?") else { return (raw, [:]) }
        let path = String(raw[..<q])
        return (path, parseFormEncoded(String(raw[raw.index(after: q)...])))
    }

    /// application/x-www-form-urlencoded 解析（查询串同口径）：
    /// + 为空格、%XX 解码；无 = 的键值为空串。
    static func parseFormEncoded(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in text.split(separator: "&", omittingEmptySubsequences: true) {
            let kv = pair.split(separator: "=", maxSplits: 1,
                                omittingEmptySubsequences: false)
            let key = formDecode(String(kv[0]))
            let value = kv.count > 1 ? formDecode(String(kv[1])) : ""
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    static func formDecode(_ text: String) -> String {
        let spaced = text.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    /// 下载文件名：书名净化（去路径/保留字符）+ 原格式扩展名，
    /// 书名为空回退 book；扩展名只留字母数字。
    static func downloadFilename(title: String, format: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
        var name = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count > 80 { name = String(name.prefix(80)) }
        if name.isEmpty || name.hasPrefix(".") { name = "book" }
        let ext = format.lowercased().filter { $0.isLetter || $0.isNumber }
        return ext.isEmpty ? name : name + "." + ext
    }

    /// Content-Disposition：ASCII 回退名 + RFC 5987 UTF-8 名，
    /// 中文书名在浏览器保存时不乱码。
    static func contentDisposition(filename: String) -> String {
        let ascii = filename.unicodeScalars.map {
            $0.isASCII && $0 != "\"" ? Character($0) : "_"
        }
        var encoded = ""
        for byte in filename.utf8 {
            let scalar = UnicodeScalar(byte)
            // 不能只用 CharacterSet.alphanumerics：含非 ASCII 字母，
            // UTF-8 高位字节会被当字母直通不编码（同 CoverSearch 口径）
            if (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar))
                || "!#$&+-.^_`|~".unicodeScalars.contains(scalar) {
                encoded.append(Character(scalar))
            } else {
                encoded += String(format: "%%%02X", byte)
            }
        }
        return "attachment; filename=\"\(String(ascii))\"; "
            + "filename*=UTF-8''\(encoded)"
    }

    static func sizeText(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024)
        }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }

    /// 传书页（浏览器端）：上传区 + 书架管理（D-86）。
    /// 删除表单带浏览器二次确认；改名/作者行内表单提交。
    static func uploadPage(message: String? = nil,
                           books: [WiFiBookEntry] = []) -> String {
        let formats = BookFormat.allImportable
            .map { "." + $0 }.joined(separator: ",")
        let messageHTML = message.map {
            "<p class=\"msg\">\(htmlEscape($0))</p>"
        } ?? ""
        let shelfHTML: String
        if books.isEmpty {
            shelfHTML = "<p class=\"note\">书架暂无书籍。</p>"
        } else {
            shelfHTML = books.map { book in
                let id = book.id.uuidString
                let cover = book.hasCover
                    ? "<img class=\"cover\" src=\"/cover?id=\(id)\" alt=\"\">"
                    : "<div class=\"cover ph\">\(htmlEscape(String(book.title.prefix(1))))</div>"
                let percent = Int((min(max(book.progress, 0), 1) * 100).rounded())
                let meta = "\(book.format.uppercased()) · \(sizeText(book.sizeBytes))"
                    + " · 第 \(min(book.currentChapter + 1, max(book.totalChapters, 1)))/\(book.totalChapters) 章 · \(percent)%"
                return """
                <div class="book">\(cover)<div class="info">
                <div class="title">\(htmlEscape(book.title))</div>
                <div class="meta">\(htmlEscape(book.author.isEmpty ? "佚名" : book.author)) · \(htmlEscape(meta))</div>
                <div class="row"><a class="btn" href="/download?id=\(id)">下载原书</a>
                <form method="post" action="/delete" onsubmit="return confirm('确定删除《\(htmlEscape(book.title))》？书文件与阅读进度一并删除，不可恢复。')">
                <input type="hidden" name="id" value="\(id)">
                <button class="danger" type="submit">删除</button></form></div>
                <form class="edit" method="post" action="/edit">
                <input type="hidden" name="id" value="\(id)">
                <input name="title" value="\(htmlEscape(book.title))" placeholder="书名" required>
                <input name="author" value="\(htmlEscape(book.author))" placeholder="作者">
                <button type="submit">保存</button></form>
                </div></div>
                """
            }.joined(separator: "\n")
        }
        return """
        <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>书房 WiFi 传书</title><style>
        body{font-family:-apple-system,sans-serif;margin:32px auto;max-width:720px;padding:0 20px;color:#222}
        h1{font-size:22px}h2{font-size:17px;margin-top:32px}
        .msg{background:#eef6f1;border:1px solid #bcd8c8;padding:12px;border-radius:10px;white-space:pre-line}
        input[type=file]{margin:16px 0}
        button{background:#1f6b52;color:#fff;border:0;padding:10px 22px;border-radius:10px;font-size:15px;cursor:pointer}
        button.danger{background:#b3261e;padding:8px 16px;font-size:14px}
        .note{color:#777;font-size:13px;line-height:1.6}
        .book{display:flex;gap:14px;padding:14px 0;border-bottom:1px solid #e5e0d5}
        .cover{width:54px;height:76px;object-fit:cover;border-radius:6px;flex:none;background:#e8e2d4}
        .ph{display:flex;align-items:center;justify-content:center;font-size:24px;color:#8a7a5c}
        .info{flex:1;min-width:0}.title{font-weight:600;font-size:16px}
        .meta{color:#777;font-size:13px;margin:4px 0 8px}
        .row{display:flex;gap:10px;align-items:center}
        .btn{background:#1f6b52;color:#fff;text-decoration:none;padding:8px 16px;border-radius:10px;font-size:14px}
        .edit{display:flex;gap:8px;margin-top:10px;flex-wrap:wrap}
        .edit input{padding:8px;border:1px solid #ccc;border-radius:8px;font-size:14px}
        .edit input[name=title]{flex:2;min-width:140px}.edit input[name=author]{flex:1;min-width:100px}
        .edit button{padding:8px 16px;font-size:14px}
        </style></head><body>
        <h1>书房 WiFi 传书</h1>\(messageHTML)
        <form method="post" action="/upload" enctype="multipart/form-data">
        <input type="file" name="file" multiple accept="\(formats)"><br>
        <button type="submit">上传到书架</button></form>
        <p class="note">支持 TXT / EPUB / MOBI / AZW3 / PDF / DOCX / CBZ / CBR 等格式，可多选。</p>
        <h2>书架管理（\(books.count) 本）</h2>
        \(shelfHTML)
        <p class="note">本服务无鉴权，同一局域网内任何设备均可上传、下载、改名与删除书籍；用完请在 App 里关闭服务。</p>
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

    /// 二进制响应（下载原书/封面图）：Content-Type 与
    /// Content-Disposition 由调用方给。
    static func dataResponse(status: Int, contentType: String,
                             body: Data,
                             disposition: String? = nil) -> Data {
        var head = "HTTP/1.1 \(status) OK\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
        if let disposition {
            head += "Content-Disposition: \(disposition)\r\n"
        }
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    /// 303 跳回书架页（删除/改名后刷新不重提表单）。
    static func redirectResponse(location: String) -> Data {
        Data(("HTTP/1.1 303 See Other\r\nLocation: \(location)\r\n"
            + "Content-Length: 0\r\nConnection: close\r\n\r\n").utf8)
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

/// 首页状态入口口径（D-101 纯策略，单测覆盖）：
/// 服务运行/启动中首页显示入口，可点进二维码页
/// 查看/关闭；未启用不占首页位置。
enum WiFiTransferPolicy {
    /// 首页工具栏图标点按（D-104）：未启用直接开启，
    /// 运行/启动中直接关闭，不打开传书页；二维码查看
    /// 走开启状态横条。
    enum ToggleAction: Equatable { case start, stop }

    static func toggleAction(isRunning: Bool,
                             isStarting: Bool) -> ToggleAction {
        (isRunning || isStarting) ? .stop : .start
    }

    static func toolbarAccessibilityLabel(
        isRunning: Bool, isStarting: Bool) -> String {
        toggleAction(isRunning: isRunning,
                     isStarting: isStarting) == .stop
            ? "关闭 WiFi 传书" : "开启 WiFi 传书"
    }

    static func showsHomeEntry(isRunning: Bool,
                               isStarting: Bool) -> Bool {
        isRunning || isStarting
    }

    static func statusText(isRunning: Bool, isStarting: Bool,
                           address: String?) -> String {
        if isRunning {
            return address.map { "WiFi 传书已开启 · \($0)" }
                ?? "WiFi 传书已开启（取不到局域网地址）"
        }
        if isStarting { return "WiFi 传书启动中…" }
        return "WiFi 传书未开启"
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

    /// 书架管理回调（D-86），由视图注入走 LibraryStore。
    /// id 只认书架内 UUID，不接受任何文件路径，防穿越。
    var onListBooks: (() -> [WiFiBookEntry])?
    var onDownload: ((UUID) -> (filename: String, data: Data)?)?
    var onCover: ((UUID) -> Data?)?
    var onDelete: ((UUID) -> String)?
    var onEdit: ((UUID, String, String) -> String)?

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

    /// 图标点按开关（D-104）。调用方开启前须先注入
    /// 上传/书架回调（configureWiFiServerIfNeeded），
    /// 否则服务起来了上传也无人处理。
    func toggle() {
        switch WiFiTransferPolicy.toggleAction(
            isRunning: isRunning, isStarting: isStarting) {
        case .start: start()
        case .stop: stop()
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
        let (path, query) = WiFiHTTP.parsePathQuery(head.path)
        if head.method == "GET" {
            switch path {
            case "/", "/index.html":
                respond(connection, status: 200,
                        body: WiFiHTTP.uploadPage(
                            message: query["msg"].map {
                                String($0.prefix(300)) },
                            books: onListBooks?() ?? []))
            case "/download":
                guard let id = query["id"].flatMap(UUID.init(uuidString:)),
                      let file = onDownload?(id) else {
                    respond(connection, status: 404,
                            body: WiFiHTTP.uploadPage(
                                message: "书籍不存在或原书文件已丢失。",
                                books: onListBooks?() ?? []))
                    return
                }
                respondData(connection, WiFiHTTP.dataResponse(
                    status: 200, contentType: "application/octet-stream",
                    body: file.data,
                    disposition: WiFiHTTP.contentDisposition(
                        filename: file.filename)))
            case "/cover":
                guard let id = query["id"].flatMap(UUID.init(uuidString:)),
                      let data = onCover?(id) else {
                    respond(connection, status: 404,
                            body: WiFiHTTP.uploadPage(
                                message: "无封面图。"))
                    return
                }
                respondData(connection, WiFiHTTP.dataResponse(
                    status: 200, contentType: "image/jpeg", body: data))
            default:
                respond(connection, status: 404,
                        body: WiFiHTTP.uploadPage(
                            message: "页面不存在。",
                            books: onListBooks?() ?? []))
            }
            return
        }
        if head.method == "POST", path == "/delete" || path == "/edit" {
            let form = WiFiHTTP.parseFormEncoded(
                String(decoding: body, as: UTF8.self))
            guard let id = form["id"].flatMap(UUID.init(uuidString:)) else {
                respond(connection, status: 400,
                        body: WiFiHTTP.uploadPage(
                            message: "请求无法识别。",
                            books: onListBooks?() ?? []))
                return
            }
            let message: String
            if path == "/delete" {
                message = onDelete?(id) ?? "删除通道未就绪。"
            } else {
                message = onEdit?(id, form["title"] ?? "",
                                  form["author"] ?? "")
                    ?? "编辑通道未就绪。"
            }
            let encoded = message.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics) ?? ""
            respondData(connection, WiFiHTTP.redirectResponse(
                location: "/?msg=" + encoded))
            return
        }
        guard head.method == "POST", path == "/upload",
              let boundary = WiFiHTTP.boundary(
                contentType: head.headers["content-type"]) else {
            respond(connection, status: 400,
                    body: WiFiHTTP.uploadPage(
                        message: "请求无法识别。",
                        books: onListBooks?() ?? []))
            return
        }
        let parts = WiFiHTTP.multipartParts(body: body, boundary: boundary)
        guard !parts.isEmpty else {
            respond(connection, status: 400,
                    body: WiFiHTTP.uploadPage(
                        message: "没有收到文件，请重新选择。",
                        books: onListBooks?() ?? []))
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
                        message: messages.joined(separator: "\n"),
                        books: self.onListBooks?() ?? []))
        }
    }

    private func respondData(_ connection: NWConnection, _ data: Data) {
        connection.send(content: data,
                        completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.finish(connection) }
        })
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
