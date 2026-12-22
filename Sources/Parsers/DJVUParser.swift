import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// DJVU 解析（文本层 TXTa/TXTz + 页面图像 JB2/IW44，D-16/D-24/D-25）。
///
/// 结构：AT&TFORM + DJVU（单页）/ DJVM（多页，DIRM 目录定页序与组件
/// ID）/ DJVI（共享组件，页以 INCL 引用其 Djbz 字典）。每页一章：
/// 文本层段落与页面图并存（Chapter.paragraphs + imageNames），阅读页
/// 可切换文本/页面图，朗读走段落。纯图像页只有页面图，纯文本页只有
/// 段落，两者皆无明确报错。
///
/// 页面合成（MRC 三层）：Sjbz 掩膜决定取前景（FGbz 逐 blit 色 /
/// FG44 前景层 / 默认黑）还是背景（BG44 / 默认白）；FG/BG 层常为
/// 低分辨率，双线性放大到画布（INFO 尺寸，缺失时取掩膜/BG 尺寸）；
/// INFO 旋转标志（6=逆时针90°/2=180°/5=顺时针90°）在合成后应用。
/// gamma 不校正（ddjvu 默认 PPM 输出与 IW44 原始像素逐字节一致，
/// 本实现与之对齐）。合成结果以 PNG 写 workDir/pages/。
///
/// BGjp/FGjp（JPEG 层）、Smmr（G4 传真掩膜）暂不支持：该页若还有
/// 文本层或可渲染层，保留可读部分；若整页只靠不支持层且无文本，
/// 抛 unsupportedFeature 写明层名，不假装渲染。indirect 文档（组件
/// 在外部文件）明确报错。图像解码失败同理：有文本保留文本，无文本
/// 抛错不出空白页。
enum DJVUParser {
    static func parse(url: URL, workDir: URL, fallbackTitle: String? = nil) throws -> ParsedBook {
        let bytes = [UInt8](try Data(contentsOf: url))
        guard bytes.count >= 16, ByteReader.ascii(bytes, 0, 8) == "AT&TFORM" else {
            throw ParseError.corrupt("不是 DJVU 文件（AT&TFORM 签名不匹配）")
        }
        let formType = ByteReader.ascii(bytes, 12, 4)
        var components: [Component] = []
        var directory: [DirectoryEntry] = []
        switch formType {
        case "DJVU":
            components = [Component(id: "", title: nil, type: 1,
                                    chunks: chunkList(bytes, start: 16, end: bytes.count))]
        case "DJVM":
            let top = chunkList(bytes, start: 16, end: bytes.count)
            if let dirm = top.first(where: { $0.id == "DIRM" }) {
                directory = try parseDirectory(dirm.data)
            }
            // 组件 FORM 按文件内出现序收集；DIRM 给出 ID/类型/页序，
            // 以 offsets 定位（bundled），对不上时退回出现序配对。
            var forms: [(offset: Int, type: String, chunks: [Chunk])] = []
            var pos = 16
            while pos + 8 <= bytes.count {
                let id = ByteReader.ascii(bytes, pos, 4)
                let size = ByteReader.u32be(bytes, pos + 4)
                let dataStart = pos + 8
                let dataEnd = min(dataStart + size, bytes.count)
                if id == "FORM", dataEnd - dataStart >= 4 {
                    forms.append((pos, ByteReader.ascii(bytes, dataStart, 4),
                                  chunkList(bytes, start: dataStart + 4, end: dataEnd)))
                }
                pos = dataEnd + (size % 2)
            }
            if directory.isEmpty {
                components = forms.map {
                    Component(id: "", title: nil,
                              type: $0.type == "DJVU" ? 1 : 0, chunks: $0.chunks)
                }
            } else {
                for entry in directory {
                    guard let form = forms.first(where: { $0.offset == entry.offset })
                            ?? forms.dropFirst(components.count).first else {
                        throw ParseError.corrupt("DJVU DIRM 指向的组件缺失（\(entry.id)）")
                    }
                    components.append(Component(id: entry.id, title: entry.title,
                                                type: entry.type, chunks: form.chunks))
                }
            }
        default:
            throw ParseError.corrupt("不是 DJVU 文件（FORM 类型 \(formType) 不识别）")
        }

        // 共享字典：DJVI 组件内的 Djbz 按组件 ID 索引，页 INCL 引用
        var sharedDictionaries: [String: JB2Dictionary] = [:]
        for component in components where component.type != 1 {
            if let djbz = component.chunks.first(where: { $0.id == "Djbz" }) {
                sharedDictionaries[component.id] =
                    try JB2Decoder.decodeDictionary(djbz.data)
            }
        }

        let pages = components.filter { $0.type == 1 }
        guard !pages.isEmpty else { throw ParseError.emptyContent }
        let pagesDir = workDir.appendingPathComponent("pages", isDirectory: true)
        var chapters: [Chapter] = []
        for (pageIndex, page) in pages.enumerated() {
            let chapter = try parsePage(page, pageIndex: pageIndex,
                                        sharedDictionaries: sharedDictionaries,
                                        pagesDir: pagesDir)
            chapters.append(chapter)
        }
        guard chapters.contains(where: { !$0.paragraphs.isEmpty || !$0.imageNames.isEmpty })
        else { throw ParseError.emptyContent }
        // 章节序号与标题在过滤空页后重排（空页不占章）
        var result: [Chapter] = []
        for chapter in chapters
        where !chapter.paragraphs.isEmpty || !chapter.imageNames.isEmpty {
            var c = chapter
            c.index = result.count
            if c.title.isEmpty { c.title = "第 \(result.count + 1) 页" }
            result.append(c)
        }
        return ParsedBook(title: (fallbackTitle ?? BookParser.fallbackTitle(url)), author: "",
                          chapters: result)
    }

