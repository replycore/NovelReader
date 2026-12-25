import SwiftUI
import UIKit

/// 真仿真翻页（D-68）：UIPageViewController .pageCurl 系统卷页，
/// 页角跟手卷曲、背面透字（双面页：背面为镜像淡字页）。
/// 机制对照开源主流（DZMeBookRead/omnibus PageCurlHost 均为
/// pageCurl+双面页），独立实现不抄代码。
/// 分页：按屏高与当前排版测高切页，当前章±相邻章预分页，
/// 卷过章界无缝进相邻章；排版/尺寸变化重分页并锚回原段。

/// 一页内容项：段落（可为长段切分后的子串，text 已是显示文本）
struct CurlPageItem: Equatable {
    var chapterIndex: Int
    var paragraphIndex: Int
    var text: String
    var isChapterTitle: Bool = false
    var imageFileName: String?
    /// 长段切块序号（D-69 审计）：同段多块跨页时锚点靠
    /// 段+块定位，只认段会把第 2 块页回跳到第 1 块页
    var chunkIndex: Int = 0
    /// 本项上方段间距（D-77）：新段=段间距，跨页续块=0
    /// （段中续排不加段距），标题后首段=0（标题高已含
    /// 正文距）；页首项渲染时不加
    var spacingBefore: Double = 0
}

struct CurlPage: Equatable {
    var chapterIndex: Int
    var items: [CurlPageItem]
    /// 双页左栏项数（D-110）：分页时按栏高配对定死，
    /// 渲染按此分栏；nil 为单页。旧按字数对半分栏
    /// 左栏可超页高截断底行（真机实证）
    var columnBreak: Int? = nil
    var firstParagraph: Int { items.first?.paragraphIndex ?? 0 }
}

/// 纯分页逻辑（可单测）：测高由调用方给，装箱贪心，
/// 单项超页高独占一页（长段切分在调用方完成）。
enum PagePaginator {
    static func pack(heights: [Double], pageHeight: Double,
                     spacing: Double) -> [Range<Int>] {
        guard pageHeight > 0 else {
            return heights.isEmpty ? [] : [0..<heights.count]
        }
        var pages: [Range<Int>] = []
        var start = 0
        var used = 0.0
        for (i, h) in heights.enumerated() {
            let add = (i == start ? 0 : spacing) + h
            if i > start, used + add > pageHeight {
                pages.append(start..<i)
                start = i
                used = h
            } else {
                used += add
            }
        }
        if start < heights.count { pages.append(start..<heights.count) }
        return pages
    }

    /// 含目标段（+切块）的页下标（同章内）；找不到回退最近一页。
    /// paragraph=-1 为章标题项（标题独占页时锚点认标题，
    /// 不被段 0 所在页吸走，D-69 审计）
    static func pageIndex(in pages: [CurlPage], chapter: Int,
                          paragraph: Int, chunk: Int = 0) -> Int? {
        var paragraphFallback: Int?
        var fallback: Int?
        for (i, page) in pages.enumerated() where page.chapterIndex == chapter {
            if page.items.contains(where: {
                $0.paragraphIndex == paragraph && $0.chunkIndex == chunk
            }) {
                return i
            }
            if paragraphFallback == nil,
               page.items.contains(where: { $0.paragraphIndex == paragraph }) {
                paragraphFallback = i
            }
            if page.firstParagraph <= paragraph { fallback = i }
        }
        return paragraphFallback ?? fallback
            ?? pages.firstIndex { $0.chapterIndex == chapter }
    }

    /// 页是否含某段任一切块（朗读跟随判「已在页上」，
    /// 避免同段第 2 块页被每句强制拉回第 1 块页）
    static func pageContains(_ page: CurlPage, chapter: Int,
                             paragraph: Int) -> Bool {
        page.chapterIndex == chapter && page.items.contains {
            $0.paragraphIndex == paragraph
        }
    }

    /// 正文行距（D-79）：渲染与测高共用显式行高 =
    /// ceil(ascender − descender) + lineSpacing，段落样式
    /// min/max 锁定。SwiftUI Text 自然行高只算 ascent+
    /// descent 不含字体 leading；旧测高 boundingRect 带
    /// .usesFontLeading 把楷体约 0.35em/行 leading 算进
    /// 每行，19 行多算约 130pt，页底空四分之一
    /// （0.10.3 真机截图反推：字号 19/行距 8 渲染行距
    /// 27，测高每行约 33.7）。
    static func linePitch(ascender: Double, descender: Double,
                          lineSpacing: Double) -> Double {
        ceil(ascender - descender) + lineSpacing
    }

