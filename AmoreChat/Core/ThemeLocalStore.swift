import Foundation
import ImageIO

struct ThemeLocalState: Codable, Sendable {
    var applied: ThemeJSONValue?
    var draft: ThemeJSONValue?
    var favorites: [ThemeSummary] = []
    var personaApplied: [String: ThemeJSONValue]? = nil
    var personaDrafts: [String: ThemeJSONValue]? = nil
    /// 用户在「外观」里选了系统/深色：不再自动套默认粉色主题。
    var nativeAppearance: Bool? = nil
}

struct ThemeDownloadRecord: Codable, Sendable {
    let id: Int64
    let version: Int
    /// Keep the entire public detail response, including future protocol fields.
    let detail: ThemeJSONValue
    /// Rendering uses this lossless document with image references localized.
    let document: ThemeJSONValue
}

enum ThemeLocalError: LocalizedError {
    case unsafeFile, tooLarge, invalidImage, invalidDocument
    var errorDescription: String? {
        switch self {
        case .unsafeFile: "主题本机文件不可用或路径不安全。"
        case .tooLarge: "主题或图片超出本机安全大小限制。"
        case .invalidImage: "无法读取此图片，请选择有效的静态图片。"
        case .invalidDocument: "主题配置无效。"
        }
    }
}

/// Application Support only: not a purgeable URLCache and never an iCloud store.
/// All filenames are generated internally; reads reject symlinks and are bounded
/// again at the file handle, not merely by a racy file-size metadata check.
struct ThemeLocalStore: Sendable {
    static let maxDocumentBytes = 262_144
    static let maxImageBytes = 16 * 1024 * 1024
    static let maxStoredImageBytes = 4 * 1024 * 1024
    static let maxImageDimension = 2048
    let root: URL
    private let catalogueRoot: URL
    private let directoryAnchor: URL?

    /// Only the OS-provided home (or an explicitly injected test container) is
    /// trusted to contain system aliases such as /var -> /private/var. Never
    /// resolve the store root itself: it and all children remain untrusted.
    init(root: URL? = nil, account: Int64? = nil, trustedContainer: URL? = nil) {
        let requested = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AmoreChat/LocalThemes-v2", isDirectory: true)
        let container = trustedContainer ?? URL(fileURLWithPath: root == nil ? NSHomeDirectory() : "/", isDirectory: true)
        let anchor = container.standardizedFileURL.resolvingSymlinksInPath()
        let components = requested.pathComponents
        let prefixes = [container.pathComponents, anchor.pathComponents]
        if requested.isFileURL, container.isFileURL, !components.contains(".."), !components.contains("."),
           let prefix = prefixes.first(where: { components.starts(with: $0) }) {
            catalogueRoot = components.dropFirst(prefix.count).reduce(anchor) { $0.appendingPathComponent($1, isDirectory: true) }
            directoryAnchor = anchor
        } else {
            catalogueRoot = requested
            directoryAnchor = nil
        }
        if let account {
            self.root = catalogueRoot.appendingPathComponent("scopes", isDirectory: true)
                .appendingPathComponent("account-\(account)", isDirectory: true)
        } else if root == nil {
            self.root = catalogueRoot.appendingPathComponent("scopes/anonymous", isDirectory: true)
        } else {
            self.root = catalogueRoot
        }
    }

