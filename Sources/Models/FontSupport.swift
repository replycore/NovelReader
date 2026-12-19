import CoreText
import SwiftUI
import UIKit

/// 内置中文字体支持（D-41 字体无效根因修复）。
///
/// 根因：宋体-简（Songti SC）/楷体-简（Kaiti SC）/圆体-简
/// （Yuanti SC）在 iOS 上是 Apple「可下载字体」，不预装；
/// PostScript 名本身正确，但未下载时 UIFont(name:) 返回 nil，
/// 旧代码静默回退系统黑体，于是选楷体正文仍是黑体样。
/// 黑体走系统字体（苹方）始终可用。
/// 修法：选中未下载字体时经 CoreText 按需下载
/// （CTFontDescriptorMatchFontDescriptorsWithProgressHandler，
/// Apple 官方 downloadable fonts 路径），下载中/失败在 Aa
/// 面板明示，不再静默冒充。
extension ReaderFont {
    /// 该字体+字重对应的 PostScript 名；黑体为系统字体返回 nil。
    /// 字面映射（系统无对应字重面时取最接近面，Aa 面板有说明）：
    /// 宋体 Light/Regular/Bold/Black 四面齐全（中=Bold 面）；
    /// 楷体无 Light 面（细=Regular），中=Bold、粗=Black；
    /// 圆体 Light/Regular/Bold 三面（粗=Bold）。
    func postScriptName(weight: ReaderFontWeight) -> String? {
        switch self {
        case .hei:
            return nil
        case .song:
            switch weight {
            case .light: return "STSongti-SC-Light"
            case .regular: return "STSongti-SC-Regular"
            case .medium: return "STSongti-SC-Bold"
            case .bold: return "STSongti-SC-Black"
            }
        case .kai:
            switch weight {
            case .light, .regular: return "STKaiti-SC-Regular"
            case .medium: return "STKaiti-SC-Bold"
            case .bold: return "STKaiti-SC-Black"
            }
        case .yuan:
            switch weight {
            case .light: return "STYuanti-SC-Light"
            case .regular: return "STYuanti-SC-Regular"
            case .medium, .bold: return "STYuanti-SC-Bold"
            }
        }
    }

    /// 字重面是否与所选字重完全对应（否时 Aa 面板标注）
    func hasExactWeightFace(_ weight: ReaderFontWeight) -> Bool {
        switch (self, weight) {
        case (.kai, .light), (.kai, .medium), (.song, .medium),
             (.yuan, .medium), (.yuan, .bold):
            return false
        default:
            return true
        }
    }

    /// 当前是否已可直接渲染（已下载/预装）
    func isAvailable(weight: ReaderFontWeight) -> Bool {
        guard let name = postScriptName(weight: weight) else { return true }
        return UIFont(name: name, size: 12) != nil
    }
}

/// 可下载字体按需下载管理：状态按 PostScript 名记，
/// Aa 面板与阅读页共用同一实例观察下载完成自动刷新。
@MainActor
final class FontDownloadManager: ObservableObject {
    static let shared = FontDownloadManager()

    enum State: Equatable {
        case downloading
        case failed
    }

    @Published private(set) var states: [String: State] = [:]

    func state(for postScriptName: String) -> State? { states[postScriptName] }

    /// 未下载则发起下载；已可用或正在下载直接返回。
    /// 失败记 .failed 供 UI 明示并可重试（再次调用即重试）。
    func ensureDownloaded(postScriptName: String) {
        guard UIFont(name: postScriptName, size: 12) == nil else {
            states[postScriptName] = nil
            return
        }
        guard states[postScriptName] != .downloading else { return }
        states[postScriptName] = .downloading
        let attributes = [kCTFontNameAttribute: postScriptName] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes)
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(
            [descriptor] as CFArray, nil
        ) { [weak self] progressState, _ in
            switch progressState {
            case .didFinish:
                Task { @MainActor in
                    guard let self else { return }
                    // 下载流程结束仍取不到字体 = 该面不可得，明示失败
                    self.states[postScriptName] =
                        UIFont(name: postScriptName, size: 12) == nil ? .failed : nil
                }
            case .didFailWithError:
                Task { @MainActor in
                    self?.states[postScriptName] = .failed
                }
            default:
                break
            }
            return true
        }
    }
}

enum ReaderFontResolver {
    /// 正文 UIFont：自定义导入字体优先，其次内置字体对应字重面；
    /// 未下载完成前暂回退系统字体（Aa 面板同时明示下载状态，
    /// 下载完成后状态变化触发重渲染换真字体）。
    static func uiFont(settings: ReaderSettings) -> UIFont {
        let size = CGFloat(settings.fontSize)
        if let name = settings.customFontName,
           let font = UIFont(name: name, size: size) {
            return font
        }
        if let name = settings.font.postScriptName(weight: settings.fontWeight),
           let font = UIFont(name: name, size: size) {
            return font
        }
        let weight: UIFont.Weight
        switch settings.fontWeight {
        case .light: weight = .light
        case .regular: weight = .regular
        case .medium: weight = .medium
        case .bold: weight = .bold
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    /// 当前设置选中的字体是否需要触发下载（内置未下载面）
    static func pendingDownloadName(settings: ReaderSettings) -> String? {
        guard settings.customFontName == nil,
              let name = settings.font.postScriptName(weight: settings.fontWeight),
              UIFont(name: name, size: 12) == nil else { return nil }
        return name
    }
}
