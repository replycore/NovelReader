import SwiftUI
import UIKit

/// 长按选字段落（D-72）：UITextView 真选区，系统编辑
/// 菜单上加「替换/读音/词典/写笔记/收藏/过滤」，选中文本
/// 直达回调。SwiftUI Text 选区不回传选中内容，故用
/// UITextView（不造轮子，系统选字+系统菜单）。
enum ParagraphSelectionAction {
    case readFromHere, replace, pronounce, dictionary, note,
         favorite, filter
}

struct SelectableParagraphView: UIViewRepresentable {
    var attributedText: NSAttributedString
    /// false 时只渲染不选字（卷页/关选词）：仍走
    /// UITextView，段落样式（行高/缩进/对齐）真生效
    var selectable: Bool = true
    var onAction: (ParagraphSelectionAction, String) -> Void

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
        view.delegate = context.coordinator
        view.attributedText = attributedText
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        view.isSelectable = selectable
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
        init(parent: SelectableParagraphView) { self.parent = parent }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            let selected = (textView.text as NSString)
                .substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else {
                return UIMenu(children: suggestedActions)
            }
            func action(_ title: String, _ image: String,
                        _ kind: ParagraphSelectionAction) -> UIAction {
                UIAction(title: title,
                         image: UIImage(systemName: image)) { [weak self] _ in
                    self?.parent.onAction(kind, selected)
                }
            }
            let custom = UIMenu(options: .displayInline, children: [
                action("从此处朗读", "play.circle", .readFromHere),
                action("替换", "arrow.triangle.2.circlepath", .replace),
                action("读音", "speaker.wave.2", .pronounce),
                action("词典", "character.book.closed", .dictionary),
                action("写笔记", "square.and.pencil", .note),
                action("收藏段落", "star", .favorite),
                action("过滤", "line.3.horizontal.decrease.circle",
                       .filter),
            ])
            return UIMenu(children: [custom] + suggestedActions)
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
