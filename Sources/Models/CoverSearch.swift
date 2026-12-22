import Foundation

/// 严格 query 编码：URLComponents.queryItems 的 setter 不编码
/// +（query 合法字符），但服务端按 form 语义把 + 解成空格，
/// rate=+10% / 书名含 + 都会被改义。参数拼接一律走这里：
/// 只留 RFC 3986 unreserved，其余百分号编码（+→%2B）。
extension URLComponents {
    static func strictQueryEncode(_ value: String) -> String {
        // 不能用 CharacterSet.alphanumerics：含中文等 Unicode
        // 字母不编码，塞进 percentEncodedQuery 会成非法 URL
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            + "abcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(
            withAllowedCharacters: allowed) ?? value
    }

    mutating func setStrictQueryItems(_ items: [URLQueryItem]) {
        percentEncodedQueryItems = items.map {
            URLQueryItem(
                name: Self.strictQueryEncode($0.name),
                value: $0.value.map(Self.strictQueryEncode))
        }
    }
}

/// 网络封面搜索结果（D-58）：缩略图网格点选，下载原图作封面。
struct CoverSearchResult: Identifiable, Equatable {
    var id: String
    var title: String
    var thumbnailURL: URL
    var imageURL: URL
    /// 来源名（Bing / 360 图片 / Openverse / Wikimedia
    /// Commons），UI 明示
    var source: String
}

enum CoverSearchError: LocalizedError {
    case emptyQuery
    case rateLimited(String)
    case http(Int, String)
    case noResults
    case imageTooLarge
    case notImage
    case network(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery: return "先填书名再搜封面"
        case .rateLimited(let source):
            return "\(source) 限流，请稍后再试"
        case .http(let code, let source):
            return "\(source) 返回 HTTP \(code)，搜图失败"
        case .noResults: return "没搜到图片，换个关键词试试"
        case .imageTooLarge: return "图片超过 10MB，已拒绝下载"
        case .notImage: return "下载到的不是可读图片，已拒绝"
        case .network(let message): return "网络失败：\(message)"
        }
    }
}

/// 网络搜图（D-58，D-59 换源）：免 key 多源顺序尝试——
/// Bing 图片搜索主源（2026-12-23 开发机实测《天道方程式》
/// 《斗破苍穹》《诡秘之主》均返回真封面），360 图片次源，
/// Openverse / Wikimedia Commons 兜底（CC 图库基本没有
/// 中文小说封面）。全源失败把各源原因一并报出，不假装
/// 搜到。Bing/360 是网页接口解析，页面改版可能失效，
/// 失败会如实报错并自动切下一源。
enum CoverSearchService {
    static let maxImageBytes = 10 * 1024 * 1024

    /// 关键词清洗（D-59）：去掉（校对）（完结）【精校】等
    /// 括号后缀与书名号，保留书名主体；清洗后为空回落原词。
    static func cleanedQuery(_ raw: String) -> String {
        var text = raw
        for pair in [("（", "）"), ("(", ")"), ("【", "】"),
                     ("[", "]"), ("《", "》")] {
            while let open = text.range(of: pair.0),
                  let close = text.range(
                    of: pair.1,
                    range: open.upperBound..<text.endIndex) {
                if pair.0 == "《" {
                    // 书名号只去符号保留书名
                    text.removeSubrange(close)
                    text.removeSubrange(open)
                } else {
                    text.removeSubrange(open.lowerBound..<close.upperBound)
                }
            }
        }
        let cleaned = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return cleaned.isEmpty
            ? raw.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleaned
    }

    /// 搜索词变体（D-59）：清洗后书名+「小说封面」优先，
    /// 再清洗词本身，最后原词重试；去重保序。
    static func queryVariants(_ raw: String) -> [String] {
        let original = raw.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let cleaned = cleanedQuery(raw)
        var variants: [String] = []
        for candidate in ["\(cleaned) 小说封面", cleaned, original]
        where !candidate.isEmpty && !variants.contains(candidate) {
            variants.append(candidate)
        }
        return variants
    }

