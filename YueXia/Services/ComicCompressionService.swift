import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ComicCompressionMode: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case off
    case heic
    case jpeg

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭（保留原图）"
        case .heic: return "HEIC 高效（省 40%–70%）"
        case .jpeg: return "JPG 通用（省 30%–50%）"
        }
    }

    var shortTitle: String {
        switch self {
        case .off: return "关闭"
        case .heic: return "HEIC 高效"
        case .jpeg: return "JPG 通用"
        }
    }
}

enum ComicImageReencoder {
    static func targetLongEdge(width: Int, height: Int, limit: Int) -> Int {
        // Keep small lettering legible on vertical strips.
        height > width * 3 ? height : limit
    }

    static func reencodeIfBeneficial(
        data: Data,
        fileExtension: String,
        mode: ComicCompressionMode,
        maxDimension: Int = 2400,
        quality: CGFloat = 0.80
    ) -> (data: Data, newExtension: String)? {
        guard mode != .off else { return nil }
        let ext = fileExtension.lowercased()
        if ext == "gif" { return nil }

        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) <= 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }

        guard w > 0, h > 0, w <= 32_000_000 / h else { return nil }
        let longest = max(w, h)
        let edge = targetLongEdge(width: w, height: h, limit: maxDimension)
        let targetType: UTType = (mode == .heic) ? .heic : .jpeg
        let targetExt = (mode == .heic) ? "heic" : "jpg"

        // 已符合目标尺寸和格式时避免重复有损编码。
        let matchesTarget = ext == targetExt || (mode == .jpeg && ext == "jpeg")
        if longest <= edge && (matchesTarget || (ext == "webp" && data.count < 150_000)) {
            return nil
        }

        let cgImage: CGImage?
        let didBakeOrientation: Bool
        if longest > edge {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
            didBakeOrientation = true
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            didBakeOrientation = false
        }
        guard let finalImage = cgImage else { return nil }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, targetType.identifier as CFString, 1, nil) else {
            return nil
        }
        var destOpts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if !didBakeOrientation, let orientation = props[kCGImagePropertyOrientation] {
            destOpts[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(dest, finalImage, destOpts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        let result = outData as Data
        // 仅当确实更小时才采用，保证绝不越压越大
        guard result.count < data.count else { return nil }
        return (result, targetExt)
    }
}

struct ComicCompressionResult: Sendable {
    let originalBytes: Int64
    let newBytes: Int64
    let reencodedPageCount: Int
    let totalPageCount: Int
    let didModify: Bool

    var savedBytes: Int64 {
        max(0, originalBytes - newBytes)
    }
}

enum ComicCompressionError: LocalizedError {
    case unsupportedFormat
    case fileNotFound
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "该书籍格式不支持漫画压缩"
        case .fileNotFound: return "未找到漫画源文件"
        case .verificationFailed: return "压缩后校验失败，已保留原文件"
        }
    }
}