    private func checkedDirectory(_ url: URL, create: Bool) throws {
        let fm = FileManager.default
        guard let directoryAnchor, url.isFileURL,
              url.pathComponents.starts(with: directoryAnchor.pathComponents) else {
            throw ThemeLocalError.unsafeFile
        }
        // Check every component below the canonical container, including the
        // store root. Canonicalizing this whole path would trust injected links.
        var cursor = url
        while true {
            if fm.fileExists(atPath: cursor.path) {
                let values = try cursor.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw ThemeLocalError.unsafeFile }
            } else if cursor.path == directoryAnchor.path || (try? cursor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw ThemeLocalError.unsafeFile
            }
            if cursor.path == directoryAnchor.path { break }
            cursor.deleteLastPathComponent()
        }
        if create {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var excluded = url
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try excluded.setResourceValues(values)
        }
    }

    private func read(_ url: URL, limit: Int) throws -> Data {
        try checkedDirectory(url.deletingLastPathComponent(), create: false)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ThemeLocalError.unsafeFile }
        guard let size = values.fileSize, size > 0, size <= limit else { throw ThemeLocalError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= limit else { throw ThemeLocalError.tooLarge }
        }
        return data
    }

    private func write(_ data: Data, to url: URL, limit: Int) throws {
        guard !data.isEmpty, data.count <= limit else { throw ThemeLocalError.tooLarge }
        try checkedDirectory(url.deletingLastPathComponent(), create: true)
        if FileManager.default.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ThemeLocalError.unsafeFile }
        }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func stateURL(_ account: Int64?) -> URL {
        root.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(account.map { "account-\($0).json" } ?? "anonymous.json")
    }
    func state(account: Int64?) -> ThemeLocalState? {
        guard let data = try? read(stateURL(account), limit: 1_048_576) else { return nil }
        return try? JSONDecoder().decode(ThemeLocalState.self, from: data)
    }
    func save(_ state: ThemeLocalState, account: Int64?) throws {
        try write(JSONEncoder().encode(state), to: stateURL(account), limit: 1_048_576)
    }
    func catalogue() -> [ThemeSummary] {
        guard let data = try? read(catalogueRoot.appendingPathComponent("catalogue.json"), limit: 1_048_576) else { return [] }
        return (try? JSONDecoder().decode([ThemeSummary].self, from: data)) ?? []
    }
    func saveCatalogue(_ rows: [ThemeSummary]) throws {
        try write(JSONEncoder().encode(rows), to: catalogueRoot.appendingPathComponent("catalogue.json"), limit: 1_048_576)
    }
    private func downloadURL(_ id: Int64) -> URL {
        root.appendingPathComponent("downloads", isDirectory: true).appendingPathComponent("\(id).json")
    }
    func downloaded(_ id: Int64) -> ThemeDownloadRecord? {
        guard id > 0, let data = try? read(downloadURL(id), limit: 1_048_576),
              let record = try? JSONDecoder().decode(ThemeDownloadRecord.self, from: data), record.id == id,
              ThemeProtocol.decode(record.document) != nil else { return nil }
        return record
    }
    func downloadedIDs() -> Set<Int64> {
        let directory = root.appendingPathComponent("downloads", isDirectory: true)
        guard (try? checkedDirectory(directory, create: false)) != nil,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return Set(names.compactMap { name -> Int64? in
            guard name.hasSuffix(".json"), let id = Int64(name.dropLast(5)), id > 0,
                  downloaded(id) != nil else { return nil }
            return id
        })
    }
    func saveDownload(_ record: ThemeDownloadRecord) throws {
        guard record.id > 0 else { throw ThemeLocalError.invalidDocument }
        try write(JSONEncoder().encode(record), to: downloadURL(record.id), limit: 1_048_576)
    }

    func imageData(_ reference: String) throws -> Data {
        guard let filename = ThemeProtocol.localImageFilename(reference) else { throw ThemeLocalError.unsafeFile }
        return try read(root.appendingPathComponent("images", isDirectory: true).appendingPathComponent(filename),
                        limit: Self.maxStoredImageBytes)
    }
    func containsImage(_ reference: String) -> Bool { (try? imageData(reference)) != nil }

    /// Photos and remote rasters share the same metadata-free JPEG conversion.
    func saveImage(_ source: Data) throws -> String {
        let data = try Self.downsampledJPEG(source)
        let filename = UUID().uuidString.lowercased() + ".jpg"
        try write(data, to: root.appendingPathComponent("images", isDirectory: true).appendingPathComponent(filename),
                  limit: Self.maxStoredImageBytes)
        return "amoretheme://local/" + filename
    }

    /// Materialize a credential-free public HTTPS image with exactly the same
    /// bounded conversion and durable local reference used by PhotosPicker.
    func downloadImage(_ url: URL) async throws -> String {
        guard url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil, url.fragment == nil else {
            throw ThemeLocalError.unsafeFile
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: ModelNoRedirect.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: ModelNoRedirect.shared)
        guard let http = response as? HTTPURLResponse, http.url == url, http.statusCode == 200,
              ["image/png", "image/jpeg", "image/webp", "image/heic"].contains(http.mimeType?.lowercased() ?? ""),
              http.expectedContentLength <= Int64(Self.maxImageBytes) else {
            throw ThemeLocalError.invalidImage
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < Self.maxImageBytes else { throw ThemeLocalError.tooLarge }
            data.append(byte)
        }
        return try saveImage(data)
    }

    static func ownedFilename(_ reference: String) -> String? {
        let prefix = "amoretheme://owned/"
        guard reference.hasPrefix(prefix) else { return nil }
        let name = String(reference.dropFirst(prefix.count))
        guard let dot = name.lastIndex(of: "."),
              ["png", "mp4", "mov", "ttf", "otf", "ttc"].contains(String(name[name.index(after: dot)...])),
              let uuid = UUID(uuidString: String(name[..<dot])), uuid.uuidString.lowercased() == name[..<dot] else { return nil }
        return name
    }
    func ownedURL(_ reference: String) -> URL? {
        guard let name = Self.ownedFilename(reference) else { return nil }
        let url = root.appendingPathComponent("owned", isDirectory: true).appendingPathComponent(name)
        guard (try? checkedDirectory(url.deletingLastPathComponent(), create: false)) != nil,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, bytes > 0, bytes <= 30 * 1024 * 1024 else { return nil }
        return url
    }
    func saveOwned(_ data: Data, extension ext: String) throws -> String {
        guard ["png", "mp4", "mov", "ttf", "otf", "ttc"].contains(ext) else { throw ThemeLocalError.unsafeFile }
        let name = UUID().uuidString.lowercased() + "." + ext
        try write(data, to: root.appendingPathComponent("owned", isDirectory: true).appendingPathComponent(name), limit: 30 * 1024 * 1024)
        return "amoretheme://owned/" + name
    }
    func removeOwned(_ reference: String) {
        guard let url = ownedURL(reference) else { return }
        try? FileManager.default.removeItem(at: url)
    }
    static func ownedReferences(_ document: ThemeJSONValue?) -> Set<String> {
        guard let document else { return [] }
        switch document {
        case .object(let map): return map.values.reduce(into: Set<String>()) { $0.formUnion(ownedReferences($1)) }
        case .array(let array): return array.reduce(into: Set<String>()) { $0.formUnion(ownedReferences($1)) }
        case .string(let value): return value.hasPrefix("amoretheme://owned/") ? [value] : []
        default: return []
        }
    }

    static func downsampledJPEG(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= maxImageBytes else { throw ThemeLocalError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue <= 32_768, height.doubleValue <= 32_768,
              width.doubleValue * height.doubleValue <= 128_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxImageDimension, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw ThemeLocalError.invalidImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw ThemeLocalError.invalidImage
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= maxStoredImageBytes else { throw ThemeLocalError.tooLarge }
        return output as Data
    }
}
