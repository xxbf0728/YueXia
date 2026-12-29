import Foundation
import Compression

struct ZipEntry: Hashable {
    let name: String
    let crc32: UInt32
    let compressionMethod: UInt16
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let localHeaderOffset: UInt64
    let isDirectory: Bool

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var isImageFile: Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("__macosx") || (lower as NSString).lastPathComponent.hasPrefix("._") {
            return false
        }
        return ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "avif"].contains(fileExtension)
    }
}

enum ZipArchiveError: LocalizedError {
    case invalidArchive
    case entryNotFound(String)
    case unsupportedCompression(UInt16)
    case decompressionFailed

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "无效的压缩包文件"
        case .entryNotFound(let name): return "压缩包中未找到文件：\(name)"
        case .unsupportedCompression(let method): return "不支持的压缩方式（方法 \(method)）"
        case .decompressionFailed: return "压缩包数据解压失败"
        }
    }
}

final class ZipArchive {
    private static let maxUncompressedEntrySize = 128 * 1024 * 1024
    private static let maxExtractEntryCount = 20_000
    private static let maxTotalExtractedBytes: UInt64 = 2 * 1024 * 1024 * 1024
    private static let inflateChunkSize = 64 * 1024

    private static let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )

    let url: URL
    let entries: [ZipEntry]

    init(url: URL) throws {
        self.url = url
        self.entries = try Self.parseEntries(at: url)
    }

    func sortedImageEntries() -> [ZipEntry] {
        entries
            .filter { !$0.isDirectory && $0.isImageFile }
            .sorted { lhs, rhs in
                lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func entry(named path: String) -> ZipEntry? {
        if let exact = entries.first(where: { $0.name == path }) {
            return exact
        }
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return entries.first {
            $0.name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .caseInsensitiveCompare(normalized) == .orderedSame
        }
    }

    func withOpenHandle<T>(_ body: (FileHandle) throws -> T) throws -> T {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try body(handle)
    }

    func readData(for entry: ZipEntry) throws -> Data {
        if entry.isDirectory { return Data() }
        return try withOpenHandle { handle in
            try readData(for: entry, using: handle)
        }
    }

    func readData(for entry: ZipEntry, using handle: FileHandle) throws -> Data {
        if entry.isDirectory { return Data() }
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let localHeader = try handle.read(upToCount: 30), localHeader.count == 30 else {
            throw ZipArchiveError.invalidArchive
        }
        let sig = localHeader.readUInt32LE(at: 0)
        guard sig == 0x04034B50 else {
            throw ZipArchiveError.invalidArchive
        }
        let localFlags = localHeader.readUInt16LE(at: 6)
        guard (localFlags & 0x0001) == 0 else {
            throw ZipArchiveError.invalidArchive
        }

        let nameLen = Int(localHeader.readUInt16LE(at: 26))
        let extraLen = Int(localHeader.readUInt16LE(at: 28))
        let (dataOffset, overflow) = entry.localHeaderOffset.addingReportingOverflow(UInt64(30 + nameLen + extraLen))
        guard !overflow, entry.compressedSize <= UInt64(Self.maxUncompressedEntrySize),
              entry.uncompressedSize <= UInt64(Self.maxUncompressedEntrySize) else { throw ZipArchiveError.invalidArchive }

        try handle.seek(toOffset: dataOffset)
        let compressedData = try handle.read(upToCount: Int(entry.compressedSize)) ?? Data()

        guard compressedData.count == Int(entry.compressedSize) else { throw ZipArchiveError.invalidArchive }
        let bytes: Data
        switch entry.compressionMethod {
        case 0:
            bytes = compressedData
        case 8:
            bytes = try Self.inflateRawDeflate(compressedData, expectedSize: Int(entry.uncompressedSize))
        default:
            throw ZipArchiveError.unsupportedCompression(entry.compressionMethod)
        }
        guard bytes.count == Int(entry.uncompressedSize) else { throw ZipArchiveError.invalidArchive }
        guard CRC32.checksum(of: bytes) == entry.crc32 else { throw ZipArchiveError.decompressionFailed }
        return bytes
    }

    func validateImages() throws {
        let images = sortedImageEntries()
        guard !images.isEmpty else { throw ZipArchiveError.invalidArchive }
        try withOpenHandle { handle in
            for image in images {
                try Task.checkCancellation()
                try autoreleasepool {
                    let bytes = try readData(for: image, using: handle)
                    guard ComicImageEngine.downsample(data: bytes, maxDimension: 64) != nil
                    else { throw ZipArchiveError.invalidArchive }
                }
            }
        }
    }

    func extractAll(to destinationDirectory: URL) throws {
        guard entries.count <= Self.maxExtractEntryCount else {
            throw ZipArchiveError.invalidArchive
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let destRootURL = destinationDirectory.resolvingSymlinksInPath().standardizedFileURL
        let destRootPath = destRootURL.path
        let destRootPrefix = destRootPath.hasSuffix("/") ? destRootPath : destRootPath + "/"

        var totalExtractedBytes: UInt64 = 0

        try withOpenHandle { handle in
            for entry in entries {
                try autoreleasepool {
                    guard !entry.name.contains("\0") else {
                        throw ZipArchiveError.invalidArchive
                    }

                    let normalizedName = entry.name.replacingOccurrences(of: "\\", with: "/")
                    guard !normalizedName.hasPrefix("/") else {
                        throw ZipArchiveError.invalidArchive
                    }

                    let rawComponents = normalizedName.split(separator: "/", omittingEmptySubsequences: false)
                    for part in rawComponents where part == ".." {
                        throw ZipArchiveError.invalidArchive
                    }

                    let cleanComponents = rawComponents
                        .filter { !$0.isEmpty && $0 != "." }
                        .map(String.init)
                    guard !cleanComponents.isEmpty else { return }

                    let targetURL = cleanComponents.reduce(destRootURL) { partial, component in
                        partial.appendingPathComponent(component)
                    }
                    let resolvedTargetPath = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
                    guard resolvedTargetPath == destRootPath || resolvedTargetPath.hasPrefix(destRootPrefix) else {
                        throw ZipArchiveError.invalidArchive
                    }

                    if entry.isDirectory {
                        try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                        return
                    }

                    let (projectedTotal, projectedOverflow) = totalExtractedBytes.addingReportingOverflow(entry.uncompressedSize)
                    guard !projectedOverflow, projectedTotal <= Self.maxTotalExtractedBytes else {
                        throw ZipArchiveError.invalidArchive
                    }

                    let parent = targetURL.deletingLastPathComponent()
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    let resolvedParentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
                    guard resolvedParentPath == destRootPath || resolvedParentPath.hasPrefix(destRootPrefix) else {
                        throw ZipArchiveError.invalidArchive
                    }
                    let resolvedFinalPath = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
                    guard resolvedFinalPath == destRootPath || resolvedFinalPath.hasPrefix(destRootPrefix) else {
                        throw ZipArchiveError.invalidArchive
                    }

                    let data = try readData(for: entry, using: handle)
                    let (newTotal, totalOverflow) = totalExtractedBytes.addingReportingOverflow(UInt64(data.count))
                    guard !totalOverflow, newTotal <= Self.maxTotalExtractedBytes else {
                        throw ZipArchiveError.invalidArchive
                    }
                    totalExtractedBytes = newTotal

                    try data.write(to: targetURL, options: .atomic)
                }
            }
        }
    }

    // MARK: - ZIP Parsing

    private static func parseEntries(at url: URL) throws -> [ZipEntry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipArchiveError.invalidArchive }

        let maxSearch = min(fileSize, 65_577)
        let searchStart = fileSize - maxSearch
        try handle.seek(toOffset: searchStart)
        let tailData = try handle.read(upToCount: Int(maxSearch)) ?? Data()

        guard let eocdLocalOffset = findEOCD(in: tailData) else {
            throw ZipArchiveError.invalidArchive
        }

        let cdCount16 = UInt64(tailData.readUInt16LE(at: eocdLocalOffset + 10))
        let cdSize32 = UInt64(tailData.readUInt32LE(at: eocdLocalOffset + 12))
        let cdOffset32 = UInt64(tailData.readUInt32LE(at: eocdLocalOffset + 16))

        var cdCount = cdCount16
        var cdSize = cdSize32
        var cdOffset = cdOffset32

        // Check ZIP64 EOCD Locator (20 bytes right before EOCD)
        if eocdLocalOffset >= 20,
           tailData.readUInt32LE(at: eocdLocalOffset - 20) == 0x07064B50 {
            let zip64EOCDOffset = tailData.readUInt64LE(at: eocdLocalOffset - 12)
            if zip64EOCDOffset < fileSize {
                try handle.seek(toOffset: zip64EOCDOffset)
                if let z64 = try handle.read(upToCount: 56),
                   z64.count == 56,
                   z64.readUInt32LE(at: 0) == 0x06064B50 {
                    cdCount = z64.readUInt64LE(at: 32)
                    cdSize = z64.readUInt64LE(at: 40)
                    cdOffset = z64.readUInt64LE(at: 48)
                }
            }
        }

        let (cdEnd, overflow) = cdOffset.addingReportingOverflow(cdSize)
        guard !overflow && cdEnd <= fileSize && cdSize <= 64 * 1024 * 1024 else {
            throw ZipArchiveError.invalidArchive
        }

        try handle.seek(toOffset: cdOffset)
        let cdData = try handle.read(upToCount: Int(cdSize)) ?? Data()

        var parsed: [ZipEntry] = []
        parsed.reserveCapacity(Int(min(cdCount, 20000)))

        var cursor = 0
        while cursor + 46 <= cdData.count {
            let sig = cdData.readUInt32LE(at: cursor)
            guard sig == 0x02014B50 else { break }

            let flags = cdData.readUInt16LE(at: cursor + 8)
            guard (flags & 0x0001) == 0 else {
                throw ZipArchiveError.invalidArchive
            }
            let method = cdData.readUInt16LE(at: cursor + 10)
            var compressed = UInt64(cdData.readUInt32LE(at: cursor + 20))
            var uncompressed = UInt64(cdData.readUInt32LE(at: cursor + 24))
            let nameLen = Int(cdData.readUInt16LE(at: cursor + 28))
            let extraLen = Int(cdData.readUInt16LE(at: cursor + 30))
            let commentLen = Int(cdData.readUInt16LE(at: cursor + 32))
            var localOffset = UInt64(cdData.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextRecord = extraStart + extraLen + commentLen
            guard nextRecord <= cdData.count else { break }

            let nameData = cdData.subdata(in: nameStart..<extraStart)
            let isUTF8 = (flags & 0x0800) != 0
            let name = decodeFileName(nameData, preferUTF8: isUTF8)

            if compressed == 0xFFFFFFFF || uncompressed == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
                let extraData = cdData.subdata(in: extraStart..<(extraStart + extraLen))
                parseZip64Extra(
                    extraData,
                    uncompressed: &uncompressed,
                    compressed: &compressed,
                    localOffset: &localOffset
                )
            }

            let isDirectory = name.hasSuffix("/") || name.hasSuffix("\\")
            parsed.append(
                ZipEntry(
                    name: name.replacingOccurrences(of: "\\", with: "/"),
                    crc32: cdData.readUInt32LE(at: cursor + 16),
                    compressionMethod: method,
                    compressedSize: compressed,
                    uncompressedSize: uncompressed,
                    localHeaderOffset: localOffset,
                    isDirectory: isDirectory
                )
            )
            cursor = nextRecord
        }

        guard UInt64(parsed.count) == cdCount else { throw ZipArchiveError.invalidArchive }
        return parsed
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for idx in stride(from: data.count - 22, through: 0, by: -1) {
            if data[idx] == 0x50 &&
                data[idx + 1] == 0x4B &&
                data[idx + 2] == 0x05 &&
                data[idx + 3] == 0x06 {
                let commentLength = Int(data.readUInt16LE(at: idx + 20))
                if idx + 22 + commentLength == data.count {
                    return idx
                }
            }
        }
        return nil
    }

    private static func parseZip64Extra(
        _ extra: Data,
        uncompressed: inout UInt64,
        compressed: inout UInt64,
        localOffset: inout UInt64
    ) {
        var pos = 0
        while pos + 4 <= extra.count {
            let headerID = extra.readUInt16LE(at: pos)
            let fieldSize = Int(extra.readUInt16LE(at: pos + 2))
            let valueStart = pos + 4
            guard valueStart + fieldSize <= extra.count else { break }
            if headerID == 0x0001 {
                var offset = valueStart
                if uncompressed == 0xFFFFFFFF, offset + 8 <= valueStart + fieldSize {
                    uncompressed = extra.readUInt64LE(at: offset)
                    offset += 8
                }
                if compressed == 0xFFFFFFFF, offset + 8 <= valueStart + fieldSize {
                    compressed = extra.readUInt64LE(at: offset)
                    offset += 8
                }
                if localOffset == 0xFFFFFFFF, offset + 8 <= valueStart + fieldSize {
                    localOffset = extra.readUInt64LE(at: offset)
                }
                break
            }
            pos = valueStart + fieldSize
        }
    }

    private static func decodeFileName(_ data: Data, preferUTF8: Bool) -> String {
        if preferUTF8, let str = String(data: data, encoding: .utf8) {
            return str
        }
        if let str = String(data: data, encoding: .utf8) {
            return str
        }
        if let str = String(data: data, encoding: gb18030Encoding) {
            return str
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0 else { throw ZipArchiveError.decompressionFailed }
        let maxOutputSize = min(expectedSize, maxUncompressedEntrySize)
        if compressed.isEmpty {
            guard expectedSize == 0 else { throw ZipArchiveError.decompressionFailed }
            return Data()
        }

        let chunkSize = inflateChunkSize
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuffer.deallocate() }

        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }

        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipArchiveError.decompressionFailed
        }
        defer { compression_stream_destroy(streamPtr) }

        var output = Data()
        output.reserveCapacity(min(maxOutputSize, chunkSize))

        let status: compression_status = try compressed.withUnsafeBytes { rawBuffer in
            guard let srcBase = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return COMPRESSION_STATUS_ERROR
            }
            streamPtr.pointee.src_ptr = srcBase
            streamPtr.pointee.src_size = rawBuffer.count

            while true {
                streamPtr.pointee.dst_ptr = dstBuffer
                streamPtr.pointee.dst_size = chunkSize
                let srcBefore = streamPtr.pointee.src_size

                let stepStatus = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                switch stepStatus {
                case COMPRESSION_STATUS_OK, COMPRESSION_STATUS_END:
                    let produced = chunkSize - streamPtr.pointee.dst_size
                    if produced > 0 {
                        guard output.count + produced <= maxOutputSize else {
                            throw ZipArchiveError.decompressionFailed
                        }
                        output.append(dstBuffer, count: produced)
                    }
                    if stepStatus == COMPRESSION_STATUS_END {
                        return COMPRESSION_STATUS_END
                    }
                    if produced == 0 && streamPtr.pointee.src_size == srcBefore {
                        return COMPRESSION_STATUS_ERROR
                    }
                default:
                    return COMPRESSION_STATUS_ERROR
                }
            }
        }

        guard status == COMPRESSION_STATUS_END, output.count == expectedSize else {
            throw ZipArchiveError.decompressionFailed
        }
        return output
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        let base = startIndex + offset
        return UInt16(self[base]) | (UInt16(self[base + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        return UInt32(self[base])
            | (UInt32(self[base + 1]) << 8)
            | (UInt32(self[base + 2]) << 16)
            | (UInt32(self[base + 3]) << 24)
    }

    func readUInt64LE(at offset: Int) -> UInt64 {
        let low = UInt64(readUInt32LE(at: offset))
        let high = UInt64(readUInt32LE(at: offset + 4))
        return low | (high << 32)
    }
}