    /// 装箱可用高（D-84）：测高与渲染同 TextKit 引擎
    /// 同行高，测高不再逐段垫 +2，只留 2pt 防末行
    /// 贴边裁切；页底空白由拆段填满至多一行
    static func usableHeight(pageHeight: Double,
                             lineHeight: Double) -> Double {
        max(pageHeight - 2, 100)
    }

    /// 双页配对（D-110）：单栏页两两配成一双页，
    /// 左栏=前一栏页、右栏=后一栏页，columnBreak
    /// 记左栏项数。输入须同章（调用方逐章配对），
    /// 奇数末页右栏空。每栏分页时已按栏可用高装箱
    /// （扣页眉页脚/上下边距），渲染不截行。
    static func pairColumns(_ pages: [CurlPage]) -> [CurlPage] {
        var paired: [CurlPage] = []
        var index = 0
        while index < pages.count {
            let left = pages[index]
            if index + 1 < pages.count {
                let right = pages[index + 1]
                paired.append(CurlPage(
                    chapterIndex: left.chapterIndex,
                    items: left.items + right.items,
                    columnBreak: left.items.count))
                index += 2
            } else {
                paired.append(CurlPage(
                    chapterIndex: left.chapterIndex,
                    items: left.items,
                    columnBreak: left.items.count))
                index += 1
            }
        }
        return paired
    }

    /// 跨页拆段门槛（D-84）：剩余高装得下一整行
    /// 就拆一行填满页底；旧 1.5 行阈值剩余 1–1.5
    /// 行时整段下页，页底常空一至一行半
    static func canSplitLine(remaining: Double,
                             lineHeight: Double) -> Bool {
        remaining >= lineHeight
    }

    /// 内嵌图装箱高（D-69 图片测高）：按像素宽高比算
    /// textWidth 宽时的显示高，封顶 maxHeight（显示端同值
    /// 限高）；像素尺寸未知回退保守估值
    static func imageHeight(pixelWidth: Double, pixelHeight: Double,
                            textWidth: Double,
                            maxHeight: Double) -> Double {
        guard pixelWidth > 0, pixelHeight > 0 else {
            return min(textWidth * 0.6, maxHeight)
        }
        return min(textWidth * pixelHeight / pixelWidth, maxHeight)
    }

