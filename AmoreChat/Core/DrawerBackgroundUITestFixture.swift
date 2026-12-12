#if DEBUG
import Foundation
import SwiftUI
import UIKit

/// Synthetic data for the normal RootView, never a replacement presentation.
/// Factory: seed(root:) with its fresh ChatUITest-* archive and local reply backend.
/// App: await applyTheme() AFTER ThemeManager.bind, then return without theme.start().
@MainActor enum DrawerBackgroundUITestFixture {
    static var enabled: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--isolated-ui-test") && args.contains("--drawer-background-ui-test")
    }

    static let sessionID = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!
    private enum FixtureError: Error { case nonisolatedArchive, accountNotBound, invalidAppearance, invalidPNG }

    static func seed(root: URL) throws {
        guard enabled else { return }
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let destination = root.resolvingSymlinksInPath().standardizedFileURL
        guard destination.pathComponents.starts(with: temporary.pathComponents),
              destination.pathComponents.count > temporary.pathComponents.count,
              destination.lastPathComponent.hasPrefix("ChatUITest-") else {
            throw FixtureError.nonisolatedArchive
        }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let session = ChatSession(id: sessionID, title: "抽屉背景验收", createdAt: date, updatedAt: date,
                                  messages: [
            ChatMessage(id: UUID(uuidString: "55555555-5555-4555-8555-555555555556")!,
                        role: .user, content: "背景用户", createdAt: date),
            ChatMessage(id: UUID(uuidString: "55555555-5555-4555-8555-555555555557")!,
                        role: .assistant, content: "背景回复", thinkingRequested: false,
                        createdAt: date.addingTimeInterval(1))
        ])
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try JSONEncoder().encode([session]).write(to: destination.appendingPathComponent("sessions.json"), options: .atomic)
    }

    static func applyTheme() async throws {
        guard enabled else { return }
        let manager = ThemeManager.shared
        // --isolated-ui-test supplies the synthetic account 1. Fail closed if the
        // caller ran before bind, instead of saving into the anonymous/real scope.
        guard manager.resourceScope == "1" else { throw FixtureError.accountNotBound }
        let args = ProcessInfo.processInfo.arguments
        var appearance = "light"
        if let index = args.firstIndex(of: "--drawer-background-appearance") {
            guard index + 1 < args.count, ["light", "dark"].contains(args[index + 1]) else {
                throw FixtureError.invalidAppearance
            }
            appearance = args[index + 1]
        }
        // The isolated run must not inject an existing persona or world book.
        ContextLibraryStore.shared.replace(ContextLibrary())

        let reference = try manager.saveOwned(stripedPNG(), extension: "png")
        do {
            guard let url = manager.ownedURL(reference), url.pathExtension == "png",
                  UIImage(contentsOfFile: url.path) != nil else { throw FixtureError.invalidPNG }
            let values = OperitThemeValues(strings: [
                "theme_mode": appearance, "custom_chat_title": "背景验收 \(appearance)",
                "background_image_uri": reference, "background_media_type": "image"
            ], booleans: [
                "use_system_theme": false, "use_custom_colors": false, "use_background_image": true,
                "use_background_blur": false,
                // No solid status-bar overlay, no custom toolbar or header replacement.
                "status_bar_hidden": false, "status_bar_transparent": true, "use_custom_status_bar_color": false,
                "use_custom_app_bar_color": false, "toolbar_transparent": false,
                "chat_header_transparent": false, "chat_header_overlay_mode": false,
                "use_custom_navigation_drawer_background_color": false, "navigation_drawer_water_glass": false,
                "show_role_name": false, "show_user_name": false, "show_status_tags": false
            ], floats: ["background_image_opacity": 1, "background_blur_radius": 0])
            let document = values.document(over: .object(["themeName": .string("Drawer background \(appearance)")]))
            guard await manager.applyTarget(document, target: nil, scope: manager.resourceScope) else {
                throw ThemeLocalError.invalidDocument
            }
        } catch {
            manager.discardStaged([reference])
            throw error
        }
    }

    /// Opaque, sRGB-like bright stripes (#18D4C1 / #FFA839). Thin horizontal bands
    /// expose both colors in a small top-edge strip regardless of aspect-fill crop.
    private static func stripedPNG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true; format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 240, height: 960), format: format).pngData { context in
            for y in stride(from: 0, to: 960, by: 6) {
                let color = (y / 6).isMultiple(of: 2)
                    ? UIColor(red: 24.0 / 255, green: 212.0 / 255, blue: 193.0 / 255, alpha: 1)
                    : UIColor(red: 1, green: 168.0 / 255, blue: 57.0 / 255, alpha: 1)
                color.setFill()
                context.fill(CGRect(x: 0, y: CGFloat(y), width: 240, height: 6))
            }
        }
    }
}

/// Read-only UIKit geometry for this isolated screenshot test. It paints nothing,
/// never changes layout/state, and does not derive values from the drawer transform.
@MainActor struct DrawerBackgroundWindowProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.publishMetrics() }

    final class Probe: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isAccessibilityElement = true
            accessibilityIdentifier = "drawer.background.windowMetrics"
            accessibilityLabel = "Measured window safe area"
            accessibilityTraits = .staticText
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            publishMetrics()
            DispatchQueue.main.async { [weak self] in self?.publishMetrics() }
        }
        override func layoutSubviews() { super.layoutSubviews(); publishMetrics() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); publishMetrics() }

        func publishMetrics() {
            guard let window, let manager = window.windowScene?.statusBarManager else { return }
            let bounds = window.bounds, safe = window.safeAreaInsets
            let status = window.convert(manager.statusBarFrame, from: nil)
            let metrics: [String: Any] = [
                "x": bounds.minX, "y": bounds.minY, "width": bounds.width, "height": bounds.height,
                "safeTop": safe.top, "safeBottom": safe.bottom,
                "statusHeight": status.height, "statusHidden": manager.isStatusBarHidden
            ]
            if let data = try? JSONSerialization.data(withJSONObject: metrics, options: .sortedKeys),
               let text = String(data: data, encoding: .utf8) { accessibilityValue = text }
        }
    }
}
#endif
