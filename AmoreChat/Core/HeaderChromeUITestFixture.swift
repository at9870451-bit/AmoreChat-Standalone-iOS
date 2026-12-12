#if DEBUG
import Foundation

/// Only seeds an isolated archive and applies a minimal, locally owned theme.
/// The shipping header/layout and every action remain unchanged during the test.
@MainActor enum HeaderChromeUITestFixture {
    static var enabled: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--isolated-ui-test") && args.contains("--header-glass-ui-test")
    }

    static func seed(root: URL) throws {
        guard enabled, root.lastPathComponent.hasPrefix("ChatUITest-"),
              root.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path) else {
            throw ThemeLocalError.invalidDocument
        }
        try MessageLayoutUITestFixture.seed(root: root)
    }

    static func applyTheme() async throws {
        guard enabled else { return }
        let manager = ThemeManager.shared
        guard manager.resourceScope == "1" else { throw ThemeLocalError.invalidDocument }
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-standalone.appearance"), index + 1 < args.count,
              ["light", "dark"].contains(args[index + 1]) else { throw ThemeLocalError.invalidDocument }
        ContextLibraryStore.shared.replace(ContextLibrary())
        let values = OperitThemeValues(strings: ["theme_mode": args[index + 1]],
            booleans: ["use_system_theme": false])
        guard await manager.applyTarget(values.document(over: .object([:])), target: nil, scope: manager.resourceScope) else {
            throw ThemeLocalError.invalidDocument
        }
    }
}
#endif
