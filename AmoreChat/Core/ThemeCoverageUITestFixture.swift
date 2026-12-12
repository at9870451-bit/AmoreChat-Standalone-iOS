#if DEBUG
import Foundation
import SwiftUI
import UIKit
import CoreText

/// Synthetic local resources only. The app must call seed(root:) from the isolated
/// controller factory and applyTheme() before presenting its normal chat/settings.
@MainActor enum ThemeCoverageUITestFixture {
    static var enabled: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--isolated-ui-test") && args.contains("--theme-coverage-ui-test")
    }
    static let personaID = UUID(uuidString: "77777777-7777-4777-8777-777777777777")!
    static let reasoning = "THEME_COVERAGE_REASONING_仅供合成验收"

    static func seed(root: URL) throws {
        guard enabled else { return }
        var assistant = ChatMessage(role: .assistant, content: "主题验收 AI 回复", reasoning: reasoning, thinkingRequested: true)
        assistant.reasoningDuration = 3
        let session = ChatSession(title: "主题逐项验收", messages: [
            ChatMessage(role: .user, content: "主题验收用户消息"), assistant
        ])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([session]).write(to: root.appendingPathComponent("sessions.json"), options: .atomic)
    }

    static func applyTheme() async throws {
        guard enabled else { return }
        UserDefaults.standard.removeObject(forKey: "operit.recentColors.v1")
        UserDefaults.standard.set(true, forKey: "standalone.reasoning.autoFold")
        var library = ContextLibrary()
        library.personas = [PersonaProfile(id: personaID, name: "主题验收人设")]
        ContextLibraryStore.shared.replace(library)
        let manager = ThemeManager.shared
        var values = try resourceValues()
        if ProcessInfo.processInfo.arguments.contains("--theme-coverage-video") {
            values.strings["background_image_uri"] = try manager.saveOwned(videoData, extension: "mp4")
            values.strings["background_media_type"] = "video"
        }
        let document = values.document(over: .object([:]))
        guard await manager.applyTarget(document, target: nil, scope: manager.resourceScope) else {
            throw ThemeLocalError.invalidDocument
        }
        guard await manager.applyTarget(document, target: personaID.uuidString, scope: manager.resourceScope) else {
            throw ThemeLocalError.invalidDocument
        }
    }

    /// Shared by simulator unit tests; importer and owned store are the production paths.
    static func resourceValues() throws -> OperitThemeValues {
        let image = try OperitResourceImporter.importData(imageData(), filename: "coverage.png", key: "background_image_uri")
        let nine = try OperitResourceImporter.importData(imageData(ninePatch: true), filename: "coverage.9.png", key: "bubble_user_image_uri")
        let font = try OperitResourceImporter.importData(systemFontData(), filename: "coverage.ttf", key: "custom_font_path")
        var values = OperitThemeValues(strings: [
            "chat_style": "bubble", "avatar_shape": "square", "custom_chat_title": "主题验收",
            "background_image_uri": image.reference, "background_media_type": "image",
            "custom_user_avatar_uri": image.reference, "custom_ai_avatar_uri": image.reference,
            "bubble_user_image_uri": nine.reference, "bubble_ai_image_uri": nine.reference,
            "custom_font_path": font.reference, "bubble_user_custom_font_path": font.reference,
            "bubble_ai_custom_font_path": font.reference, "bubble_image_render_mode": "nine_patch"
        ], booleans: ["use_background_image": true, "show_thinking_process": true])
        for side in ["user", "ai"] {
            for (key, value) in nine.numbers { values.floats["bubble_\(side)_image_" + key] = value }
        }
        return values
    }

    static func imageData(ninePatch: Bool = false) -> Data {
        let size = ninePatch ? 34 : 96
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: CGFloat(size), height: CGFloat(size)), format: format).pngData { context in
            UIColor.clear.setFill(); context.fill(CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size)))
            let inset = ninePatch ? 1 : 0
            for y in inset..<(size-inset) { for x in inset..<(size-inset) {
                UIColor(red: CGFloat(x % 11) / 10, green: CGFloat(y % 13) / 12,
                        blue: (x + y).isMultiple(of: 3) ? 1 : 0.15, alpha: 1).setFill()
                context.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1))
            } }
            if ninePatch {
                UIColor.black.setFill()
                context.fill(CGRect(x: 9, y: 0, width: 16, height: 1))
                context.fill(CGRect(x: 0, y: 9, width: 1, height: 16))
            }
        }
    }

    static func systemFontData() throws -> Data {
        for name in ["TimesNewRomanPSMT", "CourierNewPSMT", "Helvetica"] {
            let font = CTFontCreateWithName(name as CFString, 16, nil)
            if let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL,
               ["ttf", "otf", "ttc"].contains(url.pathExtension.lowercased()),
               let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        }
        throw ThemeLocalError.invalidDocument
    }

    // 96×64, 2-second MPEG-4 synthetic blue video from Android appearance.mp4.
    // Embedded to avoid a release resource or project.yml change.
    static let videoData: Data = Data(base64Encoded: "AAAAHGZ0eXBpc29tAAACAGlzb21pc28ybXA0MQAAA4ltb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAH0AABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACs3RyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAH0AAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAYAAAAEAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAB9AAAAAAAAEAAAAAAittZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAEAAAACAAFXEAAAAAAAtaGRscgAAAAAAAAAAdmlkZQAAAAAAAAAAAAAAAFZpZGVvSGFuZGxlcgAAAAHWbWluZgAAABR2bWhkAAAAAQAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAABlnN0YmwAAADac3RzZAAAAAAAAAABAAAAym1wNHYAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAYABAAEgAAABIAAAAAAAAAAETTGF2YzYwLjMxLjEwMiBtcGVnNAAAAAAAAAAAAAAAAAAY//8AAABgZXNkcwAAAAADgICATwABAASAgIBBIBEAAAAAAw1AAAAIUAWAgIAvAAABsAEAAAG1iRMAAAEAAAABIADEjYgARQMECBRDAAABskxhdmM2MC4zMS4xMDIGgICAAQIAAAAUYnRydAAAAAAAAw1AAAAIUAAAABhzdHRzAAAAAAAAAAEAAAAQAAAIAAAAABhzdHNzAAAAAAAAAAIAAAABAAAACQAAABxzdHNjAAAAAAAAAAEAAAABAAAAEAAAAAEAAABUc3RzegAAAAAAAAAAAAAAEAAAAGkAAAAXAAAAFwAAABcAAAAXAAAAFwAAABcAAAAXAAAAaQAAABcAAAAXAAAAFwAAABcAAAAXAAAAFwAAABcAAAAUc3RjbwAAAAAAAAABAAADtQAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjAuMTYuMTAwAAAACGZyZWUAAAIcbWRhdAAAAbMAEAcAAAG2EYFGMW2FoIsbbfxtt/G238bbfxtt+wAAmEjGLbC0EWNtv422/jbb+Ntv422/fwAAsEjGLbC0EWNtv422/jbb+Ntv422/fwAAyEjGLbC0EWNtv422/jbb+Ntv422/fwAAAbZTwI/vAACYT98AALBP3wAAyE/fAAABtlWAj+8AAJhP3wAAsE/fAADIT98AAAG2V8CP7wAAmE/fAACwT98AAMhP3wAAAbZZgI/vAACYT98AALBP3wAAyE/fAAABtlvAj+8AAJhP3wAAsE/fAADIT98AAAG2XYCP7wAAmE/fAACwT98AAMhP3wAAAbZfwI/vAACYT98AALBP3wAAyE/fAAABswAQRwAAAbYRgUYjbYuBmxtt/G238bbfxtt/G237AACYSMRtsXAzY22/jbb+Ntv422/jbb9/AACwSMRtsXAzY22/jbb+Ntv422/jbb9/AADISMRtsXAzY22/jbb+Ntv422/jbb9/AAABtlPAj+8AAJhP3wAAsE/fAADIT98AAAG2VYCP7wAAmE/fAACwT98AAMhP3wAAAbZXwI/vAACYT98AALBP3wAAyE/fAAABtlmAj+8AAJhP3wAAsE/fAADIT98AAAG2W8CP7wAAmE/fAACwT98AAMhP3wAAAbZdgI/vAACYT98AALBP3wAAyE/fAAABtl/Aj+8AAJhP3wAAsE/fAADIT98=")!
}
#endif

