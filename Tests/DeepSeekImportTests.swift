import XCTest
@testable import AmoreChatStandalone

/// SYNTHETIC fixture, shaped after deepseek-ai/chat-demo v3 format.ts/schema.ts.
/// This is NOT a real user's official export, and does not assert DeepSeek server compatibility.
final class DeepSeekImportTests: XCTestCase {
    private let stamp = "2026-01-05T09:00:00.000Z"

    private func example() -> (String, String, String) {
        let manifest = #"{"export_format_version":3}"#
        let index = #"[{"id":"synthetic-1","title":"测试会话","pinned":false,"message_count":4,"inserted_at":"2026-01-05T09:00:00.000Z","updated_at":"2026-01-05T09:00:00.000Z"}]"#
        let session = #"{"id":"synthetic-1","title":"测试会话","pinned":false,"current_message_id":4,"inserted_at":"2026-01-05T09:00:00.000Z","updated_at":"2026-01-05T09:00:00.000Z","messages":[{"id":1,"parent_id":null,"role":"USER","status":"FINISHED","thinking_enabled":false,"search_enabled":false,"accumulated_token_usage":0,"inserted_at":"2026-01-05T09:00:00.000Z","fragments":[{"type":"REQUEST","content":"你好"}]},{"id":2,"parent_id":1,"role":"ASSISTANT","status":"FINISHED","thinking_enabled":true,"search_enabled":false,"accumulated_token_usage":0,"inserted_at":"2026-01-05T09:00:00.000Z","fragments":[{"type":"THINK","content":"先思考","elapsed_secs":1.2},{"type":"RESPONSE","content":"你好！"}]},{"id":3,"parent_id":1,"role":"ASSISTANT","status":"FINISHED","thinking_enabled":false,"search_enabled":false,"accumulated_token_usage":0,"inserted_at":"2026-01-05T09:00:00.000Z","fragments":[{"type":"RESPONSE","content":"另一分支"}]},{"id":4,"parent_id":2,"role":"USER","status":"FINISHED","thinking_enabled":false,"search_enabled":false,"accumulated_token_usage":0,"inserted_at":"2026-01-05T09:00:00.000Z","fragments":[{"type":"REQUEST","content":"谢谢"}]}]}"#
        return (manifest, session, index)
    }

