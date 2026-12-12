import SwiftUI
import UIKit
import XCTest
import Observation
@testable import AmoreChatStandalone

@MainActor
final class ColorFieldFocusTests: XCTestCase {
    static let colorKey = "cursor_user_bubble_color"

    @MainActor @Observable final class Model {
        var draft: OperitThemeDraft
        var writes = 0
        init() {
            var values = OperitThemeValues(strings: ["chat_style": "cursor", "custom_chat_title": "Keep draft"],
                                           booleans: ["cursor_user_bubble_follow_theme": false])
            values.setHex("#112233FF", ColorFieldFocusTests.colorKey)
            draft = OperitThemeDraft(values.document(over: .object([:])))
        }
        // Match OperitThemeEditor: every accepted color rewrites the draft document,
        // which also invalidates the sibling preview in the same transaction.
        var binding: Binding<OperitThemeValues> {
            Binding(get: { self.draft.values }, set: { self.draft.values = $0; self.writes += 1 })
        }
    }

    private struct Canvas: View {
        let model: Model
        var body: some View {
            ScrollView {
                VStack {
                    OperitColorField(title: "用户气泡颜色", key: ColorFieldFocusTests.colorKey, values: model.binding)
                    OperitThemePreview(document: model.draft.document)
                }.padding()
            }.scrollDismissesKeyboard(.interactively)
        }
    }

    private func fields(in view: UIView) -> [UITextField] {
        (view as? UITextField).map { [$0] } ?? view.subviews.flatMap { fields(in: $0) }
    }

    // SwiftUI Button need not have a UIButton backing view. Traverse its public
    // accessibility container and activate the actual shipping button action.
    private func element(_ identifier: String, in root: NSObject) -> NSObject? {
        var visited = Set<ObjectIdentifier>()
        func search(_ node: NSObject, depth: Int) -> NSObject? {
            guard depth < 50, visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            if (node as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier { return node }
            if let view = node as? UIView {
                for child in view.subviews {
                    if let result = search(child, depth: depth + 1) { return result }
                }
            }
            for child in node.accessibilityElements ?? [] {
                if let object = child as? NSObject, let result = search(object, depth: depth + 1) { return result }
            }
            let count = node.accessibilityElementCount()
            if count > 0, count < 1_000 {
                for index in 0..<count {
                    if let child = node.accessibilityElement(at: index) as? NSObject,
                       let result = search(child, depth: depth + 1) { return result }
                }
            }
            return nil
        }
        return search(root, depth: 0)
    }

    private func settle(_ host: UIViewController, passes: Int = 8) async throws {
        for _ in 0..<passes {
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func checkConfirmation(_ typed: String, expected: String, valid: Bool,
                                   repeatConfirmation: Bool = false) async throws {
        let model = Model()
        let baseline = model.draft.document
        let host = UIHostingController(rootView: Canvas(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await settle(host)

        for attempt in 0..<(repeatConfirmation ? 2 : 1) {
            let nativeFields = fields(in: host.view)
            XCTAssertEqual(nativeFields.count, 1, "The preview is read-only; HEX is the only native text field")
            let field = try XCTUnwrap(nativeFields.first, "Host the real HEX UITextField")
            XCTAssertTrue(field.becomeFirstResponder())
            try await settle(host)
            XCTAssertTrue(field.isFirstResponder, "Exercise native focus before confirmation")
            field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
            field.insertText(typed)
            try await settle(host)
            XCTAssertEqual(field.text, typed, "Typing must reach the real field before activating confirm")

            let writesBefore = model.writes
            let confirm = try XCTUnwrap(element("operit.hex.apply." + Self.colorKey, in: host.view),
                                        "The shipping confirmation button must be exposed to accessibility")
            XCTAssertTrue(confirm.accessibilityActivate(), "Invoke the real SwiftUI Button action")
            try await settle(host, passes: 20)
            XCTAssertFalse(field.isFirstResponder, "The original UIKit responder must resign")
            XCTAssertFalse(fields(in: host.view).contains(where: { $0.isFirstResponder }),
                           "Draft/preview updates must not restore focus on a replacement field")
            let rendered = try XCTUnwrap(fields(in: host.view).first)
            // Only a changed stored color triggers onChange normalization. An
            // identical second confirmation must retain the user's typed text.
            XCTAssertEqual(rendered.text, attempt == 0 ? expected : typed)
            XCTAssertEqual(model.writes, writesBefore + (valid ? 1 : 0))
            XCTAssertEqual(model.draft.values.hex(Self.colorKey), valid ? expected : "#112233FF")
            XCTAssertEqual(model.draft.values.string("custom_chat_title"), "Keep draft")
            if !valid { XCTAssertEqual(model.draft.document, baseline); XCTAssertFalse(model.draft.dirty) }
            else { XCTAssertTrue(model.draft.dirty) }
        }
    }

    func testConfirmReleasesNativeResponderAfterDraftAndPreviewRefresh() async throws {
        // The second confirmation writes an identical value: dismissal must also
        // work when the color onChange callback has no new value to deliver.
        try await checkConfirmation("#336699", expected: "#336699FF", valid: true, repeatConfirmation: true)
    }

    func testInvalidHEXReleasesNativeResponderWithoutChangingDraftOrText() async throws {
        try await checkConfirmation("#12GG56", expected: "#12GG56", valid: false)
    }

    func testEightDigitHEXKeepsTypedValueAfterConfirm() async throws {
        try await checkConfirmation("#33669980", expected: "#33669980", valid: true)
    }

    func testShortHEXExpandsAndReleasesNativeResponder() async throws {
        try await checkConfirmation("#369", expected: "#336699FF", valid: true)
    }
}
