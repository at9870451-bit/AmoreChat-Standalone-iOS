import SwiftUI
import UIKit

/// Pure UTF-16 selection extraction; never reads or writes the pasteboard.
/// Invalid ranges (including split grapheme clusters) are not widened to full text.
func copySelectedText(in text: String, range: NSRange) -> String? {
    guard range.location != NSNotFound, range.location >= 0, range.length > 0 else { return nil }
    let count = text.utf16.count
    // Subtraction after checking location avoids NSMaxRange/Int overflow.
    guard range.location <= count, range.length <= count - range.location,
          let selection = Range(range, in: text),
          text.indices.contains(selection.lowerBound),
          selection.upperBound == text.endIndex || text.indices.contains(selection.upperBound)
    else { return nil }
    return String(text[selection])
}

/// A local, presentation-lifetime snapshot, independent of subsequent streaming deltas.
struct MessageTextSelectionView: View {
    private let title: String
    @State private var snapshot: String
    @State private var selectedText = ""
    @State private var selectAllRevision = 0
    @State private var copyRevision = 0
    @Environment(\.dismiss) private var dismiss

    init(text: String, title: String) {
        self.title = title
        _snapshot = State(initialValue: text)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("长按并拖动选取文字，再点“复制所选”；内容仅本机处理。")
                    .font(.footnote)
                    .foregroundStyle(ChatTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                Divider()
                MessageSelectionTextView(text: snapshot, selectedText: $selectedText,
                                         selectAllRevision: selectAllRevision, copyRevision: copyRevision)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(ChatTheme.settingsBackground.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(ChatTheme.settingsBackground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("message.selection.done")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("全选") { selectAllRevision &+= 1 }
                        .disabled(snapshot.isEmpty)
                        .accessibilityHint("选中整条消息，不会复制")
                        .accessibilityIdentifier("message.selection.selectAll")
                    Button("复制所选") { copyRevision &+= 1 }
                        .disabled(selectedText.isEmpty)
                        .accessibilityIdentifier("message.selection.copy")
                }
            }
        }
        .tint(ChatTheme.thinkingBlue)
    }
}

private struct MessageSelectionTextView: UIViewRepresentable {
    let text: String
    @Binding var selectedText: String
    let selectAllRevision: Int
    let copyRevision: Int

    func makeCoordinator() -> Coordinator { Coordinator(selectedText: $selectedText) }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        let view = container.textView
        view.text = text
        view.selectedRange = NSRange(location: 0, length: 0)
        view.delegate = context.coordinator
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        let view = container.textView
        let coordinator = context.coordinator
        coordinator.selectedText = $selectedText
        // A normal SwiftUI refresh must not disturb handles, selection, or scroll offset.
        if view.text != text {
            view.text = text
            view.selectedRange = NSRange(location: 0, length: 0)
            coordinator.publishSelection(from: view)
        }
        if coordinator.lastSelectAllRevision != selectAllRevision {
            coordinator.lastSelectAllRevision = selectAllRevision
            guard !text.isEmpty else { return }
            // Only an explicit user command requests first responder; never on opening.
            view.becomeFirstResponder()
            view.selectAll(nil)
            coordinator.publishSelection(from: view)
        }
        if coordinator.lastCopyRevision != copyRevision {
            coordinator.lastCopyRevision = copyRevision
            // Revalidate the live selection: an outdated Binding must never copy old text.
            guard let value = copySelectedText(in: view.text ?? "", range: view.selectedRange) else { return }
            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: value]], options: [.localOnly: true])
        }
    }

    static func dismantleUIView(_ container: Container, coordinator: Coordinator) {
        container.textView.delegate = nil
    }

    @MainActor
    final class Container: UIView {
        // UITextView is itself the only UIScrollView; no nested scrolling or text blocks.
        let textView = UITextView(frame: .zero)

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            textView.backgroundColor = .clear
            textView.textColor = .label
            textView.tintColor = UIColor(ChatTheme.thinkingBlue)
            textView.font = .preferredFont(forTextStyle: .body)
            textView.adjustsFontForContentSizeCategory = true
            textView.isEditable = false
            textView.isSelectable = true
            textView.isScrollEnabled = true
            textView.alwaysBounceVertical = true
            textView.dataDetectorTypes = []
            textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
            textView.textContainer.lineFragmentPadding = 0
            textView.textContainer.widthTracksTextView = true
            textView.accessibilityLabel = "消息原文"
            textView.accessibilityHint = "可长按选择，跨段落拖动选取，或使用全选按钮"
            textView.accessibilityIdentifier = "message.selection.text"
            textView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(textView)
            NSLayoutConstraint.activate([
                textView.topAnchor.constraint(equalTo: topAnchor),
                textView.bottomAnchor.constraint(equalTo: bottomAnchor),
                textView.leadingAnchor.constraint(equalTo: leadingAnchor),
                textView.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var selectedText: Binding<String>
        var lastSelectAllRevision = 0
        var lastCopyRevision = 0

        init(selectedText: Binding<String>) { self.selectedText = selectedText }

        func textViewDidChangeSelection(_ textView: UITextView) {
            publishSelection(from: textView)
        }

        func publishSelection(from textView: UITextView) {
            // Also used during updateUIView: defer state writes until that update ends.
            // Read the latest range at delivery, so queued callbacks cannot restore stale text.
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                let value = copySelectedText(in: textView.text ?? "", range: textView.selectedRange) ?? ""
                if self.selectedText.wrappedValue != value {
                    self.selectedText.wrappedValue = value
                }
            }
        }
    }
}