    /// 无 workDir 的入口（测试/文本场景）：页面图写临时目录
    static func parse(url: URL) throws -> ParsedBook {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("djvu-\(UUID().uuidString)", isDirectory: true)
        return try parse(url: url, workDir: workDir)
    }

    // MARK: - 单页

    private static func parsePage(_ page: Component, pageIndex: Int,
                                  sharedDictionaries: [String: JB2Dictionary],
                                  pagesDir: URL) throws -> Chapter {
        var info: (width: Int, height: Int, rotation: Int)?
        var text: String?
        var sjbz: [UInt8]?
        var localDictionary: [UInt8]?
        var inclIDs: [String] = []
        var fgbz: [UInt8]?
        var bg44: [[UInt8]] = []
        var fg44: [[UInt8]] = []
        var unsupportedLayers: [String] = []
        for chunk in page.chunks {
            switch chunk.id {
            case "INFO":
                if chunk.data.count >= 4 {
                    let w = (Int(chunk.data[0]) << 8) | Int(chunk.data[1])
                    let h = (Int(chunk.data[2]) << 8) | Int(chunk.data[3])
                    let rotation = chunk.data.count >= 10 ? Int(chunk.data[9]) & 7 : 1
                    if w > 0, h > 0 { info = (w, h, rotation) }
                }
            case "TXTa":
                if let t = extractText(chunk.data, strict: false) { text = t }
            case "TXTz":
                let decoded = try BZZDecoder.decode(chunk.data)
                guard let t = extractText(decoded, strict: true) else {
                    throw ParseError.corrupt("DJVU TXTz 文本层结构损坏（长度头或 UTF-8 校验不过）")
                }
                text = t
            case "Sjbz": sjbz = chunk.data
            case "Djbz": localDictionary = chunk.data
            case "INCL":
                inclIDs.append(String(bytes: chunk.data, encoding: .utf8) ?? "")
            case "FGbz": fgbz = chunk.data
            case "BG44": bg44.append(chunk.data)
            case "FG44": fg44.append(chunk.data)
            case "BGjp", "FGjp", "Smmr":
                unsupportedLayers.append(chunk.id)
            default:
                break // ANTz/ANTa/NAVM/THUM 等忽略
            }
        }

        let paragraphs: [String] = (text ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var imageNames: [String] = []
        var imageError: Error?
        if sjbz != nil || !bg44.isEmpty || !fg44.isEmpty {
            do {
                let rgb = try renderPage(info: info, sjbz: sjbz,
                                         localDictionary: localDictionary,
                                         inclIDs: inclIDs,
                                         sharedDictionaries: sharedDictionaries,
                                         fgbz: fgbz, bg44: bg44, fg44: fg44)
                try FileManager.default.createDirectory(
                    at: pagesDir, withIntermediateDirectories: true)
                let name = String(format: "%04d.png", pageIndex)
                try PNGWriter.write(rgb: rgb.pixels, width: rgb.width,
                                    height: rgb.height,
                                    to: pagesDir.appendingPathComponent(name))
                imageNames = [name]
            } catch {
                imageError = error
            }
        }
        if paragraphs.isEmpty, imageNames.isEmpty {
            if let layer = unsupportedLayers.first {
                throw ParseError.unsupportedFeature(
                    "该 DJVU 页使用 \(layer) 层（\(layer == "Smmr" ? "G4 传真掩膜" : "JPEG 层")），暂不支持渲染且无文本层（可先转 PDF/CBZ 再导入）")
            }
            if let imageError { throw imageError }
            // 空白页：返回空章，调用方过滤
        }
        return Chapter(index: pageIndex, title: page.title ?? "",
                       paragraphs: paragraphs, imageNames: imageNames)
    }

    /// MRC 合成：掩膜选前景/背景，层双线性放大，旋转后输出 RGB。
    private static func renderPage(
        info: (width: Int, height: Int, rotation: Int)?,
        sjbz: [UInt8]?, localDictionary: [UInt8]?, inclIDs: [String],
        sharedDictionaries: [String: JB2Dictionary],
        fgbz: [UInt8]?, bg44: [[UInt8]], fg44: [[UInt8]]
    ) throws -> (width: Int, height: Int, pixels: [UInt8]) {
        var mask: JB2Mask?
        var blits: [JB2Blit] = []
        var symbols: [(width: Int, height: Int, bits: [UInt8])] = []
        if let sjbz {
            var dictionary: JB2Dictionary?
            if let localDictionary {
                dictionary = try JB2Decoder.decodeDictionary(localDictionary)
            } else {
                for id in inclIDs {
                    if let shared = sharedDictionaries[id] {
                        dictionary = shared
                        break
                    }
                }
            }
            let decoded = try JB2Decoder.decodeMask(sjbz: sjbz, dictionary: dictionary)
            mask = decoded.mask
            blits = decoded.blits
            symbols = decoded.symbols
        }
        let background = bg44.isEmpty ? nil : try IW44Decoder.decode(chunks: bg44)
        let foreground = fg44.isEmpty ? nil : try IW44Decoder.decode(chunks: fg44)

        let width = info?.width ?? mask?.width ?? background?.width ?? foreground?.width ?? 0
        let height = info?.height ?? mask?.height ?? background?.height ?? foreground?.height ?? 0
        guard width > 0, height > 0, width * height <= 64 * 1024 * 1024 else {
            throw ParseError.corrupt("DJVU 页面尺寸异常（\(width)×\(height)）")
        }

        // FGbz 逐 blit 色：先铺背景，再按 blit 顺序上色（与掩膜绘制同序）
        var paletteColors: [UInt32]?
        if let fgbz, mask != nil {
            // 对应个数对不上时 oracle 忽略调色板：降级默认黑，不整页失败
            paletteColors = try? JB2Decoder.decodeForegroundColors(
                fgbz, blitCount: blits.count) ?? nil
        }

        var pixels = [UInt8](repeating: 255, count: width * height * 3)
        if let background {
            for y in 0..<height {
                for x in 0..<width {
                    let c = sample(background, canvasX: x, canvasY: y,
                                   canvasWidth: width, canvasHeight: height)
                    let o = (y * width + x) * 3
                    pixels[o] = c.0; pixels[o + 1] = c.1; pixels[o + 2] = c.2
                }
            }
        }
        if let mask {
            // 掩膜与画布同尺寸为常态；不同则按比例最近邻映射
            func maskBit(_ x: Int, _ y: Int) -> Bool {
                let mx = mask.width == width ? x : x * mask.width / width
                let my = mask.height == height ? y : y * mask.height / height
                return mask.bits[my * mask.width + mx] != 0
            }
            if let paletteColors, !paletteColors.isEmpty {
                // 逐 blit 上色：单元素为整页单色
                for (i, blit) in blits.enumerated() {
                    let color = paletteColors.count == 1
                        ? paletteColors[0] : paletteColors[i]
                    let r = UInt8((color >> 16) & 0xFF)
                    let g = UInt8((color >> 8) & 0xFF)
                    let b = UInt8(color & 0xFF)
                    let symbol = symbols[blit.symbol]
                    for sy in 0..<symbol.height {
                        for sx in 0..<symbol.width
                        where symbol.bits[sy * symbol.width + sx] != 0 {
                            let x = blit.x + sx, y = blit.y + sy
                            guard x >= 0, x < width, y >= 0, y < height else { continue }
                            let o = (y * width + x) * 3
                            pixels[o] = r; pixels[o + 1] = g; pixels[o + 2] = b
                        }
                    }
                }
            } else {
                for y in 0..<height {
                    for x in 0..<width where maskBit(x, y) {
                        let c = foreground.map {
                            sample($0, canvasX: x, canvasY: y,
                                   canvasWidth: width, canvasHeight: height)
                        } ?? (0, 0, 0)
                        let o = (y * width + x) * 3
                        pixels[o] = c.0; pixels[o + 1] = c.1; pixels[o + 2] = c.2
                    }
                }
            }
        }
        return rotate(pixels, width: width, height: height,
                      rotation: info?.rotation ?? 1)
    }

    /// 双线性采样 IW44 层（灰度展开为 RGB）到画布坐标
    private static func sample(_ image: IW44Image, canvasX: Int, canvasY: Int,
                               canvasWidth: Int, canvasHeight: Int)
        -> (UInt8, UInt8, UInt8) {
        func pixel(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let cx = min(max(x, 0), image.width - 1)
            let cy = min(max(y, 0), image.height - 1)
            if image.isColor {
                let o = (cy * image.width + cx) * 3
                return (Double(image.pixels[o]), Double(image.pixels[o + 1]),
                        Double(image.pixels[o + 2]))
            }
            let v = Double(image.pixels[cy * image.width + cx])
            return (v, v, v)
        }
        if image.width == canvasWidth, image.height == canvasHeight {
            let p = pixel(canvasX, canvasY)
            return (UInt8(p.0), UInt8(p.1), UInt8(p.2))
        }
        let fx = (Double(canvasX) + 0.5) * Double(image.width) / Double(canvasWidth) - 0.5
        let fy = (Double(canvasY) + 0.5) * Double(image.height) / Double(canvasHeight) - 0.5
        let x0 = Int(floor(fx)), y0 = Int(floor(fy))
        let tx = fx - Double(x0), ty = fy - Double(y0)
        let p00 = pixel(x0, y0), p10 = pixel(x0 + 1, y0)
        let p01 = pixel(x0, y0 + 1), p11 = pixel(x0 + 1, y0 + 1)
        func mix(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> UInt8 {
            let v = a * (1 - tx) * (1 - ty) + b * tx * (1 - ty)
                + c * (1 - tx) * ty + d * tx * ty
            return UInt8(min(255, max(0, v.rounded())))
        }
        return (mix(p00.0, p10.0, p01.0, p11.0),
                mix(p00.1, p10.1, p01.1, p11.1),
                mix(p00.2, p10.2, p01.2, p11.2))
    }

    /// INFO 旋转：6=逆时针 90°，2=180°，5=顺时针 90°，其余不旋转
    private static func rotate(_ pixels: [UInt8], width: Int, height: Int,
                               rotation: Int)
        -> (width: Int, height: Int, pixels: [UInt8]) {
        switch rotation {
        case 6, 5:
            var out = [UInt8](repeating: 0, count: pixels.count)
            for y in 0..<height {
                for x in 0..<width {
                    let (nx, ny) = rotation == 6
                        ? (y, width - 1 - x) : (height - 1 - y, x)
                    let s = (y * width + x) * 3
                    let d = (ny * height + nx) * 3
                    out[d] = pixels[s]; out[d + 1] = pixels[s + 1]; out[d + 2] = pixels[s + 2]
                }
            }
            return (height, width, out)
        case 2:
            var out = [UInt8](repeating: 0, count: pixels.count)
            for i in 0..<(width * height) {
                let s = i * 3
                let d = (width * height - 1 - i) * 3
                out[d] = pixels[s]; out[d + 1] = pixels[s + 1]; out[d + 2] = pixels[s + 2]
            }
            return (width, height, out)
        default:
            return (width, height, pixels)
        }
    }

    // MARK: - 结构

    private struct Chunk {
        let id: String
        let data: [UInt8]
    }

    private struct Component {
        let id: String
        let title: String?
        let type: Int // DIRM 类型：0 共享 / 1 页 / 2 缩略图 / 3 共享注释
        let chunks: [Chunk]
    }

    private struct DirectoryEntry {
        let offset: Int
        let type: Int
        let id: String
        let title: String?
    }

    private static func chunkList(_ bytes: [UInt8], start: Int, end: Int) -> [Chunk] {
        var result: [Chunk] = []
        var pos = start
        while pos + 8 <= end {
            let id = ByteReader.ascii(bytes, pos, 4)
            let size = ByteReader.u32be(bytes, pos + 4)
            let dataStart = pos + 8
            let dataEnd = min(dataStart + size, end)
            guard size >= 0, dataStart <= dataEnd else { break }
            result.append(Chunk(id: id, data: Array(bytes[dataStart..<dataEnd])))
            pos = dataEnd + (size % 2)
        }
        return result
    }

    /// DIRM：flags(1) + nfiles(u16be) + offsets(u32be×n，bundled) +
    /// BZZ 压缩的 sizes(u24be×n) + flags(n) + ID/名/标题字符串。
    private static func parseDirectory(_ dirm: [UInt8]) throws -> [DirectoryEntry] {
        guard dirm.count >= 3 else { throw ParseError.corrupt("DJVU DIRM 过短") }
        let bundled = dirm[0] & 0x80 != 0
        guard bundled else {
            throw ParseError.unsupportedFeature(
                "该 DJVU 为 indirect 文档（页面在外部文件），暂不支持（请用 djvm 打包为单文件后导入）")
        }
        let nfiles = (Int(dirm[1]) << 8) | Int(dirm[2])
        guard nfiles > 0, nfiles <= 100_000, dirm.count >= 3 + 4 * nfiles else {
            throw ParseError.corrupt("DJVU DIRM 组件数异常")
        }
        var offsets: [Int] = []
        for i in 0..<nfiles {
            offsets.append(ByteReader.u32be(dirm, 3 + 4 * i))
        }
        let decoded = try BZZDecoder.decode(Array(dirm[(3 + 4 * nfiles)...]))
        guard decoded.count >= 4 * nfiles else {
            throw ParseError.corrupt("DJVU DIRM 目录解压后过短")
        }
        let flagsStart = 3 * nfiles
        var pos = 4 * nfiles
        func nextString() -> String? {
            var end = pos
            while end < decoded.count, decoded[end] != 0 { end += 1 }
            guard end < decoded.count else { return nil }
            let s = String(bytes: Array(decoded[pos..<end]), encoding: .utf8) ?? ""
            pos = end + 1
            return s
        }
        var entries: [DirectoryEntry] = []
        for i in 0..<nfiles {
            let flags = decoded[flagsStart + i]
            guard let id = nextString() else {
                throw ParseError.corrupt("DJVU DIRM 字符串截断")
            }
            var title: String?
            if flags & 0x80 != 0 { _ = nextString() } // name（拆分用文件名）
            if flags & 0x40 != 0 { title = nextString() }
            entries.append(DirectoryEntry(offset: offsets[i],
                                          type: Int(flags & 0x3F),
                                          id: id, title: title))
        }
        return entries
    }

    /// 文本层结构 [u24be 文本长][UTF-8 文本][version][zone 树] 取文本段。
    /// strict（TXTz 解压后）：长度头必须对得上、文本须合法 UTF-8 且可打印
    /// 比例达标，否则返回 nil 由调用方报错；TXTa 宽松：长度头对不上退回整块解码。
    private static func extractText(_ slice: [UInt8], strict: Bool) -> String? {
        var textBytes = slice
        if slice.count >= 3 {
            let textLength = (Int(slice[0]) << 16) | (Int(slice[1]) << 8) | Int(slice[2])
            if textLength > 0, 3 + textLength <= slice.count {
                textBytes = Array(slice[3..<(3 + textLength)])
            } else if strict {
                return nil
            }
        } else if strict {
            return nil
        }
        // 版面分隔符（列 0x0B / 页 0x0C / 区域 0x1D / 段落 0x1F）统一为换行再分段
        for i in textBytes.indices
        where textBytes[i] == 0x0B || textBytes[i] == 0x0C
            || textBytes[i] == 0x1D || textBytes[i] == 0x1F {
            textBytes[i] = 0x0A
        }
        if strict {
            guard let text = String(bytes: textBytes, encoding: .utf8) else { return nil }
            let scalars = Array(text.unicodeScalars)
            guard !scalars.isEmpty else { return nil }
            let printable = scalars.filter {
                $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
            }.count
            guard Double(printable) / Double(scalars.count) >= 0.9 else { return nil }
            return text
        }
        return TXTParser.decode(Data(textBytes))
    }
}

/// RGB 像素写 PNG（ImageIO），供 DJVU 页面图落 pages/ 走 CBZ 图片路
enum PNGWriter {
    static func write(rgb: [UInt8], width: Int, height: Int, to url: URL) throws {
        guard rgb.count == width * height * 3, width > 0, height > 0 else {
            throw ParseError.corrupt("页面图像素数与尺寸不符")
        }
        let data = Data(rgb)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                bytesPerRow: width * 3,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw ParseError.corrupt("页面图 PNG 编码失败")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ParseError.corrupt("页面图 PNG 写入失败")
        }
    }
}
