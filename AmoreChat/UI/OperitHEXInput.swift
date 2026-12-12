import SwiftUI
import UIKit

/// Theme HEX editing owns its UIKit responder. Dismissal does not depend on
/// whichever text control SwiftUI's private focus bridge considers current.
struct OperitHEXInput: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    let identifier: String
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "#RRGGBB / #RRGGBBAA"
        field.accessibilityIdentifier = identifier
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.autocapitalizationType = .allCharacters
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if !isEditing && field.isFirstResponder { field.resignFirstResponder() }
        if field.text != text { field.text = text }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: max(44, uiView.intrinsicContentSize.height))
    }
    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        field.delegate = nil
        field.removeTarget(coordinator, action: nil, for: .allEvents)
        field.resignFirstResponder()
    }
    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: OperitHEXInput
        init(_ parent: OperitHEXInput) { self.parent = parent }
        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }
        func textFieldDidBeginEditing(_ field: UITextField) { parent.isEditing = true }
        func textFieldDidEndEditing(_ field: UITextField) {
            if parent.isEditing { parent.isEditing = false }
        }
        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            changed(field)
            field.resignFirstResponder()
            parent.onSubmit()
            return false
        }
    }
}
