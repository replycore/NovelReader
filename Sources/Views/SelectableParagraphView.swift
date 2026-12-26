import SwiftUI
import Translation
import UIKit

/// 长按选字段落（D-72/D-119）：UITextView 真选区
/// （高亮+双拖柄，系统选字不造轮子），选区变化回传
/// 选中文本+窗口坐标矩形，阅读页据此浮自绘工具条
/// （复制/搜索/净化/语音/词典/翻译/笔记+划线样式，
/// 参考截图）；系统编辑菜单抑制，不再整段菜单。
enum ParagraphSelectionAction {
    case readFromHere, replace, pronounce, dictionary, note,
         favorite, filter, copy, search, translate, ruleManager
}

struct SelectableParagraphView: UIViewRepresentable {
    var attributedText: NSAttributedString
    /// false 时只渲染不选字（关选词）：仍走 UITextView，
    /// 段落样式（行高/缩进/对齐）真生效
    var selectable: Bool = true
    /// 清选区令牌：变化即清本段选区（工具条动作后）
    var clearToken: Int = 0
    var onSelectionChange: (String?, CGRect) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = selectable
        view.dataDetectorTypes = []
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        // 选区蓝高亮+蓝拖柄（参考截图）
        view.tintColor = .systemBlue
        view.delegate = context.coordinator
        view.attributedText = attributedText
        context.coordinator.lastClearToken = clearToken
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.isSelectable = selectable
        if context.coordinator.lastClearToken != clearToken {
            context.coordinator.lastClearToken = clearToken
            if view.selectedRange.length > 0 {
                view.selectedRange = NSRange(
                    location: view.selectedRange.location, length: 0)
            }
        }
        if view.attributedText != attributedText {
            let selected = view.selectedRange
            view.attributedText = attributedText
            if selected.location != NSNotFound,
               selected.location + selected.length
                   <= attributedText.length {
                view.selectedRange = selected
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      uiView: UITextView,
                      context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let size = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectableParagraphView
        var lastClearToken = 0
        init(parent: SelectableParagraphView) { self.parent = parent }

        /// 抑制系统编辑菜单：自绘浮动工具条替代（D-119）
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            UIMenu(children: [])
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            guard range.length > 0, range.location != NSNotFound,
                  range.location + range.length
                      <= (textView.text as NSString).length else {
                parent.onSelectionChange(nil, .zero)
                return
            }
            let selected = (textView.text as NSString)
                .substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else {
                parent.onSelectionChange(nil, .zero)
                return
            }
            // 选区矩形换算窗口坐标，工具条定位用
            let rect: CGRect
            if let start = textView.position(
                from: textView.beginningOfDocument,
                offset: range.location),
               let end = textView.position(
                from: start, offset: range.length),
               let textRange = textView.textRange(
                from: start, to: end) {
                rect = textView.firstRect(for: textRange)
            } else {
                rect = textView.bounds
            }
            let windowRect = textView.convert(rect, to: nil)
            parent.onSelectionChange(selected, windowRect)
        }
    }
}

/// 系统词典（D-72）：UIReferenceLibraryViewController，
/// 无词条由调用方先查 dictionaryHasDefinition 明示
struct DictionaryView: UIViewControllerRepresentable {
    var term: String
    func makeUIViewController(
        context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }
    func updateUIViewController(
        _ controller: UIReferenceLibraryViewController,
        context: Context) {}
}

/// 系统翻译（D-119 工具条「翻译」）：iOS 17.4+ 系统
/// 翻译弹层；低版本回退词典入口明示，不假装翻译。
struct TranslatePresentation: ViewModifier {
    @Binding var text: String?
    func body(content: Content) -> some View {
        if #available(iOS 17.4, *) {
            content.translationPresentation(
                isPresented: Binding(
                    get: { text != nil },
                    set: { if !$0 { text = nil } }),
                text: text ?? "")
        } else {
            content.alert(
                "系统翻译不可用",
                isPresented: Binding(
                    get: { text != nil },
                    set: { if !$0 { text = nil } })) {
                Button("好", role: .cancel) { text = nil }
            } message: {
                Text("系统翻译需要 iOS 17.4 以上，可改用工具条「词典」。")
            }
        }
    }
}
