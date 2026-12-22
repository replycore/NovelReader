import Foundation

/// 网络封面搜索结果（D-58）：缩略图网格点选，下载原图作封面。
struct CoverSearchResult: Identifiable, Equatable {
    var id: String
    var title: String
    var thumbnailURL: URL
    var imageURL: URL
    /// 来源名（Openverse / Wikimedia Commons），UI 明示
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

/// 网络搜图（D-58）：公开免 key 接口双源——Openverse 主源
/// （CC 图片聚合），失败/限流时 Wikimedia Commons 备源；
/// 双源都失败把两边原因一并报出，不假装搜到。共享出口
/// IP 可能被限流，真机直连一般正常。
enum CoverSearchService {
    static let maxImageBytes = 10 * 1024 * 1024

    static func search(query rawQuery: String) async throws
        -> [CoverSearchResult] {
        let query = rawQuery.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw CoverSearchError.emptyQuery }
        var failures: [String] = []
        do {
            let results = try await searchOpenverse(query: query)
            if !results.isEmpty { return results }
            failures.append("Openverse 无结果")
        } catch {
            failures.append(error.localizedDescription)
        }
        do {
            let results = try await searchCommons(query: query)
            if !results.isEmpty { return results }
            failures.append("Wikimedia Commons 无结果")
        } catch {
            failures.append(error.localizedDescription)
        }
        throw CoverSearchError.network(failures.joined(separator: "；"))
    }

    // MARK: Openverse

    static func openverseURL(query: String) -> URL? {
        var components = URLComponents(
            string: "https://api.openverse.org/v1/images/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "page_size", value: "30"),
            URLQueryItem(name: "fields",
                         value: "id,title,url,thumbnail"),
        ]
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
            guard let image = item.url.flatMap(URL.init(string:)),
                  image.scheme == "https" || image.scheme == "http"
            else { return nil }
            let thumbnail = item.thumbnail.flatMap(URL.init(string:))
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
        components?.queryItems = [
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
        ]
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
                  let image = info.url.flatMap(URL.init(string:))
            else { return nil }
            let thumbnail = info.thumburl.flatMap(URL.init(string:))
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

    private static func fetch(_ url: URL, source: String) async throws
        -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("NovelReader/0.9 (personal ebook reader)",
                         forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(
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
        }
        return data
    }

    /// 下载封面原图：大小上限 + 魔数判图片格式，双重校验。
    static func downloadCover(from url: URL) async throws -> Data {
        let data = try await fetch(url, source: "图片下载")
        guard data.count <= maxImageBytes else {
            throw CoverSearchError.imageTooLarge
        }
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