    static func search(query rawQuery: String) async throws
        -> [CoverSearchResult] {
        let query = rawQuery.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw CoverSearchError.emptyQuery }
        var failures: [String] = []
        func note(_ message: String) {
            if !failures.contains(message) { failures.append(message) }
        }
        for variant in queryVariants(query) {
            try Task.checkCancellation()
            let sources: [(String, () async throws
                           -> [CoverSearchResult])] = [
                ("Bing", { try await searchBing(query: variant) }),
                ("360 图片", { try await searchSo360(query: variant) }),
                ("Openverse",
                 { try await searchOpenverse(query: variant) }),
                ("Wikimedia Commons",
                 { try await searchCommons(query: variant) }),
            ]
            for (name, run) in sources {
                do {
                    let results = try await run()
                    if !results.isEmpty { return results }
                    note("\(name) 无结果")
                } catch {
                    note(error.localizedDescription)
                }
            }
        }
        throw CoverSearchError.network(failures.joined(separator: "；"))
    }

    // MARK: Bing 图片搜索（网页解析，D-59 实测可用）

    static func bingURL(query: String) -> URL? {
        var components = URLComponents(
            string: "https://www.bing.com/images/search")
        components?.setStrictQueryItems([
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "form", value: "HDRSC2"),
            URLQueryItem(name: "count", value: "35"),
        ])
        return components?.url
    }

    private static func searchBing(query: String) async throws
        -> [CoverSearchResult] {
        guard let url = bingURL(query: query) else {
            throw CoverSearchError.network("搜索地址构造失败")
        }
        let data = try await fetch(url, source: "Bing",
                                   browserHeaders: true)
        return parseBing(String(decoding: data, as: UTF8.self))
    }

    /// 解析 Bing 结果页：每条结果的 m="{...}" JSON 属性含
    /// murl（原图）/turl（缩略图）/t（标题）。先整体反转义
    /// HTML 实体再逐块 JSON 解析，坏块跳过；http 原图升级
    /// https（ATS 拦明文，多数图床支持 https）。
    static func parseBing(_ html: String) -> [CoverSearchResult] {
        let unescaped = html
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
        guard let regex = try? NSRegularExpression(
            pattern: "\\bm=\"(\\{.*?\\})\"") else { return [] }
        let range = NSRange(unescaped.startIndex..., in: unescaped)
        var seen = Set<String>()
        var results: [CoverSearchResult] = []
        for match in regex.matches(in: unescaped, range: range) {
            guard let blobRange = Range(match.range(at: 1),
                                        in: unescaped),
                  let object = try? JSONSerialization.jsonObject(
                    with: Data(unescaped[blobRange].utf8)),
                  let dict = object as? [String: Any],
                  let rawImage = dict["murl"] as? String,
                  let image = upgradedURL(rawImage),
                  seen.insert(image.absoluteString).inserted
            else { continue }
            let thumbnail = (dict["turl"] as? String)
                .flatMap(upgradedURL) ?? image
            results.append(CoverSearchResult(
                id: "bing-\(image.absoluteString)",
                title: dict["t"] as? String ?? "",
                thumbnailURL: thumbnail, imageURL: image,
                source: "Bing"))
            if results.count >= 30 { break }
        }
        return results
    }

    // MARK: 360 图片（网页接口，D-59 实测可用）

    static func so360URL(query: String) -> URL? {
        var components = URLComponents(
            string: "https://image.so.com/j")
        components?.setStrictQueryItems([
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "src", value: "srp"),
            URLQueryItem(name: "pn", value: "1"),
        ])
        return components?.url
    }

    private static func searchSo360(query: String) async throws
        -> [CoverSearchResult] {
        guard let url = so360URL(query: query) else {
            throw CoverSearchError.network("搜索地址构造失败")
        }
        let data = try await fetch(url, source: "360 图片",
                                   browserHeaders: true)
        return parseSo360(data)
    }

    static func parseSo360(_ data: Data) -> [CoverSearchResult] {
        struct Response: Decodable {
            struct Item: Decodable {
                var id: String?
                var title: String?
                var img: String?
                var thumb: String?
            }
            var list: [Item]?
        }
        guard let response = try? JSONDecoder().decode(
            Response.self, from: data) else { return [] }
        var seen = Set<String>()
        return (response.list ?? []).compactMap { item in
            guard let rawImage = item.img,
                  let image = upgradedURL(rawImage),
                  seen.insert(image.absoluteString).inserted
            else { return nil }
            let thumbnail = item.thumb.flatMap(upgradedURL) ?? image
            return CoverSearchResult(
                id: "so360-\(item.id ?? image.absoluteString)",
                title: item.title ?? "",
                thumbnailURL: thumbnail, imageURL: image,
                source: "360 图片")
        }
    }

    /// http 图片地址升级 https；非 http(s) 返回 nil。
    static func upgradedURL(_ raw: String) -> URL? {
        guard var components = URLComponents(string: raw),
              components.scheme == "http"
                || components.scheme == "https" else { return nil }
        components.scheme = "https"
        return components.url
    }

    // MARK: Openverse

    static func openverseURL(query: String) -> URL? {
        var components = URLComponents(
            string: "https://api.openverse.org/v1/images/")
        components?.setStrictQueryItems([
            URLQueryItem(name: "q", value: query),
            // 匿名上限 20，超了返回 401（D-59 定案）
            URLQueryItem(name: "page_size", value: "20"),
            URLQueryItem(name: "fields",
                         value: "id,title,url,thumbnail"),
        ])
        return components?.url
    }

    private static func searchOpenverse(query: String) async throws
        -> [CoverSearchResult] {
        guard let url = openverseURL(query: query) else {
            throw CoverSearchError.network("搜索地址构造失败")
        }
        let data = try await fetch(url, source: "Openverse")
        return parseOpenverse(data)
    }

    static func parseOpenverse(_ data: Data) -> [CoverSearchResult] {
        struct Response: Decodable {
            struct Item: Decodable {
                var id: String?
                var title: String?
                var url: String?
                var thumbnail: String?
            }
            var results: [Item]?
        }
        guard let response = try? JSONDecoder().decode(
            Response.self, from: data) else { return [] }
        return (response.results ?? []).compactMap { item in
            guard let image = item.url.flatMap(upgradedURL)
            else { return nil }
            let thumbnail = item.thumbnail.flatMap(upgradedURL)
                ?? image
            return CoverSearchResult(
                id: "openverse-\(item.id ?? image.absoluteString)",
                title: item.title ?? "",
                thumbnailURL: thumbnail, imageURL: image,
                source: "Openverse")
        }
    }

    // MARK: Wikimedia Commons

    static func commonsURL(query: String) -> URL? {
        var components = URLComponents(
            string: "https://commons.wikimedia.org/w/api.php")
        components?.setStrictQueryItems([
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch",
                         value: "filetype:bitmap \(query)"),
            URLQueryItem(name: "gsrnamespace", value: "6"),
            URLQueryItem(name: "gsrlimit", value: "30"),
            URLQueryItem(name: "prop", value: "imageinfo"),
            URLQueryItem(name: "iiprop", value: "url|mime"),
            URLQueryItem(name: "iiurlwidth", value: "300"),
        ])
        return components?.url
    }

    private static func searchCommons(query: String) async throws
        -> [CoverSearchResult] {
        guard let url = commonsURL(query: query) else {
            throw CoverSearchError.network("搜索地址构造失败")
        }
        let data = try await fetch(url, source: "Wikimedia Commons")
        return parseCommons(data)
    }

    static func parseCommons(_ data: Data) -> [CoverSearchResult] {
        struct Response: Decodable {
            struct Query: Decodable {
                struct Page: Decodable {
                    struct ImageInfo: Decodable {
                        var url: String?
                        var thumburl: String?
                        var mime: String?
                    }
                    var pageid: Int?
                    var title: String?
                    var imageinfo: [ImageInfo]?
                }
                var pages: [String: Page]?
            }
            var query: Query?
        }
        guard let response = try? JSONDecoder().decode(
            Response.self, from: data),
              let pages = response.query?.pages else { return [] }
        return pages.values.compactMap { page in
            guard let info = page.imageinfo?.first,
                  info.mime?.hasPrefix("image/") == true,
                  let image = info.url.flatMap(upgradedURL)
            else { return nil }
            let thumbnail = info.thumburl.flatMap(upgradedURL)
                ?? image
            let title = (page.title ?? "")
                .replacingOccurrences(of: "File:", with: "")
            return CoverSearchResult(
                id: "commons-\(page.pageid ?? 0)-\(image.absoluteString)",
                title: title, thumbnailURL: thumbnail,
                imageURL: image, source: "Wikimedia Commons")
        }
    }

    // MARK: 下载与校验

    /// 流式下载带硬上限（审计 D-61）：旧实现 data(for:) 全量
    /// 载入后才查 10MB，超大文件先把内存吃满上限形同虚设。
    /// 逐字节累积、超限立即断开。累积判定抽纯函数可单测。
    static func cappedAppend(_ data: inout Data, byte: UInt8,
                             limit: Int) -> Bool {
        guard data.count < limit else { return false }
        data.append(byte)
        return true
    }

    private static func fetch(_ url: URL, source: String,
                              browserHeaders: Bool = false,
                              limit: Int = 5 * 1024 * 1024)
        async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if browserHeaders {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like "
                + "Mac OS X) AppleWebKit/605.1.15 (KHTML, like "
                + "Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent")
            request.setValue("zh-CN,zh;q=0.9",
                             forHTTPHeaderField: "Accept-Language")
        } else {
            request.setValue("NovelReader/0.9 (personal ebook reader)",
                             forHTTPHeaderField: "User-Agent")
        }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(
                for: request)
        } catch {
            throw CoverSearchError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 {
                throw CoverSearchError.rateLimited(source)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw CoverSearchError.http(http.statusCode, source)
            }
            if http.expectedContentLength > Int64(limit) {
                throw source == "图片下载"
                    ? CoverSearchError.imageTooLarge
                    : CoverSearchError.network("\(source) 返回内容过大")
            }
        }
        var data = Data()
        data.reserveCapacity(min(limit, 256 * 1024))
        do {
            for try await byte in bytes {
                guard cappedAppend(&data, byte: byte,
                                   limit: limit) else {
                    throw source == "图片下载"
                        ? CoverSearchError.imageTooLarge
                        : CoverSearchError.network(
                            "\(source) 返回内容过大")
                }
            }
        } catch let error as CoverSearchError {
            throw error
        } catch {
            throw CoverSearchError.network(error.localizedDescription)
        }
        return data
    }

    /// 下载封面原图：大小上限 + 魔数判图片格式，双重校验。
    static func downloadCover(from url: URL) async throws -> Data {
        // http 原图升级 https 再下（ATS 拦明文）
        let target = upgradedURL(url.absoluteString) ?? url
        let data = try await fetch(target, source: "图片下载",
                                   browserHeaders: true,
                                   limit: maxImageBytes)
        guard isImageData(data) else {
            throw CoverSearchError.notImage
        }
        return data
    }

    /// 魔数判 JPEG/PNG/GIF/WebP/HEIC/BMP，不信扩展名与
    /// Content-Type（下载源不可控）。
    static func isImageData(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        guard bytes.count >= 4 else { return false }
        if bytes[0] == 0xFF, bytes[1] == 0xD8 { return true } // JPEG
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        if bytes.starts(with: [0x47, 0x49, 0x46, 0x38]) { return true }
        if bytes.count >= 12,
           bytes[0..<4].elementsEqual([0x52, 0x49, 0x46, 0x46]),
           bytes[8..<12].elementsEqual([0x57, 0x45, 0x42, 0x50]) {
            return true // WebP
        }
        if bytes.count >= 12,
           bytes[4..<8].elementsEqual([0x66, 0x74, 0x79, 0x70]) {
            return true // HEIC/AVIF ftyp
        }
        if bytes.starts(with: [0x42, 0x4D]) { return true } // BMP
        return false
    }
}

