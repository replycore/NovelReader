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
        /// 超时未完成（第十三波 D-52）：与失败一样是明确
        /// 终态可重试，不再无限停在「下载中」
        case timedOut
    }

    /// 下载超时秒数：系统可下载字体正常数秒内完成，
    /// 60 秒未回调终态按超时处理
    static let downloadTimeoutSeconds: TimeInterval = 60

    /// 超时判定（纯函数）：下载中且已超过上限才算超时
    nonisolated static func isTimedOut(startedAt: Date, now: Date,
                           state: State?) -> Bool {
        state == .downloading
            && now.timeIntervalSince(startedAt) >= downloadTimeoutSeconds
    }

    @Published private(set) var states: [String: State] = [:]
    /// 每次下载尝试的身份令牌：超时后重试时，旧尝试的
    /// 迟到失败回调不得顶掉新尝试状态
    private var attempts: [String: UUID] = [:]

    func state(for postScriptName: String) -> State? { states[postScriptName] }

    /// 未下载则发起下载；已可用或正在下载直接返回。
    /// 失败/超时记明确终态供 UI 明示并可重试（再次调用即重试）。
    func ensureDownloaded(postScriptName: String) {
        guard UIFont(name: postScriptName, size: 12) == nil else {
            states[postScriptName] = nil
            attempts[postScriptName] = nil
            return
        }
        guard states[postScriptName] != .downloading else { return }
        states[postScriptName] = .downloading
        let attempt = UUID()
        attempts[postScriptName] = attempt
        let startedAt = Date()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(
                Self.downloadTimeoutSeconds * 1_000_000_000))
            guard let self, self.attempts[postScriptName] == attempt,
                  Self.isTimedOut(startedAt: startedAt, now: Date(),
                                  state: self.states[postScriptName])
            else { return }
            // 超时终态：字体若其实已到则清状态，否则明示超时
            self.states[postScriptName] =
                UIFont(name: postScriptName, size: 12) == nil
                ? .timedOut : nil
            self.attempts[postScriptName] = nil
        }
        let attributes = [kCTFontNameAttribute: postScriptName] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes)
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(
            [descriptor] as CFArray, nil
        ) { [weak self] progressState, _ in
            switch progressState {
            case .didFinish:
                Task { @MainActor in
                    guard let self else { return }
                    if UIFont(name: postScriptName, size: 12) != nil {
                        // 字体已到（含超时后迟到完成）：清终态
                        self.states[postScriptName] = nil
                        self.attempts[postScriptName] = nil
                    } else if self.attempts[postScriptName] == attempt {
                        // 下载流程结束仍取不到字体 = 该面不可得
                        self.states[postScriptName] = .failed
                        self.attempts[postScriptName] = nil
                    }
                }
            case .didFailWithError:
                Task { @MainActor in
                    guard let self,
                          self.attempts[postScriptName] == attempt
                    else { return }
                    self.states[postScriptName] = .failed
                    self.attempts[postScriptName] = nil
                }
            default:
                break
            }
            return true
        }
    }
}

/// 字重无效提示（第十三波 D-52）：导入字体是单一字面，
/// ReaderFontResolver 对自定义字体直接按名取字体、字重
/// 选择不参与渲染；选了非常规字重时必须明示，不装生效。
enum FontWeightNotice {
    static func notice(customFontName: String?,
                       weight: ReaderFontWeight) -> String? {
        guard customFontName != nil, weight != .regular else {
            return nil
        }
        return "导入字体为单一字面，「\(weight.rawValue)」字重对其不生效，"
            + "正文按导入字面渲染；切回内置字体后字重恢复。"
    }
}

/// 字体预激活与首帧门控（D-87）：宋/楷/圆是可下载
/// 字体，新进程里即使已下载，首帧 UIFont(name:) 也
/// 可能为 nil，要经 CoreText match 激活后才可取；
/// 旧实现只在正文渲染 uiFont() 时异步触发下载，
/// 首帧回退系统字体、激活后换真字体 = 首次打开闪变。
/// 修：启动即预激活全部引用字体；阅读页字体未就绪
/// 且未失败/超时时门控正文（主题底+准备提示），
/// 不先画回退字体。失败/超时是终态，放行回退渲染
/// 并由 Aa 面板明示，不无限遮挡。
enum FontFirstFramePolicy {
    /// 全部设置引用到的可下载字体面（去重保序）：
    /// 自定义导入字体走沙盒注册（启动同步），不入列；
    /// 黑体系统字体不入列。
    static func referencedDownloadNames(
        settingsList: [ReaderSettings]) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for settings in settingsList where settings.customFontName == nil {
            guard let name = settings.font.postScriptName(
                weight: settings.fontWeight),
                  seen.insert(name).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// 首帧是否门控正文：有待激活字体且未到失败/
    /// 超时终态才门控。
    static func shouldGate(hasPendingFont: Bool,
                           isFailedOrTimedOut: Bool) -> Bool {
        hasPendingFont && !isFailedOrTimedOut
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