enum ComicCompressionService {
    static var tempDirectoryURL: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ComicCompressionTemp", isDirectory: true)
    }

    static func formatMB(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / (1024.0 * 1024.0)
        if mb >= 10 {
            return String(format: "%.1f MB", mb)
        } else if mb >= 0.01 {
            return String(format: "%.2f MB", mb)
        } else if bytes > 0 {
            return "< 0.01 MB"
        } else {
            return "0 MB"
        }
    }

    static func directorySize(at directory: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path),
              let enumerator = fm.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: []
              ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func compressComic(
        at url: URL,
        format: BookFormat,
        mode: ComicCompressionMode,
        canReplace: (@Sendable () async -> Bool)? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> ComicCompressionResult {
        let worker = Task.detached(priority: .utility) {
            try await compressComicAsync(
                at: url,
                format: format,
                mode: mode,
                canReplace: canReplace,
                onProgress: onProgress
            )
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    // MARK: - Private Async Implementations

    private static func compressComicAsync(
        at url: URL,
        format: BookFormat,
        mode: ComicCompressionMode,
        canReplace: (@Sendable () async -> Bool)?,
        onProgress: (@Sendable (Int, Int) -> Void)?
    ) async throws -> ComicCompressionResult {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ComicCompressionError.fileNotFound
        }

        switch format {
        case .cbz, .zip:
            return try await compressZipArchiveAsync(
                at: url,
                mode: mode,
                canReplace: canReplace,
                onProgress: onProgress
            )
        case .folder:
            return try await compressFolderComicAsync(
                at: url,
                mode: mode,
                canReplace: canReplace,
                onProgress: onProgress
            )
        default:
            throw ComicCompressionError.unsupportedFormat
        }
    }

    private static func compressZipArchiveAsync(
        at archiveURL: URL,
        mode: ComicCompressionMode,
        canReplace: (@Sendable () async -> Bool)?,
        onProgress: (@Sendable (Int, Int) -> Void)?
    ) async throws -> ComicCompressionResult {
        let fm = FileManager.default
        let originalBytes = (try? fm.attributesOfItem(atPath: archiveURL.path)[.size] as? Int64) ?? 0
        let archive = try ZipArchive(url: archiveURL)
        let imageEntries = archive.sortedImageEntries()
        let totalImages = imageEntries.count

        if mode == .off || totalImages == 0 {
            return ComicCompressionResult(
                originalBytes: originalBytes,
                newBytes: originalBytes,
                reencodedPageCount: 0,
                totalPageCount: totalImages,
                didModify: false
            )
        }

        let candidateEntries = archive.entries.filter { entry in
            guard !entry.isDirectory else { return false }
            let lower = entry.name.lowercased()
            if lower.hasPrefix("__macosx") || (lower as NSString).lastPathComponent.hasPrefix("._") {
                return false
            }
            return true
        }

        try fm.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
        let tempURL = tempDirectoryURL.appendingPathComponent("\(UUID().uuidString).cbz.tmp")
        defer { try? fm.removeItem(at: tempURL) }

        let writer = try StoreZipWriter(destinationURL: tempURL)
        var usedLowercasedNames: Set<String> = []
        var outputNames: [ZipEntry: String] = [:]
        var processedImages = 0
        var reencodedCount = 0

        try archive.withOpenHandle { handle in
            for entry in candidateEntries {
                try Task.checkCancellation()
                try autoreleasepool {
                    let rawData = try archive.readData(for: entry, using: handle)
                    guard CRC32.checksum(of: rawData) == entry.crc32 else {
                        throw ComicCompressionError.verificationFailed
                    }
                    if entry.isImageFile {
                        if let reencoded = ComicImageReencoder.reencodeIfBeneficial(
                            data: rawData,
                            fileExtension: entry.fileExtension,
                            mode: mode
                        ) {
                            let replacedName = replacingPathExtension(of: entry.name, with: reencoded.newExtension)
                            let uniqueName = uniqueZipEntryName(replacedName, usedLowercasedNames: &usedLowercasedNames)
                            outputNames[entry] = uniqueName
                            try writer.addEntry(name: uniqueName, data: reencoded.data)
                            reencodedCount += 1
                        } else {
                            let uniqueName = uniqueZipEntryName(entry.name, usedLowercasedNames: &usedLowercasedNames)
                            outputNames[entry] = uniqueName
                            try writer.addEntry(name: uniqueName, data: rawData)
                        }
                        processedImages += 1
                        onProgress?(processedImages, totalImages)
                    } else {
                        let uniqueName = uniqueZipEntryName(entry.name, usedLowercasedNames: &usedLowercasedNames)
                        try writer.addEntry(name: uniqueName, data: rawData)
                    }
                }
            }
        }

        try writer.finish()
        try Task.checkCancellation()

        if reencodedCount == 0 {
            return ComicCompressionResult(
                originalBytes: originalBytes,
                newBytes: originalBytes,
                reencodedPageCount: 0,
                totalPageCount: totalImages,
                didModify: false
            )
        }

        let newBytes = (try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? Int64) ?? 0
        guard newBytes > 0, newBytes < originalBytes else {
            return ComicCompressionResult(
                originalBytes: originalBytes,
                newBytes: originalBytes,
                reencodedPageCount: 0,
                totalPageCount: totalImages,
                didModify: false
            )
        }

        // Validate temp archive integrity before replacing original file
        let verifyArchive = try ZipArchive(url: tempURL)
        let verifiedImages = verifyArchive.sortedImageEntries()
        guard verifiedImages.count == totalImages else {
            throw ComicCompressionError.verificationFailed
        }
        guard verifiedImages.map({ $0.name }) == imageEntries.compactMap({ outputNames[$0] }) else {
            throw ComicCompressionError.verificationFailed
        }
        try verifyArchive.validateImages()

        try Task.checkCancellation()
        if let canReplace, await !canReplace() {
            return ComicCompressionResult(
                originalBytes: originalBytes,
                newBytes: originalBytes,
                reencodedPageCount: 0,
                totalPageCount: totalImages,
                didModify: false
            )
        }
        try Task.checkCancellation()
        _ = try fm.replaceItemAt(archiveURL, withItemAt: tempURL)

        return ComicCompressionResult(
            originalBytes: originalBytes,
            newBytes: newBytes,
            reencodedPageCount: reencodedCount,
            totalPageCount: totalImages,
            didModify: true
        )
    }

    private static func compressFolderComicAsync(
        at folderURL: URL,
        mode: ComicCompressionMode,
        canReplace: (@Sendable () async -> Bool)?,
        onProgress: (@Sendable (Int, Int) -> Void)?
    ) async throws -> ComicCompressionResult {
        let fm = FileManager.default
        let images = ComicImageEngine.collectImageURLs(in: folderURL)
        let originalBytes = directorySize(at: folderURL)

        if mode == .off || images.isEmpty {
            return ComicCompressionResult(
                originalBytes: originalBytes,
                newBytes: originalBytes,
                reencodedPageCount: 0,
                totalPageCount: images.count,
                didModify: false
            )
        }

        try fm.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
        var reencodedCount = 0

        for (index, imageURL) in images.enumerated() {
            try Task.checkCancellation()
            let prepared: (tempFileURL: URL, newExtension: String, byteCount: Int)? = try autoreleasepool {
                let rawData = try Data(contentsOf: imageURL)
                guard let reencoded = ComicImageReencoder.reencodeIfBeneficial(
                    data: rawData,
                    fileExtension: imageURL.pathExtension,
                    mode: mode
                ) else {
                    return nil
                }

                let tempFileURL = tempDirectoryURL.appendingPathComponent("\(UUID().uuidString).\(reencoded.newExtension)")
                do {
                    try reencoded.data.write(to: tempFileURL, options: .atomic)
                    guard ComicImageEngine.downsample(url: tempFileURL, maxDimension: 64) != nil else {
                        throw ComicCompressionError.verificationFailed
                    }
                } catch {
                    try? fm.removeItem(at: tempFileURL)
                    throw error
                }
                return (tempFileURL, reencoded.newExtension, reencoded.data.count)
            }

            if let prepared {
                defer { try? fm.removeItem(at: prepared.tempFileURL) }
                try Task.checkCancellation()
                if let canReplace, await !canReplace() {
                    let currentBytes = directorySize(at: folderURL)
                    return ComicCompressionResult(
                        originalBytes: originalBytes,
                        newBytes: currentBytes,
                        reencodedPageCount: reencodedCount,
                        totalPageCount: images.count,
                        didModify: reencodedCount > 0 && currentBytes < originalBytes
                    )
                }

                try Task.checkCancellation()
                if imageURL.pathExtension.lowercased() == prepared.newExtension.lowercased() {
                    _ = try fm.replaceItemAt(imageURL, withItemAt: prepared.tempFileURL)
                } else {
                    let parentDir = imageURL.deletingLastPathComponent()
                    let preferredDest = imageURL.deletingPathExtension().appendingPathExtension(prepared.newExtension)
                    let destURL: URL
                    if fm.fileExists(atPath: preferredDest.path) && preferredDest.standardizedFileURL != imageURL.standardizedFileURL {
                        destURL = SafeFileNamer.uniqueDestinationURL(in: parentDir, originalFileName: preferredDest.lastPathComponent)
                    } else {
                        destURL = preferredDest
                    }

                    if fm.fileExists(atPath: destURL.path) {
                        _ = try fm.replaceItemAt(destURL, withItemAt: prepared.tempFileURL)
                    } else {
                        try fm.moveItem(at: prepared.tempFileURL, to: destURL)
                    }

                    let writtenSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int) ?? 0
                    guard fm.fileExists(atPath: destURL.path), writtenSize == prepared.byteCount else {
                        throw ComicCompressionError.verificationFailed
                    }
                    if destURL.standardizedFileURL != imageURL.standardizedFileURL {
                        do { try fm.removeItem(at: imageURL) }
                        catch {
                            try? fm.removeItem(at: destURL)
                            throw error
                        }
                    }
                }
                reencodedCount += 1
            }
            onProgress?(index + 1, images.count)
        }

        let newBytes = directorySize(at: folderURL)
        return ComicCompressionResult(
            originalBytes: originalBytes,
            newBytes: newBytes,
            reencodedPageCount: reencodedCount,
            totalPageCount: images.count,
            didModify: reencodedCount > 0 && newBytes < originalBytes
        )
    }

    private static func replacingPathExtension(of entryName: String, with newExt: String) -> String {
        let ns = entryName as NSString
        let withoutExt = ns.deletingPathExtension
        return "\(withoutExt).\(newExt)"
    }

    private static func uniqueZipEntryName(_ candidate: String, usedLowercasedNames: inout Set<String>) -> String {
        let cleaned = candidate
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let baseName = cleaned.isEmpty ? UUID().uuidString : cleaned

        if usedLowercasedNames.insert(baseName.lowercased()).inserted {
            return baseName
        }

        let ns = baseName as NSString
        let dir = ns.deletingLastPathComponent
        let file = ns.lastPathComponent as NSString
        let stem = file.deletingPathExtension
        let ext = file.pathExtension

        var index = 2
        while true {
            let nextFile = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let nextPath = dir.isEmpty ? nextFile : "\(dir)/\(nextFile)"
            if usedLowercasedNames.insert(nextPath.lowercased()).inserted {
                return nextPath
            }
            index += 1
        }
    }
}

