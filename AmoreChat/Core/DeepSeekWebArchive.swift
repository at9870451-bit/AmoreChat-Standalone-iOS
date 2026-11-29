import Foundation

/// Disk-backed, ordered transfer with backpressure from WKScriptMessageHandlerWithReply.
/// No chat payload is accumulated in native bridge arrays or retained after cancellation.
final class DeepSeekWebArchive {
    private let directory: URL
    let url: URL
    private var handle: FileHandle?
    private var expectedBytes: Int?
    private var count = 0
    private var sequence = 0
    private var began = false
    private(set) var isFinished = false
    private let limit: Int

    init(root: URL = FileManager.default.temporaryDirectory,
         limit: Int = DeepSeekWebImportPolicy.maxArchiveBytes) throws {
        self.limit = limit
        directory = root.appendingPathComponent("AmoreChat-DeepSeek-" + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("official-export.zip")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: url.path, contents: nil,
                attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o600]) else {
                throw DeepSeekWebImportFailure.invalidBridge
            }
            handle = try FileHandle(forWritingTo: url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { discard() }

    func begin(expectedBytes: Int?) throws {
        guard !began, !isFinished, handle != nil else { throw DeepSeekWebImportFailure.invalidBridge }
        if let expectedBytes {
            guard expectedBytes >= 22 else { throw DeepSeekWebImportFailure.invalidBridge }
            guard expectedBytes <= limit else { throw DeepSeekWebImportFailure.archiveTooLarge }
        }
        self.expectedBytes = expectedBytes
        began = true
    }

    func append(sequence: Int, base64: String) throws {
        guard began, !isFinished, sequence == self.sequence, let handle,
              !base64.isEmpty, base64.utf8.count <= DeepSeekWebImportPolicy.maxBase64Characters,
              let data = Data(base64Encoded: base64), !data.isEmpty,
              data.count <= DeepSeekWebImportPolicy.chunkBytes else { throw DeepSeekWebImportFailure.invalidBridge }
        guard data.count <= limit - count else { throw DeepSeekWebImportFailure.archiveTooLarge }
        if let expectedBytes, data.count > expectedBytes - count { throw DeepSeekWebImportFailure.invalidBridge }
        if count == 0 {
            // Official ZIP v3 starts with a regular local file header (manifest), never HTML/JSON.
            guard data.count >= 4, data.prefix(4) == Data([0x50, 0x4b, 0x03, 0x04]) else {
                throw DeepSeekWebImportFailure.invalidBridge
            }
        }
        try handle.write(contentsOf: data)
        count += data.count
        self.sequence += 1
    }

    func finish() throws {
        guard began, !isFinished, count >= 22, let handle,
              expectedBytes == nil || expectedBytes == count else { throw DeepSeekWebImportFailure.invalidBridge }
        try handle.close()
        self.handle = nil
        isFinished = true
    }

    func discard() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: directory)
    }
}