    /// Build a real single-disk ZIP. The archive count can require ZIP64 independently of member sizes.
    private func archive(_ files: [(String, String)], flag: UInt16 = 0,
                         externalMode: UInt32 = 0, localName: String? = nil,
                         zip64: Bool = false, descriptorSignature: Bool? = nil,
                         deflate: Bool = false) throws -> URL {
        var data = Data(), directory = Data()
        for (name, content) in files {
            let body = Data(content.utf8), path = Data(name.utf8)
            let local = Data((localName ?? name).utf8)
            let crc = body.reduce(UInt32(0xffffffff)) { previous, byte in
                var current = previous ^ UInt32(byte)
                for _ in 0..<8 { current = (current >> 1) ^ (current & 1 == 1 ? 0xedb88320 : 0) }
                return current
            } ^ UInt32(0xffffffff)
            var payload = body
            if deflate {
                // RFC 1951 stored blocks: a real raw DEFLATE stream, without relying on the decoder.
                payload = Data()
                var i = 0
                repeat {
                    let n = min(Int(UInt16.max), body.count - i)
                    payload.append(i + n == body.count ? 1 : 0)
                    payload.u16(UInt16(n)); payload.u16(~UInt16(n))
                    payload.append(body[i..<i + n]); i += n
                } while i < body.count
            }
            let offset = UInt64(data.count), c = UInt64(payload.count), u = UInt64(body.count)
            let descriptor = descriptorSignature != nil, flags = flag | (descriptor ? 8 : 0)
            var localExtra = Data(), centralExtra = Data()
            if zip64 {
                localExtra.u16(1); localExtra.u16(16)
                localExtra.u64(descriptor ? 0 : u); localExtra.u64(descriptor ? 0 : c)
                centralExtra.u16(1); centralExtra.u16(28)
                centralExtra.u64(u); centralExtra.u64(c); centralExtra.u64(offset); centralExtra.u32(0)
            }
            data.u32(0x04034b50); data.u16(zip64 ? 45 : 20); data.u16(flags); data.u16(deflate ? 8 : 0)
            data.u16(0); data.u16(0); data.u32(descriptor ? 0 : crc)
            data.u32(zip64 ? .max : descriptor ? 0 : UInt32(c)); data.u32(zip64 ? .max : descriptor ? 0 : UInt32(u))
            data.u16(UInt16(local.count)); data.u16(UInt16(localExtra.count)); data.append(local); data.append(localExtra)
            data.append(payload)
            if let signature = descriptorSignature {
                if signature { data.u32(0x08074b50) }
                data.u32(crc)
                if zip64 { data.u64(c); data.u64(u) } else { data.u32(UInt32(c)); data.u32(UInt32(u)) }
            }
            directory.u32(0x02014b50); directory.u16(0x032d); directory.u16(zip64 ? 45 : 20); directory.u16(flags)
            directory.u16(deflate ? 8 : 0); directory.u16(0); directory.u16(0); directory.u32(crc)
            directory.u32(zip64 ? .max : UInt32(c)); directory.u32(zip64 ? .max : UInt32(u))
            directory.u16(UInt16(path.count)); directory.u16(UInt16(centralExtra.count)); directory.u16(0)
            directory.u16(zip64 ? .max : 0); directory.u16(0); directory.u32(externalMode)
            directory.u32(zip64 ? .max : UInt32(offset)); directory.append(path); directory.append(centralExtra)
        }
        let start = UInt64(data.count)
        data.append(directory)
        if zip64 || files.count > Int(UInt16.max) {
            data.appendZIP64End(count: files.count, centralSize: directory.count, centralOffset: start,
                                endOffset: UInt64(data.count))
        } else {
            data.u32(0x06054b50); data.u16(0); data.u16(0)
            data.u16(UInt16(files.count)); data.u16(UInt16(files.count)); data.u32(UInt32(directory.count))
            data.u32(UInt32(start)); data.u16(0)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try data.write(to: url)
        return url
    }

    private func parse(_ files: [(String, String)]) throws -> DeepSeekImportResult {
        let url = try archive(files)
        defer { try? FileManager.default.removeItem(at: url) }
        return try DeepSeekImport.parse(url)
    }

    func testSyntheticExportMapsThinkingDatesBranchesAndDeduplicates() throws {
        let (manifest, session, index) = example()
        let files = [("manifest.json", manifest), ("chat_sessions/synthetic-1.json", session),
                     ("chat_session_index.json", index)]
        let result = try parse(files)
        XCTAssertEqual(result.sourceSessionCount, 1)
        XCTAssertEqual(result.sessions.count, 2) // current endpoint 4 + alternate leaf 3
        XCTAssertEqual(result.sessions.first?.messages.map(\.content), ["你好", "你好！", "谢谢"])
        XCTAssertEqual(result.sessions.first?.messages[1].reasoning, "先思考")
        let importedMessage = try XCTUnwrap(result.sessions.first?.messages.dropFirst().first)
        XCTAssertEqual(importedMessage.createdAt.timeIntervalSince1970, 1_767_603_600, accuracy: 1)
        XCTAssertEqual(result.sessions.last?.messages.last?.content, "另一分支")
        let replay = try parse(files)
        XCTAssertEqual(result.sessions.map(\.id), replay.sessions.map(\.id))
        XCTAssertEqual(result.merging(into: result.sessions).duplicates, 2)
        XCTAssertEqual(result.merging(into: result.sessions).added, 0)
    }

    func testHostedV3LayoutUsesNamedEntriesAndOptionalCurrentBranch() throws {
        let (manifest, session, _) = example()
        let minimalIndex = #"[{"id":"synthetic-1","pinned":true,"inserted_at":"2026-01-05T09:00:00.000Z","updated_at":"2026-01-05T09:00:00.000Z"}]"#
        let hostedSession = session.replacingOccurrences(of: "\"current_message_id\":4,", with: "")
            .replacingOccurrences(of: "\"updated_at\":\"\(stamp)\",", with: "")
        let result = try parse([("user.json", "{}"), ("chat_session_index.json", minimalIndex),
                                ("chat_sessions/synthetic-1.json", hostedSession), ("manifest.json", manifest)])
        let first = try XCTUnwrap(result.sessions.first)
        XCTAssertTrue(first.isPinned)
        XCTAssertEqual(first.messages.last?.content, "谢谢")
        XCTAssertEqual(first.messages.dropFirst().first?.reasoningDuration, 1.2)
    }

    func testRealDeflatePayloadAndUnorderedV3Entries() throws {
        // Python zipfile/ZIP_DEFLATED, no private data. Manifest deliberately last.
        let encoded = "UEsDBBQAAAAIAMBkeF3qDWnsPgAAAGIAAAAXAAAAY2hhdF9zZXNzaW9uX2luZGV4Lmpzb26LrlbKTFGyUipOzC3ISVXSUcrMK04tKklNiU8sAQobGRiZ6Roa6hoahRgYWIGRnoGBQRRQYWlBSiJhdbWxAFBLAwQUAAAACADAZHhd4bli+7QAAAAHAQAAGQAAAGNoYXRfc2Vzc2lvbnMvc2FtcGxlLmpzb26Vjd0KwjAMhV9l5HqTbogXvRNWcSCibt5MRIrLpND90GagiO9uOp9AEgg5J/nOG0wDErzuRosQAxniKWFjnjS5oJjeoyNsbppYz0S2StI0SbNKCDn3QghR82GH3usHepCX90wVMYzaYU+3sPWTtTG4YcafS3XiF0+aJh/iin1RblX+T17r9KNj+i+QXmMAn9TxrMqK7fvQE7usbdHaIWrd0EV1cVgtk9YhRrna7NaVgs+V6wtQSwMEFAAAAAgAwGR4XR/IYiMdAAAAGwAAAA0AAABtYW5pZmVzdC5qc29uq1ZKrSjILyqJT8svyk0siS9LLSrOzM9TsjKuBQBQSwECFAMUAAAACADAZHhd6g1p7D4AAABiAAAAFwAAAAAAAAAAAAAAgAEAAAAAY2hhdF9zZXNzaW9uX2luZGV4Lmpzb25QSwECFAMUAAAACADAZHhd4bli+7QAAAAHAQAAGQAAAAAAAAAAAAAAgAFzAAAAY2hhdF9zZXNzaW9ucy9zYW1wbGUuanNvblBLAQIUAxQAAAAIAMBkeF0fyGIjHQAAABsAAAANAAAAAAAAAAAAAACAAV4BAABtYW5pZmVzdC5qc29uUEsFBgAAAAADAAMAxwAAAKYBAAAAAA=="
        let data = try XCTUnwrap(Data(base64Encoded: encoded))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let result = try DeepSeekImport.parse(url)
        XCTAssertEqual(result.sessions.first?.messages.first?.content, "Hello from ZIP64-free DEFLATE")
    }

    @MainActor func testCommitMergesWithoutOverwritingLocalDraftAndDeduplicates() async throws {
        let (manifest, session, index) = example()
        let result = try parse([("manifest.json", manifest), ("chat_sessions/synthetic-1.json", session),
                                ("chat_session_index.json", index)])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ChatArchive(root: root)
        let controller = ChatController(archive: archive, backend: UnconfiguredBackend())
        await controller.load()
        controller.newChat()
        let localID = try XCTUnwrap(controller.currentID)
        controller.draft = "本地未发送草稿"
        let first = try await controller.importDeepSeek(result)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.duplicates, 0)
        let second = try await controller.importDeepSeek(result)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.duplicates, 2)
        let saved = try await archive.load()
        XCTAssertEqual(saved.count, 3)
        XCTAssertEqual(saved.first(where: { $0.id == localID })?.draft, "本地未发送草稿")
        XCTAssertEqual(controller.currentID, localID)
    }

    func testUnknownFragmentsAndNonfinishedStatesArePreservedNotSilentlyLost() throws {
        let (manifest, session, index) = example()
        let result = try parse([("manifest.json", manifest),
             ("chat_sessions/synthetic-1.json", session.replacingOccurrences(of: "\"RESPONSE\"", with: "\"SYNTHETIC_FUTURE_TYPE\"")),
             ("chat_session_index.json", index)])
        XCTAssertEqual(result.preservedFragmentCount, 2)
        XCTAssertTrue(result.warnings.contains { $0.contains("未知类型") })
        let metadata = try XCTUnwrap(result.sessions.first?.messages[1].attachments.first)
        XCTAssertEqual(metadata.type, "application/json")
        XCTAssertTrue(try String(contentsOf: metadata.localURL, encoding: .utf8).contains("SYNTHETIC_FUTURE_TYPE"))
        let failed = try parse([("manifest.json", manifest),
             ("chat_sessions/synthetic-1.json", session.replacingOccurrences(of: "\"FINISHED\"", with: "\"FAILED\"")),
             ("chat_session_index.json", index)])
        XCTAssertEqual(failed.sessions.first?.messages.first?.status, .failed)
        XCTAssertFalse(failed.warnings.isEmpty)
        XCTAssertThrowsError(try parse([("manifest.json", manifest),
             ("chat_sessions/synthetic-1.json", session)]))
    }

    func testOfficialFileFragmentStagesOriginalWarnsMissingAndDiscardsPreview() throws {
        let (manifest, session, index) = example()
        let file = #"{"type":"FILE","files":[{"id":"synthetic-image","file_name":"invented.webp","export_path":"chat_sessions/synthetic-1_files/invented.webp","is_image":true},{"id":"synthetic-absent","file_name":"absent.txt","export_path":null,"is_image":false}]}"#
        let withFiles = session.replacingOccurrences(of: #"{"type":"REQUEST","content":"你好"}"#, with: file)
        let result = try parse([("manifest.json", manifest), ("chat_session_index.json", index),
            ("chat_sessions/synthetic-1.json", withFiles),
            ("chat_sessions/synthetic-1_files/invented.webp", "SYNTHETIC-WEBP-TEST-BYTES")])
        XCTAssertEqual(result.attachmentCount, 1)
        XCTAssertEqual(result.missingAttachmentCount, 1)
        XCTAssertEqual(result.preservedFragmentCount, 1)
        let attachments = try XCTUnwrap(result.sessions.first?.messages.first?.attachments)
        XCTAssertEqual(attachments.filter { $0.type == "application/json" }.count, 1)
        let original = try XCTUnwrap(attachments.first { $0.type != "application/json" })
        XCTAssertEqual(try Data(contentsOf: original.localURL), Data("SYNTHETIC-WEBP-TEST-BYTES".utf8))
        XCTAssertTrue(result.staging?.owns(original.localURL) == true)
        let directory = try XCTUnwrap(result.staging?.directory)
        result.staging?.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertFalse(result.staging?.owns(original.localURL) == true)
    }

    func testZIP64V3AndBothDescriptorFormsStreamAcrossBlocks() throws {
        let (manifest, session, index) = example()
        let files = [("manifest.json", manifest), ("chat_sessions/synthetic-1.json", session),
                     ("chat_session_index.json", index)]
        let url = try archive(files, zip64: true, deflate: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try DeepSeekImport.parse(url)
        XCTAssertEqual(result.sessions.first?.messages.map(\.content), ["你好", "你好！", "谢谢"])
        XCTAssertEqual(result.sessions.count, 2)

        let content = String(repeating: "abc", count: 100_000), expected = Data(content.utf8)
        for wide in [false, true] {
            for signature in [false, true] {
                let url = try archive([("payload.bin", content)], zip64: wide,
                                      descriptorSignature: signature, deflate: true)
                let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: output) }
                let zip = try DeepSeekImportZIP(url: url), entry = try XCTUnwrap(zip.entries.first)
                var total = 0, calls = 0
                try zip.stream(entry) { chunk in
                    XCTAssertFalse(chunk.isEmpty); XCTAssertLessThanOrEqual(chunk.count, 64 * 1_024)
                    XCTAssertEqual(chunk, expected[total..<total + chunk.count]); total += chunk.count; calls += 1
                }
                XCTAssertEqual(total, expected.count); XCTAssertGreaterThan(calls, 1)
                try zip.extract(entry, to: output)
                XCTAssertEqual(try Data(contentsOf: output), expected)
            }
        }
    }

    func testClassicMaximumCountAndMoreThan65535ZIP64Entries() throws {
        for count in [65_535, 65_536] {
            let url = try archive((0..<count).map { ("e\($0)", "") }) // only the latter has a ZIP64 end record
            defer { try? FileManager.default.removeItem(at: url) }
            let zip = try DeepSeekImportZIP(url: url)
            XCTAssertEqual(zip.entries.count, count)
            XCTAssertEqual(zip.entries.first?.path, "e0")
            XCTAssertEqual(zip.entries.last?.path, "e\(count - 1)")
            XCTAssertTrue(try zip.read(XCTUnwrap(zip.entries.last)).isEmpty)
        }
    }

    func testSparseZIP64MemberAndOffsetsPast4GiBWithoutMaterializingPayload() throws {
        // A valid 4 GiB + 17 byte STORE member backed by a sparse hole; the second member
        // exercises an offset-only ZIP64 extra. Do not iterate or allocate the huge member.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: url) }
        let size = UInt64(UInt32.max) + 18, zeroCRC: UInt32 = 0x671bcf4d // zlib crc32_combine64
        func local(_ name: String, _ length: UInt32, _ crc: UInt32, _ extra: Data) -> Data {
            var d = Data(); d.u32(0x04034b50); d.u16(45); d.u16(0); d.u16(0); d.u16(0); d.u16(0)
            d.u32(crc); d.u32(length); d.u32(length); d.u16(UInt16(name.utf8.count)); d.u16(UInt16(extra.count))
            d.append(contentsOf: name.utf8); d.append(extra); return d
        }
        func central(_ name: String, _ length: UInt32, _ crc: UInt32, _ offset: UInt32, _ extra: Data) -> Data {
            var d = Data(); d.u32(0x02014b50); d.u16(45); d.u16(45); d.u16(0); d.u16(0); d.u16(0); d.u16(0)
            d.u32(crc); d.u32(length); d.u32(length); d.u16(UInt16(name.utf8.count)); d.u16(UInt16(extra.count))
            d.u16(0); d.u16(0); d.u16(0); d.u32(0); d.u32(offset); d.append(contentsOf: name.utf8); d.append(extra)
            return d
        }
        var sizes = Data(); sizes.u16(1); sizes.u16(16); sizes.u64(size); sizes.u64(size)
        let first = local("zeros", .max, zeroCRC, sizes), secondOffset = UInt64(first.count) + size
        try first.write(to: url)
        let writer = try FileHandle(forWritingTo: url)
        do {
            try writer.seek(toOffset: secondOffset)
            var tail = local("tail", 1, 0x4ad0cf31, Data()); tail.append(0x42)
            let centralOffset = secondOffset + UInt64(tail.count)
            var offset = Data(); offset.u16(1); offset.u16(8); offset.u64(secondOffset)
            let directory = central("zeros", .max, zeroCRC, 0, sizes) + central("tail", 1, 0x4ad0cf31, .max, offset)
            tail.append(directory)
            tail.appendZIP64End(count: 2, centralSize: directory.count, centralOffset: centralOffset,
                                endOffset: centralOffset + UInt64(directory.count))
            try writer.write(contentsOf: tail); try writer.close()
        } catch { try? writer.close(); throw error }
        let zip = try DeepSeekImportZIP(url: url)
        XCTAssertEqual(zip.entries.count, 2)
        let large = try XCTUnwrap(zip.entries.first), small = try XCTUnwrap(zip.entries.last)
        XCTAssertEqual(large.expandedSize, size)
        XCTAssertEqual(try zip.read(small), Data([0x42]))
        enum Stop: Error { case probeComplete }
        var calls = 0
        XCTAssertThrowsError(try zip.stream(large) { chunk in
            calls += 1; XCTAssertEqual(chunk, Data(count: 64 * 1_024)); throw Stop.probeComplete
        }) { XCTAssertTrue($0 is Stop) }
        XCTAssertEqual(calls, 1)
    }

    func testZIP64RejectsCorruptExtraLocatorExtentAndDescriptorAndDropsPartialOutput() throws {
        let url = try archive([("a.txt", "abc")], zip64: true, descriptorSignature: true, deflate: true)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: output) }
        let original = try Data(contentsOf: url)
        func location(_ signature: [UInt8]) throws -> Int {
            try XCTUnwrap(original.range(of: Data(signature))).lowerBound
        }
        let localExtra = 30 + 5, payload = localExtra + 20
        let directory = try location([0x50, 0x4b, 0x01, 0x02]), centralExtra = directory + 46 + 5
        let descriptor = try location([0x50, 0x4b, 0x07, 0x08])
        let zip64End = try location([0x50, 0x4b, 0x06, 0x06]), locator = zip64End + 56
        let corruptions: [(String, Int, UInt8)] = [
            ("missing local ZIP64", localExtra, 2), ("truncated central extra", centralExtra + 2, 27),
            ("invalid local size", localExtra + 4, 9), ("invalid central offset", centralExtra + 27, 0xff),
            ("split member", centralExtra + 28, 1), ("descriptor size", descriptor + 8, 99),
            ("impossible count", zip64End + 39, 0xff), ("impossible directory start", zip64End + 55, 0xff),
            ("truncated ZIP64 EOCD", zip64End + 4, 43), ("locator overflow", locator + 15, 0xff),
            ("split locator", locator + 16, 2), ("inconsistent legacy count", locator + 20 + 11, 0)
        ]
        for (reason, i, value) in corruptions {
            var bad = original; bad[i] = value
            try bad.write(to: url, options: .atomic)
            XCTAssertThrowsError(try DeepSeekImportZIP(url: url), reason)
        }
        // The headers and advertised lengths still match, but one data byte has the wrong CRC.
        var bad = original; bad[payload + 5] ^= 1
        try bad.write(to: url, options: .atomic)
        let crcZIP = try DeepSeekImportZIP(url: url), entry = try XCTUnwrap(crcZIP.entries.first)
        XCTAssertThrowsError(try crcZIP.extract(entry, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        bad = original; bad[payload] = 7 // reserved DEFLATE block type
        try bad.write(to: url, options: .atomic)
        let damaged = try DeepSeekImportZIP(url: url)
        XCTAssertThrowsError(try damaged.read(XCTUnwrap(damaged.entries.first)))
        XCTAssertThrowsError(try damaged.stream(entry) { _ in XCTFail("foreign archive entry emitted bytes") })
    }

    func testV3LongTranscriptWideBranchTreeAndExpandedTextBeyondTwoGiB() throws {
        let depth = 5_001, alternatives = 257, sharedText = String(repeating: "r", count: 8 * 1_024 * 1_024)
        let id = "large-session"
        let messages: [[String: Any]] = (1...depth + alternatives).map { i in
            let user = i <= depth && i % 2 == 1
            let parent: Any = i == 1 ? NSNull() as Any : (i <= depth ? i - 1 : 1)
            return ["id": i, "parent_id": parent, "role": user ? "USER" : "ASSISTANT",
                    "status": "FINISHED", "inserted_at": stamp,
                    "fragments": [["type": user ? "REQUEST" : "RESPONSE", "content": i == 1 ? sharedText : "m\(i)"]]]
        }
        let source: [String: Any] = ["id": id, "title": "long", "messages": messages,
                                     "current_message_id": depth, "inserted_at": stamp]
        let index: [[String: Any]] = [["id": id, "message_count": messages.count, "inserted_at": stamp, "updated_at": stamp]]
        func json(_ value: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let result = try parse([("manifest.json", #"{"export_format_version":3}"#),
                                ("chat_session_index.json", try json(index)), ("chat_sessions/\(id).json", try json(source))])
        defer { result.staging?.discard() }
        let current = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(current.messages.count, depth); XCTAssertEqual(current.messages.last?.content, "m\(depth)")
        XCTAssertEqual(result.branchCount, alternatives); XCTAssertEqual(result.messageCount, depth + 2 * alternatives)
        XCTAssertGreaterThan(result.sessions.count * sharedText.utf8.count, 2 * 1_024 * 1_024 * 1_024)
        XCTAssertTrue(result.sessions.allSatisfy { $0.messages.first?.id == current.messages.first?.id })
        XCTAssertEqual(result.sessions.last?.messages.last?.content, "m\(depth + alternatives)")
    }

    func testZipTraversalDuplicateSymlinkEncryptedAndVersionRejected() throws {
        let (manifest, session, index) = example()
        for entries in [[("manifest.json", manifest), ("../escaped", "secret")],
                        [("manifest.json", manifest), ("manifest.json", manifest)],
                        [("manifest.json", manifest), ("chat_sessions/synthetic-1.json", session),
                         ("chat_session_index.json", index), ("unknown.json", "{}")]] {
            let url = try archive(entries)
            XCTAssertThrowsError(try DeepSeekImport.parse(url))
            try? FileManager.default.removeItem(at: url)
        }
        let encrypted = try archive([("manifest.json", manifest)], flag: 1)
        XCTAssertThrowsError(try DeepSeekImport.parse(encrypted)) { error in
            guard case DeepSeekImportError.encryptedZIP = error else { return XCTFail("Wrong error: \(error)") }
        }
        try? FileManager.default.removeItem(at: encrypted)
        let symlink = try archive([("manifest.json", manifest)], externalMode: 0xa1ff0000)
        XCTAssertThrowsError(try DeepSeekImport.parse(symlink))
        try? FileManager.default.removeItem(at: symlink)
        let mismatchedHeader = try archive([("manifest.json", manifest)], localName: "other-namex")
        XCTAssertThrowsError(try DeepSeekImport.parse(mismatchedHeader))
        try? FileManager.default.removeItem(at: mismatchedHeader)
        XCTAssertThrowsError(try parse([("manifest.json", #"{"export_format_version":99}"#),
                                        ("chat_sessions/synthetic-1.json", session), ("chat_session_index.json", index)]))
    }
}

private extension Data {
    mutating func u16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func u32(_ value: UInt32) {
        u16(UInt16(truncatingIfNeeded: value)); u16(UInt16(truncatingIfNeeded: value >> 16))
    }
    mutating func u64(_ value: UInt64) {
        u32(UInt32(truncatingIfNeeded: value)); u32(UInt32(truncatingIfNeeded: value >> 32))
    }
    mutating func appendZIP64End(count: Int, centralSize: Int, centralOffset: UInt64, endOffset: UInt64) {
        u32(0x06064b50); u64(44); u16(45); u16(45); u32(0); u32(0)
        u64(UInt64(count)); u64(UInt64(count)); u64(UInt64(centralSize)); u64(centralOffset)
        u32(0x07064b50); u32(0); u64(endOffset); u32(1)
        u32(0x06054b50); u16(0); u16(0); u16(.max); u16(.max); u32(.max); u32(.max); u16(0)
    }
}
