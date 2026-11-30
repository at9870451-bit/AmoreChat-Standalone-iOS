import Foundation

/// Background refresh storage is isolated from account snapshots and chat archives.
/// No Keychain access, login, API credentials, conversations or model generation.
actor BackgroundPublicConfigStore {
    private enum CacheError: Error { case tooLarge }
    static let shared = BackgroundPublicConfigStore()
    private let directory: URL
    private let maximumBytes = 262_144
    private var fileURL: URL { directory.appendingPathComponent("public-config.json") }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
            in: .userDomainMask)[0].appendingPathComponent("BackgroundPublicConfig", isDirectory: true)
    }

    func load(origin: URL, now: Date = Date()) -> BackgroundRefreshSnapshot? {
        do {
            let metadata = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
                  let size = metadata.fileSize, size > 0, size <= maximumBytes else { return nil }
            let bytes = try Data(contentsOf: fileURL)
            guard bytes.count <= maximumBytes else { return nil }
            let snapshot = try JSONDecoder().decode(BackgroundRefreshSnapshot.self, from: bytes)
            return snapshot.isUsable(origin: origin, now: now) ? snapshot : nil
        } catch { return nil }
    }

    func save(_ snapshot: BackgroundRefreshSnapshot, origin: URL) throws {
        try Task.checkCancellation()
        guard snapshot.isUsable(origin: origin, now: Date()) else { return }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= maximumBytes else { throw CacheError.tooLarge }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: attributes)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var folder = directory
        try folder.setResourceValues(excluded)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try Task.checkCancellation()
        try data.write(to: fileURL, options: options)
        var file = fileURL
        try file.setResourceValues(excluded)
    }
}
