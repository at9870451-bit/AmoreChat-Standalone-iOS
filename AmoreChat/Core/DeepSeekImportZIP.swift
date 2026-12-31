import Foundation
import Compression

/// ZIP32/ZIP64 importer for the documented DeepSeek v3 export layout.
/// Entry payloads remain mapped and are decoded in chunks; extracted files are written only
/// to importer-generated private temporary filenames, never a path supplied by the ZIP.
struct DeepSeekImportZIP {
    struct Entry {
        let path: String
        let method: UInt16
        let flags: UInt16
        let crc: UInt32
        let compressed: UInt64
        let expandedSize: UInt64
        // The existing attachment model's optional metadata count is a platform Int.
        var expanded: Int? { Int(exactly: expandedSize) }
        fileprivate let owner: UUID
        fileprivate let offset: Int
        fileprivate var dataStart = 0
        fileprivate let wideSizes: Bool
        fileprivate let name: Data
    }

    private let bytes: Data
    private let owner = UUID()
    let entries: [Entry]

    /// The mapped Data can be indexed only after the on-disk UInt64 offsets have been
    /// checked against its actual length. Directory counts never drive allocation.
    private static func directory(in data: Data) throws -> (range: Range<Int>, count: UInt64) {
        guard data.count >= 22 else { throw DeepSeekImportError.invalidZIP }
        let tail = max(0, data.count - 22 - Int(UInt16.max)) // ZIP comment length is a UInt16.
        guard let end = stride(from: data.count - 22, through: tail, by: -1).first(where: {
            data.u32($0) == 0x06054b50 && Int(data.u16($0 + 20)) == data.count - $0 - 22
        }) else { throw DeepSeekImportError.invalidZIP }

        let classicDisk = data.u16(end + 4), classicCentralDisk = data.u16(end + 6)
        let classicDiskCount = data.u16(end + 8), classicCount = data.u16(end + 10)
        let classicSize = data.u32(end + 12), classicOffset = data.u32(end + 16)
        let hasZIP64Locator = end >= 20 && data.u32(end - 20) == 0x07064b50
        guard (classicDisk == 0 || (hasZIP64Locator && classicDisk == UInt16.max)),
              (classicCentralDisk == 0 || (hasZIP64Locator && classicCentralDisk == UInt16.max)) else {
            throw DeepSeekImportError.unsafeArchive("不支持分卷 ZIP")
        }
        let count: UInt64, centralSize: UInt64, centralOffset: UInt64, centralEnd: Int
        if hasZIP64Locator {
            let locator = end - 20
            let zip64OffsetValue = data.u64(locator + 8)
            guard data.u32(locator + 4) == 0, data.u32(locator + 16) == 1,
                  zip64OffsetValue <= UInt64(Int.max) else {
                throw DeepSeekImportError.unsafeArchive("ZIP64 分卷定位信息无效")
            }
            let zip64End = Int(zip64OffsetValue)
            guard zip64End <= locator, locator - zip64End >= 56,
                  data.u32(zip64End) == 0x06064b50 else { throw DeepSeekImportError.invalidZIP }
            let recordSize = data.u64(zip64End + 4)
            guard recordSize >= 44, recordSize == UInt64(locator - zip64End - 12),
                  data.u32(zip64End + 16) == 0, data.u32(zip64End + 20) == 0 else {
                throw DeepSeekImportError.unsafeArchive("ZIP64 结束目录无效或分卷")
            }
            let diskCount = data.u64(zip64End + 24), totalCount = data.u64(zip64End + 32)
            guard diskCount == totalCount else { throw DeepSeekImportError.unsafeArchive("不支持分卷 ZIP") }
            count = totalCount
            centralSize = data.u64(zip64End + 40)
            centralOffset = data.u64(zip64End + 48)
            centralEnd = zip64End
            guard (classicDiskCount == UInt16.max || UInt64(classicDiskCount) == diskCount),
                  (classicCount == UInt16.max || UInt64(classicCount) == totalCount),
                  (classicSize == UInt32.max || UInt64(classicSize) == centralSize),
                  (classicOffset == UInt32.max || UInt64(classicOffset) == centralOffset) else {
                throw DeepSeekImportError.invalidZIP
            }
        } else {
            // A classic ZIP can have exactly UInt16.max entries. Without a locator,
            // the byte range and the number of actual records must prove those values.
            guard classicDiskCount == classicCount else { throw DeepSeekImportError.invalidZIP }
            count = UInt64(classicCount)
            centralSize = UInt64(classicSize)
            centralOffset = UInt64(classicOffset)
            centralEnd = end
        }
        guard centralOffset <= UInt64(centralEnd), centralSize == UInt64(centralEnd) - centralOffset,
              count <= centralSize / 46 else {
            throw DeepSeekImportError.unsafeArchive("中心目录范围或条目计数无效")
        }
        return (Int(centralOffset)..<centralEnd, count)
    }

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        bytes = data
        let directory = try Self.directory(in: data)
        let centralStart = directory.range.lowerBound, centralEnd = directory.range.upperBound
        var cursor = centralStart, found = [Entry](), paths = Set<String>()
        for _ in 0..<directory.count {
            try Task.checkCancellation()
            guard centralEnd - cursor >= 46, data.u32(cursor) == 0x02014b50 else {
                throw DeepSeekImportError.invalidZIP
            }
            let flags = data.u16(cursor + 8), method = data.u16(cursor + 10)
            if flags & 1 != 0 || flags & 0x40 != 0 { throw DeepSeekImportError.encryptedZIP }
            guard flags & ~UInt16(0x080e) == 0, method == 0 || method == 8 else {
                throw DeepSeekImportError.unsafeArchive("不支持的 ZIP 压缩方式或标志")
            }
            let compressed32 = data.u32(cursor + 20), expanded32 = data.u32(cursor + 24)
            let offset32 = data.u32(cursor + 42), disk16 = data.u16(cursor + 34)
            let nameSize = Int(data.u16(cursor + 28)), extraSize = Int(data.u16(cursor + 30))
            let commentSize = Int(data.u16(cursor + 32))
            let variableSize = nameSize + extraSize + commentSize
            guard nameSize > 0, variableSize <= centralEnd - cursor - 46 else {
                throw DeepSeekImportError.invalidZIP
            }
            let extraStart = cursor + 46 + nameSize
            var extra = try Self.zip64Extra(data, in: extraStart..<extraStart + extraSize)
            let expanded = try extra.size(expanded32), compressed = try extra.size(compressed32)
            let offset = try extra.size(offset32), disk = try extra.disk(disk16)
            guard extra.isEmpty, disk == 0, offset < UInt64(centralStart),
                  compressed <= UInt64(centralStart), method != 0 || compressed == expanded else {
                throw DeepSeekImportError.unsafeArchive("条目范围、磁盘号或 ZIP64 扩展无效")
            }
            // Relative ZIP-bomb defense (not a fixed expanded-size quota).
            let ratio = compressed.multipliedReportingOverflow(by: 250)
            guard ratio.overflow || expanded <= 1_024 || expanded - 1_024 <= ratio.partialValue else {
                throw DeepSeekImportError.unsafeArchive("疑似 ZIP 炸弹（压缩比过高）")
            }
            let next = cursor + 46 + variableSize
            let rawName = data.subdata(in: cursor + 46..<cursor + 46 + nameSize)
            guard flags & 0x800 != 0 || rawName.allSatisfy({ $0 < 128 }),
                  let decoded = String(data: rawName, encoding: .utf8) else {
                throw DeepSeekImportError.unsafeArchive("文件名不是 UTF-8")
            }
            let path = decoded.precomposedStringWithCanonicalMapping
            let components = (path.hasSuffix("/") ? String(path.dropLast()) : path)
                .split(separator: "/", omittingEmptySubsequences: false)
            guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
                  !path.prefix(2).contains(":"),
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  paths.insert((path.hasSuffix("/") ? String(path.dropLast()) : path)
                    .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))).inserted else {
                throw DeepSeekImportError.unsafeArchive("路径穿越或重复 ZIP 条目")
            }
            let host = data.u16(cursor + 4) >> 8, attributes = data.u32(cursor + 38)
            let fileType = (attributes >> 16) & 0xf000
            let dosReparsePoint = (host == 0 || host == 10) && attributes & 0x0400 != 0
            guard !dosReparsePoint, fileType != 0xa000, host != 3 || fileType == 0 || fileType == 0x8000 ||
                (fileType == 0x4000 && path.hasSuffix("/")) else {
                throw DeepSeekImportError.unsafeArchive("ZIP 符号链接或特殊文件不受支持")
            }
            if path.hasSuffix("/") {
                guard expanded == 0 && (fileType == 0 || fileType == 0x4000) else {
                    throw DeepSeekImportError.unsafeArchive("目录条目无效")
                }
            } else if fileType == 0x4000 {
                throw DeepSeekImportError.unsafeArchive("目录伪装成文件")
            }
            found.append(Entry(path: path, method: method, flags: flags, crc: data.u32(cursor + 16),
                compressed: compressed, expandedSize: expanded, owner: owner, offset: Int(offset),
                wideSizes: compressed32 == UInt32.max || expanded32 == UInt32.max, name: rawName))
            cursor = next
        }
        guard cursor == centralEnd else { throw DeepSeekImportError.invalidZIP }
        let filePaths = Set(found.filter { !$0.path.hasSuffix("/") }.map {
            $0.path.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        })
        for entry in found {
            let parts = entry.path.split(separator: "/")
            if parts.count > 1 {
                for depth in 1..<parts.count {
                    let ancestor = parts.prefix(depth).joined(separator: "/")
                        .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    guard !filePaths.contains(ancestor) else {
                        throw DeepSeekImportError.unsafeArchive("文件与目录路径冲突")
                    }
                }
            }
        }
        found.sort { $0.offset < $1.offset }
        for index in found.indices {
            let entry = found[index]
            let boundary = index + 1 == found.count ? centralStart : found[index + 1].offset
            found[index].dataStart = try Self.payloadStart(data, entry, boundary)
        }
        entries = found.filter { !$0.path.hasSuffix("/") }
        for entry in found where entry.path.hasSuffix("/") { try stream(entry) { _ in } }
    }

    /// JSONSerialization requires contiguous memory; no product-level size quota is applied.
    func read(_ entry: Entry) throws -> Data {
        guard entry.expanded != nil else {
            throw DeepSeekImportError.invalidData("JSON 条目超出当前平台可寻址内存范围")
        }
        var result = Data() // Don't preallocate an untrusted declared size.
        try stream(entry) { result.append($0) }
        return result
    }

    /// Caller supplies a new UUID path in its own 0700 staging directory.
    func extract(_ entry: Entry, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path),
              FileManager.default.createFile(atPath: destination.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw DeepSeekImportError.invalidData("无法创建临时附件")
        }
        do {
            let output = try FileHandle(forWritingTo: destination)
            do { try stream(entry) { try output.write(contentsOf: $0) } }
            catch { try? output.close(); throw error }
            try output.close()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Emits at most 64 KiB per call. Bytes are provisional until this function returns:
    /// the caller must discard staged output on cancellation, I/O, length or CRC failure.
    func stream(_ entry: Entry, consume: (Data) throws -> Void) throws {
        try Task.checkCancellation()
        guard entry.owner == owner else { throw DeepSeekImportError.invalidZIP }
        let start = entry.dataStart, compressed = Int(entry.compressed) // bounds proven in payloadStart
        let block = 64 * 1_024, finish = start + compressed
        var count: UInt64 = 0, crc: UInt32 = 0xffffffff
        func emit(_ chunk: Data) throws {
            try Task.checkCancellation()
            let next = count.addingReportingOverflow(UInt64(chunk.count))
            guard !next.overflow, next.partialValue <= entry.expandedSize else { throw DeepSeekImportError.invalidZIP }
            count = next.partialValue
            // fix51：CRC32 下沉 amore_core C++（slicing-by-8），失败回退原查表循环。
            if let next = AmoreCore.crc32(chunk, state: crc) {
                crc = next
            } else {
                for byte in chunk {
                    crc ^= UInt32(byte)
                    crc = Self.crcTable[Int(crc & 0xff)] ^ (crc >> 8)
                }
            }
            try consume(chunk)
        }
        if entry.method == 0 {
            var position = start
            while position < finish {
                let end = position + min(block, finish - position)
                try emit(bytes.subdata(in: position..<end)); position = end
            }
        } else {
            guard compressed > 0 else { throw DeepSeekImportError.invalidZIP }
            try bytes.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                    throw DeepSeekImportError.invalidZIP
                }
                let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: block)
                defer { buffer.deallocate() }
                var stream = compression_stream(dst_ptr: buffer, dst_size: block,
                    src_ptr: base.advanced(by: start), src_size: 0, state: nil)
                guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else {
                    throw DeepSeekImportError.invalidZIP
                }
                defer { compression_stream_destroy(&stream) }
                var position = start
                stream.src_size = 0
                while true {
                    try Task.checkCancellation()
                    if stream.src_size == 0 && position < finish {
                        stream.src_ptr = base.advanced(by: position)
                        stream.src_size = min(block, finish - position)
                        position += stream.src_size
                    }
                    stream.dst_ptr = buffer; stream.dst_size = block
                    let before = stream.src_size
                    let flags = position == finish ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let status = compression_stream_process(&stream, flags)
                    let produced = block - stream.dst_size
                    if produced > 0 { try emit(Data(bytes: buffer, count: produced)) }
                    if status == COMPRESSION_STATUS_END {
                        guard position == finish, stream.src_size == 0 else { throw DeepSeekImportError.invalidZIP }
                        break
                    }
                    guard status == COMPRESSION_STATUS_OK, produced > 0 || stream.src_size < before else {
                        throw DeepSeekImportError.invalidZIP
                    }
                }
            }
        }
        guard count == entry.expandedSize, ~crc == entry.crc else { throw DeepSeekImportError.invalidZIP }
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        return crc
    }

    private static func payloadStart(_ data: Data, _ entry: Entry, _ boundary: Int) throws -> Int {
        let header = entry.offset
        guard boundary - header >= 30, data.u32(header) == 0x04034b50,
              data.u16(header + 6) == entry.flags, data.u16(header + 8) == entry.method,
              Int(data.u16(header + 26)) == entry.name.count else { throw DeepSeekImportError.invalidZIP }
        let extraSize = Int(data.u16(header + 28)), nameStart = header + 30
        guard entry.name.count + extraSize <= boundary - nameStart else { throw DeepSeekImportError.invalidZIP }
        let extraStart = nameStart + entry.name.count, start = extraStart + extraSize
        guard entry.compressed <= UInt64(boundary - start), data[nameStart..<extraStart] == entry.name else {
            throw DeepSeekImportError.invalidZIP
        }
        var extra = try zip64Extra(data, in: extraStart..<start)
        let expanded32 = data.u32(header + 22), compressed32 = data.u32(header + 18)
        let hasLocalWideSizes = extra.end - extra.cursor == 16
        let expanded: UInt64, compressed: UInt64
        if hasLocalWideSizes {
            // Some writers emit the local pair together even if only one field overflowed.
            expanded = try extra.size(.max); compressed = try extra.size(.max)
            func consistent(_ legacy: UInt32, _ wide: UInt64) -> Bool {
                legacy == .max || UInt64(legacy) == wide || (entry.flags & 8 != 0 && legacy == 0)
            }
            guard consistent(expanded32, expanded), consistent(compressed32, compressed) else {
                throw DeepSeekImportError.invalidZIP
            }
        } else {
            expanded = try extra.size(expanded32); compressed = try extra.size(compressed32)
        }
        guard extra.isEmpty else { throw DeepSeekImportError.invalidZIP }
        let crc = data.u32(header + 14)
        if entry.flags & 8 == 0 {
            guard crc == entry.crc, compressed == entry.compressed, expanded == entry.expandedSize else {
                throw DeepSeekImportError.invalidZIP
            }
        } else {
            // A streaming writer can leave these local values zero until the descriptor.
            guard crc == 0 || crc == entry.crc, compressed == 0 || compressed == entry.compressed,
                  expanded == 0 || expanded == entry.expandedSize else { throw DeepSeekImportError.invalidZIP }
            let finish = start + Int(entry.compressed)
            let wide = entry.wideSizes || hasLocalWideSizes || expanded32 == UInt32.max || compressed32 == UInt32.max
            func matchesDescriptor(at i: Int) -> Bool {
                guard boundary - i >= (wide ? 20 : 12), data.u32(i) == entry.crc else { return false }
                if wide {
                    return data.u64(i + 4) == entry.compressed && data.u64(i + 12) == entry.expandedSize
                }
                return UInt64(data.u32(i + 4)) == entry.compressed && UInt64(data.u32(i + 8)) == entry.expandedSize
            }
            // The optional signature can itself be the CRC of a signature-less descriptor.
            guard matchesDescriptor(at: finish) || (boundary - finish >= 4 &&
                  data.u32(finish) == 0x08074b50 && matchesDescriptor(at: finish + 4)) else {
                throw DeepSeekImportError.invalidZIP
            }
        }
        return start
    }

    // APPNOTE 4.5.3: each fixed-width sentinel consumes its replacement from extra field
    // 0x0001 in the order expanded size, compressed size, local offset, disk number.
    private struct Extra {
        let data: Data
        var cursor: Int
        let end: Int
        var isEmpty: Bool { cursor == end }

        mutating func size(_ legacy: UInt32) throws -> UInt64 {
            guard legacy == UInt32.max else { return UInt64(legacy) }
            guard end - cursor >= 8 else { throw DeepSeekImportError.invalidZIP }
            defer { cursor += 8 }
            return data.u64(cursor)
        }

        mutating func disk(_ legacy: UInt16) throws -> UInt32 {
            guard legacy == UInt16.max else { return UInt32(legacy) }
            guard end - cursor >= 4 else { throw DeepSeekImportError.invalidZIP }
            defer { cursor += 4 }
            return data.u32(cursor)
        }
    }

    private static func zip64Extra(_ data: Data, in range: Range<Int>) throws -> Extra {
        var cursor = range.lowerBound, zip64: Range<Int>?
        while cursor < range.upperBound {
            guard range.upperBound - cursor >= 4 else { throw DeepSeekImportError.invalidZIP }
            let tag = data.u16(cursor), length = Int(data.u16(cursor + 2))
            cursor += 4
            guard length <= range.upperBound - cursor else { throw DeepSeekImportError.invalidZIP }
            if tag == 1 {
                guard zip64 == nil else { throw DeepSeekImportError.invalidZIP }
                zip64 = cursor..<cursor + length
            }
            cursor += length
        }
        let fields = zip64 ?? (cursor..<cursor)
        return Extra(data: data, cursor: fields.lowerBound, end: fields.upperBound)
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
}
