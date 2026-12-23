import Foundation

/// Local storage for generated mini-apps. Each app lives in
/// Application Support/AmoreChatStandalone/MiniApps/<id>/ with index.html,
/// manifest.json and state.json, so reopening it keeps its saved state.
struct MiniAppStore: Sendable {
    static let shared = MiniAppStore()
    let root: URL

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AmoreChatStandalone", isDirectory: true)
        self.root = base.appendingPathComponent("MiniApps", isDirectory: true)
    }

    struct Prepared: Sendable {
        let directory: URL
        let htmlURL: URL
    }

    /// Writes index.html and manifest.json only when their content changed, so
    /// reopening an app never resets its saved state.
    func prepare(_ draft: MiniAppDraft, id: String) throws -> Prepared {
        let directory = self.directory(for: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let htmlURL = directory.appendingPathComponent("index.html")
        let htmlData = Data(draft.html.utf8)
        if (try? Data(contentsOf: htmlURL)) != htmlData {
            try htmlData.write(to: htmlURL, options: [.atomic])
        }
        if let manifest = draft.manifestText {
            let manifestURL = directory.appendingPathComponent("manifest.json")
            let manifestData = Data(manifest.utf8)
            if (try? Data(contentsOf: manifestURL)) != manifestData {
                try manifestData.write(to: manifestURL, options: [.atomic])
            }
        }
        return Prepared(directory: directory, htmlURL: htmlURL)
    }

    func loadState(id: String) -> [String: Any]? {
        let url = directory(for: id).appendingPathComponent("state.json")
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return value
    }

    func saveState(id: String, state: [String: Any]) {
        let dir = directory(for: id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard JSONSerialization.isValidJSONObject(state),
              let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        else { return }
        try? data.write(to: dir.appendingPathComponent("state.json"), options: [.atomic])
    }

    /// Writes a file exported from a mini-app (`PolarisRoom.saveFile`) into
    /// Documents/Exports so it is reachable from Files. Returns the stored name.
    func saveExport(name: String, base64: String, exportsDirectory: URL? = nil) -> String? {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              data.count <= 64 * 1024 * 1024 else { return nil }
        let directory = exportsDirectory ?? Self.defaultExportsDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let clean = Self.safeComponent(name)
        let finalName = clean.isEmpty ? "小手机文件" : clean
        let ns = finalName as NSString
        var candidate = finalName
        var attempt = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            let suffix = ns.pathExtension.isEmpty ? "" : ".\(ns.pathExtension)"
            candidate = "\(ns.deletingPathExtension)-\(attempt)\(suffix)"
            attempt += 1
            if attempt > 999 { return nil }
        }
        do { try data.write(to: directory.appendingPathComponent(candidate), options: [.atomic]) }
        catch { return nil }
        return candidate
    }

    static func defaultExportsDirectory() -> URL {
        (FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Exports", isDirectory: true)
    }

    static func safeComponent(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for bad in ["/", "\\", ":", "\0"] {
            value = value.replacingOccurrences(of: bad, with: "_")
        }
        while value.hasPrefix(".") { value.removeFirst() }
        return String(value.prefix(120))
    }

    private func directory(for id: String) -> URL {
        root.appendingPathComponent(Self.safeComponent(id), isDirectory: true)
    }
}
