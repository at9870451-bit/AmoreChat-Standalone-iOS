import XCTest
import UIKit
@testable import AmoreChatStandalone

@MainActor final class ThemeLocalStoreTests: XCTestCase {
    private struct ContainerFixture {
        let sandbox: URL
        let container: URL
        let root: URL
        let canonicalRoot: URL
        var store: ThemeLocalStore { ThemeLocalStore(root: root, trustedContainer: container) }
    }

    /// Synthetic /var -> /private/var, with Library/Application Support absent.
    /// Only this caller-supplied container is trusted; the store is never resolved.
    private func fixture() throws -> ContainerFixture {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: sandbox) }
        let physical = sandbox.appendingPathComponent("private/var", isDirectory: true)
        let suffix = "mobile/Containers/Data/Application/" + UUID().uuidString
        try fm.createDirectory(at: physical.appendingPathComponent(suffix), withIntermediateDirectories: true)
        let alias = sandbox.appendingPathComponent("var", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: physical)
        let container = alias.appendingPathComponent(suffix, isDirectory: true)
        let relative = "Library/Application Support/AmoreChat/LocalThemes-v2"
        return ContainerFixture(sandbox: sandbox, container: container,
                                root: container.appendingPathComponent(relative, isDirectory: true),
                                canonicalRoot: physical.appendingPathComponent(suffix + "/" + relative, isDirectory: true))
    }

    private var solid: ThemeJSONValue { .object(["user_bubble": .object(["bg": .string("#123456")])]) }
    private func png() throws -> Data {
        try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }.pngData())
    }
    private func assertUnsafe(_ operation: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            guard case ThemeLocalError.unsafeFile = error else {
                XCTFail("Expected unsafeFile, got \(error)", file: file, line: line); return
            }
        }
    }

    func testSystemParentAliasAllowsFirstSolidSaveAndApply() async throws {
        let f = try fixture(), store = f.store
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.canonicalRoot.path))
        // An ordinary injected root still rejects a symlink in ANY ancestor.
        assertUnsafe { try ThemeLocalStore(root: f.root).save(ThemeLocalState(draft: solid), account: nil) }
        XCTAssertEqual(store.root.path, f.canonicalRoot.path)
        try store.save(ThemeLocalState(draft: solid), account: nil)
        XCTAssertEqual(store.state(account: nil)?.draft, solid)
        let manager = ThemeManager(store: store)
        let ok = await manager.applyTarget(solid, target: nil, scope: "anonymous")
        XCTAssertTrue(ok)
        XCTAssertNil(manager.lastError)
        XCTAssertNil(store.state(account: nil)?.draft)
        XCTAssertEqual(store.state(account: nil)?.applied, manager.currentDocument)
        XCTAssertNotNil(ThemeManager(store: f.store).currentDocument)
    }

    func testAliasedContainerImagesOwnedResourcesApplyReloadAndCleanup() async throws {
        let f = try fixture(), store = f.store
        let local = try store.saveImage(png())
        XCTAssertFalse(try store.imageData(local).isEmpty)
        let payloads: [(String, Data)] = [("png", try png()), ("ttf", Data("synthetic-font".utf8)),
                                          ("mp4", Data("synthetic-video".utf8))]
        let refs = try payloads.map { try store.saveOwned($0.1, extension: $0.0) }
        for (ref, payload) in zip(refs, payloads) {
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.ownedURL(ref))), payload.1)
        }
        let values = OperitThemeValues(strings: ["custom_ai_avatar_uri": refs[0], "custom_font_path": refs[1],
                                                "background_image_uri": refs[2], "background_media_type": "video"],
                                       booleans: ["use_background_image": true])
        let doc = values.document(over: .object(["background": .object(["imageUrl": .string(local)])]))
        let manager = ThemeManager(store: store)
        XCTAssertTrue(manager.saveTargetDraft(doc, target: nil, scope: "anonymous"))
        let ok = await manager.applyTarget(doc, target: nil, scope: "anonymous")
        XCTAssertTrue(ok)
        manager.discardStaged(Set(refs))
        let reloaded = ThemeManager(store: f.store)
        XCTAssertEqual(reloaded.currentDocument, manager.currentDocument)
        for ref in refs { XCTAssertNotNil(reloaded.ownedURL(ref)) }
        XCTAssertTrue(f.store.containsImage(local))
    }

    func testFirstCreationAndAccountScopesRemainIsolated() async throws {
        let f = try fixture()
        let first = ThemeLocalStore(root: f.root, account: 41, trustedContainer: f.container)
        let second = ThemeLocalStore(root: f.root, account: 42, trustedContainer: f.container)
        let image = try first.saveImage(png())
        let owned = try first.saveOwned(Data("font".utf8), extension: "otf")
        let manager = ThemeManager(store: first, account: 41)
        XCTAssertTrue(manager.saveTargetDraft(solid, target: nil, scope: "41"))
        XCTAssertFalse(manager.saveTargetDraft(.object([:]), target: nil, scope: "42"))
        let wrongScope = await manager.applyTarget(solid, target: nil, scope: "42")
        XCTAssertFalse(wrongScope)
        let ok = await manager.applyTarget(solid, target: nil, scope: "41")
        XCTAssertTrue(ok)
        XCTAssertEqual(first.state(account: 41)?.applied, manager.currentDocument)
        XCTAssertNil(first.state(account: 42))
        XCTAssertNil(second.state(account: 41))
        XCTAssertNil(second.ownedURL(owned))
        XCTAssertFalse(second.containsImage(image))
        try second.save(ThemeLocalState(draft: .object([:])), account: 42)
        XCTAssertNotNil(second.state(account: 42)?.draft)
        XCTAssertNil(first.state(account: 41)?.draft)
        try first.saveCatalogue([])
        XCTAssertEqual(second.catalogue().count, 0)
    }

    func testRootAndInternalDirectoryLinksNeverWriteOutsideContainer() throws {
        let image = try png()
        for component in ["root", "owned", "images", "accounts", "scopes", "intermediate"] {
            let f = try fixture(), fm = FileManager.default
            let store = component == "scopes"
                ? ThemeLocalStore(root: f.root, account: 41, trustedContainer: f.container) : f.store
            let outside = f.sandbox.appendingPathComponent("outside", isDirectory: true)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            let link: URL
            switch component {
            case "root": link = f.canonicalRoot
            case "intermediate": link = f.canonicalRoot.deletingLastPathComponent()
            default: link = f.canonicalRoot.appendingPathComponent(component, isDirectory: true)
            }
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: outside)
            // Both an already-created store and a new store must reject the link.
            for current in [store, ThemeLocalStore(root: f.root, account: component == "scopes" ? 41 : nil,
                                                   trustedContainer: f.container)] {
                switch component {
                case "owned": assertUnsafe { _ = try current.saveOwned(Data("font".utf8), extension: "ttf") }
                case "images": assertUnsafe { _ = try current.saveImage(image) }
                default: assertUnsafe { try current.save(ThemeLocalState(draft: solid), account: nil) }
                }
            }
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: outside.path).isEmpty, component)
        }
    }

    func testInjectedRootAndResourceFileSymlinksAreRejected() throws {
        let f = try fixture(), fm = FileManager.default
        let store = ThemeLocalStore(root: f.canonicalRoot)
        let image = try store.saveImage(png())
        let owned = try store.saveOwned(Data("font".utf8), extension: "ttf")
        try store.save(ThemeLocalState(draft: solid), account: nil)
        let outside = f.sandbox.appendingPathComponent("outside.bin")
        let original = Data("external-unchanged".utf8)
        try original.write(to: outside)
        let paths = [try XCTUnwrap(store.ownedURL(owned)),
                     store.root.appendingPathComponent("images/" + (try XCTUnwrap(ThemeProtocol.localImageFilename(image)))),
                     store.root.appendingPathComponent("accounts/anonymous.json")]
        for path in paths {
            try fm.removeItem(at: path)
            try fm.createSymbolicLink(at: path, withDestinationURL: outside)
        }
        XCTAssertNil(store.ownedURL(owned))
        XCTAssertThrowsError(try store.imageData(image))
        XCTAssertNil(store.state(account: nil))
        assertUnsafe { try store.save(ThemeLocalState(draft: solid), account: nil) }
        XCTAssertEqual(try Data(contentsOf: outside), original)
        let injectedLink = f.sandbox.appendingPathComponent("injected-root", isDirectory: true)
        try fm.createSymbolicLink(at: injectedLink, withDestinationURL: f.canonicalRoot)
        assertUnsafe { try ThemeLocalStore(root: injectedLink).save(ThemeLocalState(draft: solid), account: nil) }
        let escape = ThemeLocalStore(root: f.sandbox.appendingPathComponent("outside-store"), trustedContainer: f.container)
        assertUnsafe { try escape.save(ThemeLocalState(draft: solid), account: nil) }
        XCTAssertFalse(fm.fileExists(atPath: escape.root.path))
    }

    func testInvalidAndMissingLegacyReferencesCannotSilentlyApplyOrLoseDraft() async throws {
        let f = try fixture(), store = f.store
        let original = try store.saveOwned(Data("original-font".utf8), extension: "ttf")
        let valid = OperitThemeValues(strings: ["custom_font_path": original]).document(over: solid)
        let manager = ThemeManager(store: store)
        let initial = await manager.applyDocument(valid)
        XCTAssertTrue(initial)
        let applied = manager.currentDocument
        let references = ["amoretheme://owned/../outside.ttf", "amoretheme://owned/%2e%2e/outside.ttf",
                          "amoretheme://owned/" + UUID().uuidString.lowercased() + ".ttf",
                          "amoretheme://local/../outside.jpg",
                          "amoretheme://local/" + UUID().uuidString.lowercased() + ".jpg"]
        XCTAssertNil(store.ownedURL("file:///tmp/outside.ttf"))
        for reference in references {
            let draft = OperitThemeValues(strings: ["custom_font_path": reference]).document(over: solid)
            XCTAssertTrue(manager.saveTargetDraft(draft, target: nil, scope: "anonymous"))
            let ok = await manager.applyTarget(draft, target: nil, scope: "anonymous")
            XCTAssertFalse(ok, reference)
            XCTAssertEqual(manager.currentDocument, applied)
            XCTAssertEqual(store.state(account: nil)?.applied, applied)
            XCTAssertEqual(store.state(account: nil)?.draft, draft)
            manager.discardStaged([original])
            XCTAssertNotNil(store.ownedURL(original))
        }
    }

    func testFailedStateWriteKeepsAppliedDraftAndStagedFiles() async throws {
        let f = try fixture(), store = f.store, fm = FileManager.default
        let manager = ThemeManager(store: store)
        let initial = await manager.applyDocument(solid)
        XCTAssertTrue(initial)
        let applied = manager.currentDocument
        let resource = try manager.saveOwned(Data("new-font".utf8), extension: "ttf")
        let draft = OperitThemeValues(strings: ["custom_font_path": resource]).document(over: solid)
        XCTAssertTrue(manager.saveTargetDraft(draft, target: nil, scope: "anonymous"))
        let accounts = store.root.appendingPathComponent("accounts", isDirectory: true)
        let preserved = store.root.appendingPathComponent("preserved-accounts", isDirectory: true)
        let before = try Data(contentsOf: accounts.appendingPathComponent("anonymous.json"))
        try fm.moveItem(at: accounts, to: preserved)
        let outside = f.sandbox.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: accounts, withDestinationURL: outside)
        let ok = await manager.applyTarget(draft, target: nil, scope: "anonymous")
        XCTAssertFalse(ok)
        XCTAssertEqual(manager.lastError, ThemeLocalError.unsafeFile.errorDescription)
        XCTAssertEqual(manager.currentDocument, applied)
        XCTAssertEqual(manager.draftDocument, draft)
        XCTAssertNotNil(manager.ownedURL(resource))
        XCTAssertEqual(try Data(contentsOf: preserved.appendingPathComponent("anonymous.json")), before)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
    }
}