// MARK: - Streaming Store-Only ZIP Writer

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func checksum(of data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { rawBuffer in
            table.withUnsafeBufferPointer { tablePtr in
                for byte in rawBuffer {
                    let idx = Int((crc ^ UInt32(byte)) & 0xFF)
                    crc = tablePtr[idx] ^ (crc >> 8)
                }
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}

final class StoreZipWriter {
    private struct CentralRecord {
        let nameData: Data
        let crc32: UInt32
        let size: UInt64
        let localHeaderOffset: UInt64
    }

    private let handle: FileHandle
    private var currentOffset: UInt64 = 0
    private var records: [CentralRecord] = []
    private var isFinished = false

    init(destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        self.handle = try FileHandle(forWritingTo: destinationURL)
    }

    deinit {
        if !isFinished {
            try? handle.close()
        }
    }

    func addEntry(name: String, data: Data) throws {
        let nameData = Data(name.utf8)
        guard nameData.count <= Int(UInt16.max) else { throw ZipArchiveError.invalidArchive }
        let crc = CRC32.checksum(of: data)
        let size = UInt64(data.count)
        let needsZip64Size = size >= UInt64(UInt32.max)
        let localOffset = currentOffset

        var localExtra = Data()
        if needsZip64Size {
            localExtra.appendUInt16LE(0x0001)
            localExtra.appendUInt16LE(16)
            localExtra.appendUInt64LE(size)
            localExtra.appendUInt64LE(size)
        }

        var localHeader = Data()
        localHeader.reserveCapacity(30 + nameData.count + localExtra.count)
        localHeader.appendUInt32LE(0x04034B50) // Local file header signature
        localHeader.appendUInt16LE(needsZip64Size ? 45 : 20) // Version needed
        localHeader.appendUInt16LE(0x0800) // UTF-8 filename flag
        localHeader.appendUInt16LE(0) // Store (method 0)
        localHeader.appendUInt16LE(0) // Mod time
        localHeader.appendUInt16LE(0x0021) // Mod date (1980-01-01)
        localHeader.appendUInt32LE(crc)
        localHeader.appendUInt32LE(needsZip64Size ? UInt32.max : UInt32(size))
        localHeader.appendUInt32LE(needsZip64Size ? UInt32.max : UInt32(size))
        localHeader.appendUInt16LE(UInt16(nameData.count))
        localHeader.appendUInt16LE(UInt16(localExtra.count))
        localHeader.append(nameData)
        localHeader.append(localExtra)

        try handle.write(contentsOf: localHeader)
        try handle.write(contentsOf: data)

        currentOffset += UInt64(localHeader.count) + size
        records.append(
            CentralRecord(
                nameData: nameData,
                crc32: crc,
                size: size,
                localHeaderOffset: localOffset
            )
        )
    }

    func finish() throws {
        guard !isFinished else { return }

        let centralDirectoryOffset = currentOffset
        var centralDirectorySize: UInt64 = 0

        for rec in records {
            let needsZip64Size = rec.size >= UInt64(UInt32.max)
            let needsZip64Offset = rec.localHeaderOffset >= UInt64(UInt32.max)
            let needsZip64 = needsZip64Size || needsZip64Offset

            var cdExtra = Data()
            if needsZip64 {
                var payload = Data()
                if needsZip64Size {
                    payload.appendUInt64LE(rec.size)
                    payload.appendUInt64LE(rec.size)
                }
                if needsZip64Offset {
                    payload.appendUInt64LE(rec.localHeaderOffset)
                }
                cdExtra.appendUInt16LE(0x0001)
                cdExtra.appendUInt16LE(UInt16(payload.count))
                cdExtra.append(payload)
            }

            var cdHeader = Data()
            cdHeader.reserveCapacity(46 + rec.nameData.count + cdExtra.count)
            cdHeader.appendUInt32LE(0x02014B50) // Central directory header signature
            cdHeader.appendUInt16LE(needsZip64 ? 45 : 20) // Version made by
            cdHeader.appendUInt16LE(needsZip64 ? 45 : 20) // Version needed
            cdHeader.appendUInt16LE(0x0800) // UTF-8 flag
            cdHeader.appendUInt16LE(0) // Store (method 0)
            cdHeader.appendUInt16LE(0) // Mod time
            cdHeader.appendUInt16LE(0x0021) // Mod date
            cdHeader.appendUInt32LE(rec.crc32)
            cdHeader.appendUInt32LE(needsZip64Size ? UInt32.max : UInt32(rec.size))
            cdHeader.appendUInt32LE(needsZip64Size ? UInt32.max : UInt32(rec.size))
            cdHeader.appendUInt16LE(UInt16(rec.nameData.count))
            cdHeader.appendUInt16LE(UInt16(cdExtra.count))
            cdHeader.appendUInt16LE(0) // Comment length
            cdHeader.appendUInt16LE(0) // Disk number start
            cdHeader.appendUInt16LE(0) // Internal attrs
            cdHeader.appendUInt32LE(0) // External attrs
            cdHeader.appendUInt32LE(needsZip64Offset ? UInt32.max : UInt32(rec.localHeaderOffset))
            cdHeader.append(rec.nameData)
            cdHeader.append(cdExtra)

            try handle.write(contentsOf: cdHeader)
            centralDirectorySize += UInt64(cdHeader.count)
        }

        let entryCount = UInt64(records.count)
        let needsZip64EOCD = entryCount >= UInt64(UInt16.max)
            || centralDirectorySize >= UInt64(UInt32.max)
            || centralDirectoryOffset >= UInt64(UInt32.max)

        if needsZip64EOCD {
            let zip64EOCDOffset = centralDirectoryOffset + centralDirectorySize
            var z64EOCD = Data()
            z64EOCD.reserveCapacity(56)
            z64EOCD.appendUInt32LE(0x06064B50) // ZIP64 EOCD signature
            z64EOCD.appendUInt64LE(44) // Remaining size
            z64EOCD.appendUInt16LE(45) // Version made by
            z64EOCD.appendUInt16LE(45) // Version needed
            z64EOCD.appendUInt32LE(0) // Disk number
            z64EOCD.appendUInt32LE(0) // CD start disk
            z64EOCD.appendUInt64LE(entryCount)
            z64EOCD.appendUInt64LE(entryCount)
            z64EOCD.appendUInt64LE(centralDirectorySize)
            z64EOCD.appendUInt64LE(centralDirectoryOffset)
            try handle.write(contentsOf: z64EOCD)

            var z64Locator = Data()
            z64Locator.reserveCapacity(20)
            z64Locator.appendUInt32LE(0x07064B50) // ZIP64 EOCD locator signature
            z64Locator.appendUInt32LE(0) // Disk number with ZIP64 EOCD
            z64Locator.appendUInt64LE(zip64EOCDOffset)
            z64Locator.appendUInt32LE(1) // Total disks
            try handle.write(contentsOf: z64Locator)
        }

        var eocd = Data()
        eocd.reserveCapacity(22)
        eocd.appendUInt32LE(0x06054B50) // EOCD signature
        eocd.appendUInt16LE(0) // Disk number
        eocd.appendUInt16LE(0) // CD start disk
        eocd.appendUInt16LE(entryCount >= UInt64(UInt16.max) ? UInt16.max : UInt16(entryCount))
        eocd.appendUInt16LE(entryCount >= UInt64(UInt16.max) ? UInt16.max : UInt16(entryCount))
        eocd.appendUInt32LE(centralDirectorySize >= UInt64(UInt32.max) ? UInt32.max : UInt32(centralDirectorySize))
        eocd.appendUInt32LE(centralDirectoryOffset >= UInt64(UInt32.max) ? UInt32.max : UInt32(centralDirectoryOffset))
        eocd.appendUInt16LE(0) // Comment length
        try handle.write(contentsOf: eocd)

        try handle.synchronize()
        try handle.close()
        isFinished = true
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt64LE(_ value: UInt64) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