    /// 跨页拆段（D-77）：给定剩余高，二分找能装下的最长
    /// 前缀字数（measure 单调不减：字越多测高不越小）。
    /// 整段装箱时下一段高于剩余空间就整段挪页、页底大片
    /// 空白（0.10.2 真机实证）；拆段填满剩余空间，页底
    /// 空白至多一行。装不下任何字回 0，调用方换页重试。
    static func prefixFittingCount(
        _ text: String, maxHeight: Double,
        measure: (String) -> Double) -> Int {
        guard maxHeight > 0, !text.isEmpty else { return 0 }
        if measure(text) <= maxHeight { return text.count }
        var lo = 0
        var hi = text.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if measure(String(text.prefix(mid))) <= maxHeight {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return lo
    }

    /// 长段按字数切块（每块测高后不超页高的调用方保证：
    /// 块字数取整页容量的保守值，宁可页底留白不溢出裁字）
    static func splitLongText(_ text: String, maxChars: Int) -> [String] {
        guard maxChars > 0, text.count > maxChars else { return [text] }
        var chunks: [String] = []
        var rest = Substring(text)
        while rest.count > maxChars {
            let cut = rest.index(rest.startIndex, offsetBy: maxChars)
            chunks.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        if !rest.isEmpty { chunks.append(String(rest)) }
        return chunks
    }
}

/// pageCurl 承载：双面页（isDoubleSided），背面透字页由
/// makeBackView 提供（镜像+低透明）。数据/委托在 Coordinator，
/// 页 VC 缓存复用，内容刷新只更新当前±1 页 rootView
/// （朗读高亮跟随），不重建卷页控制器。
/// setViewControllers 传几个 VC（D-75 真机崩溃定案）：
/// spine .min + isDoubleSided 时，非动画 set 只传正面 1 个，
/// 背面由数据源供（对照 omnibus CurlLayout.shown/turn：
/// shown=[front]，动画 turn 才 [front, back]）；animated:false
/// 传 2 个直接抛 "provided (2) doesn't match required (1)
/// for spineLocationMin" 崩溃（0.10.0(7) 真机实证）。
enum CurlSetPolicy {
    static func includesBack(animated: Bool) -> Bool { animated }
}

struct PageCurlReader: UIViewControllerRepresentable {
    var pages: [CurlPage]
    /// 分页版本：变化即清缓存重定位（排版/尺寸/换章窗口）
    var version: String
    var currentPage: Int
    var makePageView: (Int) -> AnyView
    var makeBackView: (Int) -> AnyView
    var onPageChanged: (Int) -> Void
    var onCenterTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pvc = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue])
        pvc.isDoubleSided = true
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        context.coordinator.attach(to: pvc)
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        pvc.view.addGestureRecognizer(tap)
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController,
                                context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(pvc)
    }

    final class PageHost: UIHostingController<AnyView> {
        var pageIndex = 0
        var isBack = false
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource,
                             UIPageViewControllerDelegate,
                             UIGestureRecognizerDelegate {
        var parent: PageCurlReader
        private var cache: [String: PageHost] = [:]
        private var version = ""
        private var shownPage = -1
        private var animating = false
        /// 动画期到达的外部目标（朗读跟随等）：动画毕补跳，
        /// 不被落点回调覆盖丢失（D-69 审计）
        private var pendingTarget: Int?

        init(parent: PageCurlReader) { self.parent = parent }

        func attach(to pvc: UIPageViewController) { sync(pvc) }

        private func host(_ index: Int, back: Bool) -> PageHost? {
            guard parent.pages.indices.contains(index) else { return nil }
            let key = "\(index)-\(back ? "b" : "f")"
            if let cached = cache[key] { return cached }
            let host = PageHost(rootView: back ? parent.makeBackView(index)
                                               : parent.makePageView(index))
            host.pageIndex = index
            host.isBack = back
            host.view.backgroundColor = .clear
            cache[key] = host
            // 缓存有界：只留当前±2 页正反面
            if cache.count > 12 {
                cache = cache.filter {
                    abs($0.value.pageIndex - index) <= 2 }
            }
            return host
        }

        func sync(_ pvc: UIPageViewController) {
            if version != parent.version {
                version = parent.version
                cache = [:]
                shownPage = -1
            }
            guard !parent.pages.isEmpty else { return }
            let target = min(max(parent.currentPage, 0),
                             parent.pages.count - 1)
            // 刷新当前±1 页正面内容（高亮/主题变化），不重建 VC；
            // 背面透字不刷（高亮在背面无意义，省一半重建；
            // 主题变化进 version 清缓存，背面不会旧色残留）
            for i in max(0, target - 1)...min(parent.pages.count - 1, target + 1) {
                if let front = cache["\(i)-f"] {
                    front.rootView = parent.makePageView(i)
                }
            }
            if animating {
                if target != shownPage { pendingTarget = target }
                return
            }
            guard target != shownPage,
                  let front = host(target, back: false) else { return }
            shownPage = target
            // D-75：非动画 set 只传正面，背面数据源供
            pvc.setViewControllers([front], direction: .forward,
                                   animated: false)
        }

        // 双面页数据面：正页后是其背面，背面后是下页正页；
        // 反向同理。背面内容为该页镜像淡字（透字感）。
        func pageViewController(
            _ pvc: UIPageViewController,
            viewControllerAfter vc: UIViewController) -> UIViewController? {
            guard let host = vc as? PageHost else { return nil }
            return host.isBack ? self.host(host.pageIndex + 1, back: false)
                               : self.host(host.pageIndex, back: true)
        }

        func pageViewController(
            _ pvc: UIPageViewController,
            viewControllerBefore vc: UIViewController) -> UIViewController? {
            guard let host = vc as? PageHost else { return nil }
            return host.isBack ? self.host(host.pageIndex, back: false)
                               : self.host(host.pageIndex - 1, back: true)
        }

        func pageViewController(
            _ pvc: UIPageViewController,
            willTransitionTo pending: [UIViewController]) {
            animating = true
        }

        func pageViewController(
            _ pvc: UIPageViewController, didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool) {
            animating = false
            if completed,
               let front = pvc.viewControllers?.first as? PageHost,
               !front.isBack {
                shownPage = front.pageIndex
                parent.onPageChanged(front.pageIndex)
            }
            // 动画期外部目标补跳；手势取消则回到外部目标页，
            // shownPage 与外部状态不长期不一致
            if let pending = pendingTarget {
                pendingTarget = nil
                // 直跳 pending 并回调：走 sync 会读已被落点
                // 回调改写的外部锚点，pending 再次丢失
                if pending != shownPage,
                   parent.pages.indices.contains(pending),
                   let front = host(pending, back: false) {
                    shownPage = pending
                    pvc.setViewControllers([front],
                                           direction: .forward,
                                           animated: false)
                    parent.onPageChanged(pending)
                }
            } else if !completed {
                sync(pvc)
            }
        }

        /// 中央区点按显隐菜单；左右区交给 pageCurl 自身点按翻页
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let x = gesture.location(in: view).x
            let w = view.bounds.width
            if x > w / 3, x < w * 2 / 3 { parent.onCenterTap() }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer)
            -> Bool { true }
    }
}