#if DEBUG
/// Optional root overlay for the two-flag UI test. This does not replace editor
/// imports: it exposes a saved avatar to the real production cropper, because
/// the shipping avatar field has no 'recrop' button. The result uses the real importer.
@MainActor struct ThemeCoverageUITestControls: View {
    @State private var request: OperitCropRequest?
    @State private var result = ""
    var body: some View {
        if ThemeCoverageUITestFixture.enabled {
            VStack {
                Spacer()
                HStack {
                    Button("DEBUG 头像裁剪") { recropAvatar() }
                        .accessibilityIdentifier("theme.coverage.avatar.crop")
                    if !result.isEmpty { Text(result).accessibilityIdentifier("theme.coverage.avatar.result") }
                }.font(.caption2).padding(4).background(.regularMaterial)
            }
            .sheet(item: $request) { request in
                OperitImageCropper(request: request) { data in
                    do {
                        let manager = ThemeManager.shared
                        let imported = try OperitResourceImporter.importData(data, filename: "avatar.png", key: "custom_user_avatar_uri")
                        var values = manager.operit ?? OperitThemeValues()
                        values.strings["custom_user_avatar_uri"] = imported.reference
                        Task {
                            let ok = await manager.applyTarget(values.document(over: manager.targetDocument(nil)), target: nil, scope: manager.resourceScope)
                            let image = manager.ownedURL(imported.reference).flatMap { UIImage(contentsOfFile: $0.path) }
                            let decodedSquare = image.map { $0.size.width > 0 && $0.size.width == $0.size.height } ?? false
                            if !ok { manager.discardStaged([imported.reference]) }
                            result = ok && decodedSquare ? "owned-square-decoded" : "failed"
                        }
                    } catch { result = "failed" }
                }
            }
        }
    }
    private func recropAvatar() {
        let manager = ThemeManager.shared
        guard let reference = manager.operit?.string("custom_user_avatar_uri"),
              let url = manager.ownedURL(reference), let image = UIImage(contentsOfFile: url.path) else { return }
        let ticket = OperitThemeEditor.ImportTicket(session: UUID(), scope: manager.resourceScope, target: "", key: "custom_user_avatar_uri")
        request = OperitCropRequest(image: image, ticket: ticket, square: true)
    }
}
#endif