/// 封面裁剪几何（D-58）：固定封面宽高比框内拖动/缩放，
/// 换算回原图坐标裁剪矩形。纯逻辑可单测。
enum CoverCropLogic {
    /// 封面宽高比（与书架 84:118 预览一致）
    static let aspect: CGFloat = 84.0 / 118.0

    /// 显示缩放：图片以 scaledToFill 铺满裁剪框再乘用户缩放
    static func displayScale(imageSize: CGSize, frameSize: CGSize,
                             zoom: CGFloat) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return max(frameSize.width / imageSize.width,
                   frameSize.height / imageSize.height) * max(zoom, 1)
    }

    /// 偏移钳制：图片边缘不进框内（不露白）
    static func clampedOffset(_ offset: CGSize, imageSize: CGSize,
                              frameSize: CGSize,
                              zoom: CGFloat) -> CGSize {
        let scale = displayScale(imageSize: imageSize,
                                 frameSize: frameSize, zoom: zoom)
        let maxX = max(0, (imageSize.width * scale - frameSize.width) / 2)
        let maxY = max(0, (imageSize.height * scale - frameSize.height) / 2)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY))
    }

    /// 裁剪矩形（原图坐标）：框内可见区域
    static func cropRect(imageSize: CGSize, frameSize: CGSize,
                         zoom: CGFloat, offset: CGSize) -> CGRect {
        let scale = displayScale(imageSize: imageSize,
                                 frameSize: frameSize, zoom: zoom)
        let clamped = clampedOffset(offset, imageSize: imageSize,
                                    frameSize: frameSize, zoom: zoom)
        let visibleWidth = frameSize.width / scale
        let visibleHeight = frameSize.height / scale
        let centerX = imageSize.width / 2 - clamped.width / scale
        let centerY = imageSize.height / 2 - clamped.height / scale
        let originX = min(max(centerX - visibleWidth / 2, 0),
                          max(imageSize.width - visibleWidth, 0))
        let originY = min(max(centerY - visibleHeight / 2, 0),
                          max(imageSize.height - visibleHeight, 0))
        return CGRect(x: originX, y: originY,
                      width: min(visibleWidth, imageSize.width),
                      height: min(visibleHeight, imageSize.height))
    }
}
