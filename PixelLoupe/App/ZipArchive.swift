import Compression
import Foundation
import zlib

/// Reads and writes `.zip` archives in process, with the Compression framework's DEFLATE (RAW-334): catalog backups and
/// downloaded models used to go through `/usr/bin/ditto`, which a sandboxed app can't run. The archives are ordinary
/// zips (with ZIP64 for files and archives past 4 GB), so Finder opens backups as before.
nonisolated enum ZipArchive {
    enum Failure: LocalizedError, Equatable {
        case notAZip
        case unsupported(String)
        case corrupt(String)
        case compression

        var errorDescription: String? {
            switch self {
            case .notAZip: String(localized: "The file isn't a zip archive.")
            case .unsupported(let what): String(localized: "The zip archive uses \(what), which isn't supported.")
            case .corrupt(let name): String(localized: "“\(name)” in the zip archive is damaged.")
            case .compression: String(localized: "The data couldn't be compressed or expanded.")
            }
        }
    }

    // MARK: - Writing

    /// Zips `item`, a file or a folder and everything in it, into a new archive at `zip`. The item is the archive's
    /// top entry, as `ditto -c -k --keepParent` makes it, so unzipping gives back the folder itself.
    static func create(_ zip: URL, containing item: URL) throws {
        guard FileManager.default.createFile(atPath: zip.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: zip])
        }
        let output = try FileHandle(forWritingTo: zip)
        defer { try? output.close() }
        var writer = Writer(output: output)
        let base = item.deletingLastPathComponent()
        try writer.add(item, relativeTo: base)
        try writer.finish()
    }

    private struct CentralEntry {
        var name: String
        var method: UInt16
        var dosTime: UInt16
        var dosDate: UInt16
        var crc: UInt32
        var compressedSize: UInt64
        var size: UInt64
        var offset: UInt64
        var externalAttributes: UInt32
    }

    private struct Writer {
        let output: FileHandle
        var entries: [CentralEntry] = []

        init(output: FileHandle) {
            self.output = output
        }

        mutating func add(_ url: URL, relativeTo base: URL) throws {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
            if values.isSymbolicLink == true { return }
            let relative = String(url.standardizedFileURL.path(percentEncoded: false)
                .dropFirst(base.standardizedFileURL.path(percentEncoded: false).count)).trimmingCharacters(in: ["/"])
            let modified = values.contentModificationDate ?? .now
            let mode = (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? NSNumber)?
                .uint32Value
            if values.isDirectory == true {
                try addEntry(name: relative + "/", modified: modified, mode: (mode ?? 0o755) | 0o040000, file: nil)
                let children = try FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                for child in children { try add(child, relativeTo: base) }
            } else {
                try addEntry(name: relative, modified: modified, mode: (mode ?? 0o644) | 0o100000, file: url)
            }
        }

        private mutating func addEntry(name: String, modified: Date, mode: UInt32, file: URL?) throws {
            let offset = try output.offset()
            let (time, date) = ZipArchive.dosDateTime(modified)
            let size = try file.map { UInt64(try FileManager.default.attributesOfItem(atPath: $0.path(percentEncoded: false))[.size] as? Int ?? 0) } ?? 0
            // Past this the sizes may not fit in 32 bits (compressed data can be a little larger than the original),
            // so room is made for ZIP64's 64-bit sizes up front.
            let large = size >= 0xFFFF_0000
            let method: UInt16 = file == nil ? 0 : 8
            var header = Data()
            header.appendLE(UInt32(0x0403_4b50))
            header.appendLE(UInt16(large ? 45 : 20))
            header.appendLE(UInt16(0x0800)) // names are UTF-8
            header.appendLE(method)
            header.appendLE(time)
            header.appendLE(date)
            header.appendLE(UInt32(0)) // CRC, written once known
            header.appendLE(large ? UInt32.max : 0)
            header.appendLE(large ? UInt32.max : 0)
            let nameData = Data(name.utf8)
            header.appendLE(UInt16(nameData.count))
            header.appendLE(UInt16(large ? 20 : 0))
            header.append(nameData)
            if large {
                header.appendLE(UInt16(0x0001))
                header.appendLE(UInt16(16))
                header.appendLE(UInt64(0))
                header.appendLE(UInt64(0))
            }
            try output.write(contentsOf: header)

            var crc: UInt32 = 0
            var compressedSize: UInt64 = 0
            if let file {
                let input = try FileHandle(forReadingFrom: file)
                defer { try? input.close() }
                (crc, compressedSize) = try ZipArchive.deflate(from: input, to: output)
                let end = try output.offset()
                // The CRC and sizes go back into the header.
                try output.seek(toOffset: offset + 14)
                var patch = Data()
                patch.appendLE(crc)
                patch.appendLE(large ? UInt32.max : UInt32(compressedSize))
                patch.appendLE(large ? UInt32.max : UInt32(size))
                try output.write(contentsOf: patch)
                if large {
                    try output.seek(toOffset: offset + 30 + UInt64(nameData.count) + 4)
                    var sizes = Data()
                    sizes.appendLE(size)
                    sizes.appendLE(compressedSize)
                    try output.write(contentsOf: sizes)
                }
                try output.seek(toOffset: end)
            }
            entries.append(CentralEntry(
                name: name, method: method, dosTime: time, dosDate: date, crc: crc, compressedSize: compressedSize,
                size: size, offset: offset, externalAttributes: (mode << 16) | (file == nil ? 0x10 : 0)))
        }

        func finish() throws {
            let directoryOffset = try output.offset()
            var directory = Data()
            for entry in entries {
                var extra = Data()
                if entry.size >= 0xFFFF_FFFF { extra.appendLE(entry.size) }
                if entry.compressedSize >= 0xFFFF_FFFF { extra.appendLE(entry.compressedSize) }
                if entry.offset >= 0xFFFF_FFFF { extra.appendLE(entry.offset) }
                if !extra.isEmpty {
                    var field = Data()
                    field.appendLE(UInt16(0x0001))
                    field.appendLE(UInt16(extra.count))
                    extra = field + extra
                }
                let nameData = Data(entry.name.utf8)
                directory.appendLE(UInt32(0x0201_4b50))
                directory.appendLE(UInt16(3 << 8 | 45)) // made on Unix, so the permissions are read
                directory.appendLE(UInt16(extra.isEmpty ? 20 : 45))
                directory.appendLE(UInt16(0x0800))
                directory.appendLE(entry.method)
                directory.appendLE(entry.dosTime)
                directory.appendLE(entry.dosDate)
                directory.appendLE(entry.crc)
                directory.appendLE(UInt32(clamping: min(entry.compressedSize, 0xFFFF_FFFF)))
                directory.appendLE(UInt32(clamping: min(entry.size, 0xFFFF_FFFF)))
                directory.appendLE(UInt16(nameData.count))
                directory.appendLE(UInt16(extra.count))
                directory.appendLE(UInt16(0)) // comment
                directory.appendLE(UInt16(0)) // disk
                directory.appendLE(UInt16(0)) // internal attributes
                directory.appendLE(entry.externalAttributes)
                directory.appendLE(UInt32(clamping: min(entry.offset, 0xFFFF_FFFF)))
                directory.append(nameData)
                directory.append(extra)
            }
            try output.write(contentsOf: directory)
            let directorySize = UInt64(directory.count)
            var end = Data()
            let needsZIP64 = entries.count >= 0xFFFF || directoryOffset >= 0xFFFF_FFFF || directorySize >= 0xFFFF_FFFF
            if needsZIP64 {
                let recordOffset = try output.offset()
                end.appendLE(UInt32(0x0606_4b50))
                end.appendLE(UInt64(44))
                end.appendLE(UInt16(3 << 8 | 45))
                end.appendLE(UInt16(45))
                end.appendLE(UInt32(0))
                end.appendLE(UInt32(0))
                end.appendLE(UInt64(entries.count))
                end.appendLE(UInt64(entries.count))
                end.appendLE(directorySize)
                end.appendLE(directoryOffset)
                end.appendLE(UInt32(0x0706_4b50))
                end.appendLE(UInt32(0))
                end.appendLE(recordOffset)
                end.appendLE(UInt32(1))
            }
            end.appendLE(UInt32(0x0605_4b50))
            end.appendLE(UInt16(0))
            end.appendLE(UInt16(0))
            end.appendLE(UInt16(clamping: min(entries.count, 0xFFFF)))
            end.appendLE(UInt16(clamping: min(entries.count, 0xFFFF)))
            end.appendLE(UInt32(clamping: min(directorySize, 0xFFFF_FFFF)))
            end.appendLE(UInt32(clamping: min(directoryOffset, 0xFFFF_FFFF)))
            end.appendLE(UInt16(0))
            try output.write(contentsOf: end)
        }
    }

    // MARK: - Reading

    /// Unzips the archive at `zip` into `directory`, which must exist. Resource forks and Finder metadata (`__MACOSX`)
    /// and symbolic links are skipped, and so is any entry that would land outside `directory`.
    static func extract(_ zip: URL, into directory: URL) throws {
        let input = try FileHandle(forReadingFrom: zip)
        defer { try? input.close() }
        let fileManager = FileManager.default
        for entry in try centralDirectory(of: input) {
            let components = entry.name.split(separator: "/").map(String.init)
            guard !components.isEmpty, !entry.name.hasPrefix("/"), !components.contains(".."),
                  components.first != "__MACOSX" else { continue }
            let fileType = entry.externalAttributes >> 16 & 0o170000
            if fileType == 0o120000 { continue }
            let destination = components.reduce(directory) { $0.appending(path: $1) }
            if entry.name.hasSuffix("/") || fileType == 0o040000 {
                try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                continue
            }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fileManager.createFile(atPath: destination.path(percentEncoded: false), contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: destination])
            }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            try input.seek(toOffset: entry.offset)
            let local = try input.read(exactly: 30)
            guard local.le(UInt32.self, at: 0) == 0x0403_4b50 else { throw Failure.corrupt(entry.name) }
            try input.seek(toOffset: entry.offset + 30 + UInt64(local.le(UInt16.self, at: 26)) + UInt64(local.le(UInt16.self, at: 28)))
            let crc: UInt32
            switch entry.method {
            case 0: crc = try copy(entry.compressedSize, from: input, to: output)
            case 8: crc = try inflate(entry.compressedSize, from: input, to: output)
            default: throw Failure.unsupported(String(localized: "compression method \(entry.method)"))
            }
            guard crc == entry.crc else { throw Failure.corrupt(entry.name) }
            let permissions = entry.externalAttributes >> 16 & 0o777
            if permissions != 0 {
                try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path(percentEncoded: false))
            }
        }
    }

    /// The names of the entries in the archive, in order.
    static func entryNames(in zip: URL) throws -> [String] {
        let input = try FileHandle(forReadingFrom: zip)
        defer { try? input.close() }
        return try centralDirectory(of: input).map(\.name)
    }

    private static func centralDirectory(of input: FileHandle) throws -> [CentralEntry] {
        let length = try input.seekToEnd()
        guard length >= 22 else { throw Failure.notAZip }
        let tailLength = min(length, 22 + 0xFFFF)
        try input.seek(toOffset: length - tailLength)
        let tail = try input.read(exactly: Int(tailLength))
        guard let endIndex = stride(from: tail.count - 22, through: 0, by: -1)
            .first(where: { tail.le(UInt32.self, at: $0) == 0x0605_4b50 }) else { throw Failure.notAZip }
        var count = UInt64(tail.le(UInt16.self, at: endIndex + 10))
        var directoryOffset = UInt64(tail.le(UInt32.self, at: endIndex + 16))
        if directoryOffset == 0xFFFF_FFFF || count == 0xFFFF {
            // ZIP64: the locator just before the end record says where the real counts and offsets are.
            let locatorOffset = length - tailLength + UInt64(endIndex) - 20
            try input.seek(toOffset: locatorOffset)
            let locator = try input.read(exactly: 20)
            guard locator.le(UInt32.self, at: 0) == 0x0706_4b50 else { throw Failure.notAZip }
            try input.seek(toOffset: locator.le(UInt64.self, at: 8))
            let record = try input.read(exactly: 56)
            guard record.le(UInt32.self, at: 0) == 0x0606_4b50 else { throw Failure.notAZip }
            count = record.le(UInt64.self, at: 32)
            directoryOffset = record.le(UInt64.self, at: 48)
        }
        try input.seek(toOffset: directoryOffset)
        var entries: [CentralEntry] = []
        for _ in 0..<count {
            let header = try input.read(exactly: 46)
            guard header.le(UInt32.self, at: 0) == 0x0201_4b50 else { throw Failure.notAZip }
            let flags = header.le(UInt16.self, at: 8)
            if flags & 0x1 != 0 { throw Failure.unsupported(String(localized: "encryption")) }
            let nameLength = Int(header.le(UInt16.self, at: 28))
            let extraLength = Int(header.le(UInt16.self, at: 30))
            let commentLength = Int(header.le(UInt16.self, at: 32))
            let rest = try input.read(exactly: nameLength + extraLength + commentLength)
            let nameData = rest.prefix(nameLength)
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            var entry = CentralEntry(
                name: name, method: header.le(UInt16.self, at: 10), dosTime: header.le(UInt16.self, at: 12),
                dosDate: header.le(UInt16.self, at: 14), crc: header.le(UInt32.self, at: 16),
                compressedSize: UInt64(header.le(UInt32.self, at: 20)), size: UInt64(header.le(UInt32.self, at: 24)),
                offset: UInt64(header.le(UInt32.self, at: 42)), externalAttributes: header.le(UInt32.self, at: 38))
            // ZIP64's extra field holds whichever of the three didn't fit, in this order.
            let extra = Data(rest.dropFirst(nameLength).prefix(extraLength))
            var index = 0
            while index + 4 <= extra.count {
                let id = extra.le(UInt16.self, at: index), size = Int(extra.le(UInt16.self, at: index + 2))
                if id == 0x0001 {
                    var field = index + 4
                    if entry.size == 0xFFFF_FFFF, field + 8 <= extra.count { entry.size = extra.le(UInt64.self, at: field); field += 8 }
                    if entry.compressedSize == 0xFFFF_FFFF, field + 8 <= extra.count {
                        entry.compressedSize = extra.le(UInt64.self, at: field); field += 8
                    }
                    if entry.offset == 0xFFFF_FFFF, field + 8 <= extra.count { entry.offset = extra.le(UInt64.self, at: field) }
                }
                index += 4 + size
            }
            entries.append(entry)
        }
        return entries
    }

    // MARK: - Streams

    private static let chunkSize = 1 << 20

    /// Compresses everything left in `input` into `output` as raw DEFLATE; returns the original's CRC-32 and the
    /// compressed size.
    private static func deflate(from input: FileHandle, to output: FileHandle) throws -> (crc: UInt32, size: UInt64) {
        var crc: UInt32 = 0
        var written: UInt64 = 0
        try process(.encode, read: {
            let chunk = try input.read(upToCount: chunkSize) ?? Data()
            crc = chunk.withUnsafeBytes { UInt32(zlib.crc32(uLong(crc), $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
            return chunk
        }, write: { data in
            written += UInt64(data.count)
            try output.write(contentsOf: data)
        })
        return (crc, written)
    }

    /// Expands `count` bytes of raw DEFLATE from `input` into `output`; returns the CRC-32 of what was written.
    private static func inflate(_ count: UInt64, from input: FileHandle, to output: FileHandle) throws -> UInt32 {
        var remaining = count
        var crc: UInt32 = 0
        try process(.decode, read: {
            let chunk = try input.read(upToCount: Int(min(UInt64(chunkSize), remaining))) ?? Data()
            remaining -= UInt64(chunk.count)
            return chunk
        }, write: { data in
            crc = data.withUnsafeBytes { UInt32(zlib.crc32(uLong(crc), $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
            try output.write(contentsOf: data)
        })
        return crc
    }

    private static func copy(_ count: UInt64, from input: FileHandle, to output: FileHandle) throws -> UInt32 {
        var remaining = count
        var crc: UInt32 = 0
        while remaining > 0 {
            let chunk = try input.read(upToCount: Int(min(UInt64(chunkSize), remaining))) ?? Data()
            guard !chunk.isEmpty else { throw Failure.corrupt(String(localized: "data")) }
            remaining -= UInt64(chunk.count)
            crc = chunk.withUnsafeBytes { UInt32(zlib.crc32(uLong(crc), $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
            try output.write(contentsOf: chunk)
        }
        return crc
    }

    private enum Operation { case encode, decode }

    /// Runs a Compression stream (`COMPRESSION_ZLIB` is raw DEFLATE, as zip stores it) from `read`, which returns empty
    /// data at the end, to `write`.
    private static func process(_ operation: Operation, read: () throws -> Data, write: (Data) throws -> Void) throws {
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        let kind = operation == .encode ? COMPRESSION_STREAM_ENCODE : COMPRESSION_STREAM_DECODE
        guard compression_stream_init(&stream, kind, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw Failure.compression }
        defer { compression_stream_destroy(&stream) }
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { destination.deallocate() }
        var finished = false
        while !finished {
            let source = try read()
            // Once the input runs out the stream is finalized: the encoder writes its last block, and the decoder
            // gives up what it still holds (the CRC check catches a stream that was cut short).
            let isLast = source.isEmpty
            let flags = isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            try source.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                stream.src_ptr = buffer.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!
                stream.src_size = buffer.count
                while true {
                    stream.dst_ptr = destination
                    stream.dst_size = chunkSize
                    let status = compression_stream_process(&stream, flags)
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 { try write(Data(bytes: destination, count: produced)) }
                    if status == COMPRESSION_STATUS_END {
                        finished = true
                        return
                    }
                    guard status == COMPRESSION_STATUS_OK else { throw Failure.compression }
                    // More output waits when the buffer filled; otherwise the next call needs more input.
                    if stream.dst_size > 0, stream.src_size == 0 {
                        if isLast, produced == 0 { finished = true }
                        if !isLast || finished { return }
                    }
                }
            }
        }
    }

    // MARK: - Dates

    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(0, (parts.year ?? 1980) - 1980)
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16(year << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }
}

nonisolated private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func le<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var value: T = 0
        Swift.withUnsafeMutableBytes(of: &value) { buffer in
            for index in 0..<MemoryLayout<T>.size { buffer[index] = self[startIndex + offset + index] }
        }
        return T(littleEndian: value)
    }
}

nonisolated private extension FileHandle {
    func read(exactly count: Int) throws -> Data {
        let data = try read(upToCount: count) ?? Data()
        guard data.count == count else { throw ZipArchive.Failure.notAZip }
        return data
    }
}
