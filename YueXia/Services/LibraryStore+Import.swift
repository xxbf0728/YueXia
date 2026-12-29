import CryptoKit
import Foundation
import UIKit

enum ImportDuplicateMatchReason: Equatable, Sendable {
    case identicalContent
    case sameNameDifferentContent

    var displayDescription: String {
        switch self {
        case .identicalContent:
            return "文件内容完全一致"
        case .sameNameDifferentContent:
            return "书名或文件名相同，内容不同"
        }
    }
}

struct ImportDuplicateMatch {
    let existingBook: BookItem
    let reason: ImportDuplicateMatchReason
    let incomingTitle: String
    let incomingFileName: String
    let incomingFormat: BookFormat
    let incomingFileSize: Int64
    let incomingContentHash: String?

    var isExactFileMatch: Bool {
        reason == .identicalContent
    }
}

// Derive all file metadata from the exact bytes written, including encoding fallback.
struct EditedTextMetadata: Sendable {
    let encodingRaw: UInt
    private let size: Int64
    private let hash: String

    init(data: Data, encodingRaw: UInt) {
        self.encodingRaw = encodingRaw
        size = Int64(data.count)
        hash = LibraryStore.computeContentHash(for: data)
    }

    func apply(to book: inout BookItem) {
        book.txtEncodingRaw = encodingRaw
        book.fileSize = size
        book.contentHash = hash
    }
}

struct ImportFailureItem: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let fileName: String
}

struct ImportBatchSummary: Identifiable {
    let id = UUID()
    var importedCount: Int = 0
    var replacedCount: Int = 0
    var skippedNames: [String] = []
    var failedItems: [ImportFailureItem] = []

    var totalSucceeded: Int { importedCount + replacedCount }
    var hasAnyOutcome: Bool {
        importedCount > 0 || replacedCount > 0 || !skippedNames.isEmpty || !failedItems.isEmpty
    }

    var conciseBannerText: String {
        var parts: [String] = []
        if importedCount > 0 { parts.append("新增 \(importedCount) 本") }
        if replacedCount > 0 { parts.append("替换 \(replacedCount) 本") }
        if !skippedNames.isEmpty { parts.append("跳过 \(skippedNames.count) 本相同文件") }
        if !failedItems.isEmpty { parts.append("失败 \(failedItems.count) 项") }
        return parts.joined(separator: " · ")
    }
}

extension LibraryStore {
    // MARK: - Cover Helpers

    func coverURL(for coverName: String?) -> URL? {
        guard let coverName, !coverName.isEmpty else { return nil }
        if coverName.contains("/") {
            let url = urlInDocuments(relativePath: coverName)
            return fileManager.fileExists(atPath: url.path) ? url : nil
        }
        for category in BookStorageCategory.allCases {
            let url = category.coversURL(in: documentsDirectory).appendingPathComponent(coverName)
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    func cachedCoverImage(for coverName: String?) -> UIImage? {
        guard let coverName, !coverName.isEmpty else { return nil }
        return coverImageCache.object(forKey: coverName as NSString)
    }

    func loadCoverImage(for coverName: String?, maxDimension: CGFloat = 480) async -> UIImage? {
        guard let coverName, !coverName.isEmpty else { return nil }
        if let cached = cachedCoverImage(for: coverName) {
            return cached
        }
        let docsDir = documentsDirectory
        let decodeTask = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard !Task.isCancelled else { return nil }
            let fm = FileManager()
            let resolvedURL: URL?
            if coverName.contains("/") {
                let components = coverName.split(separator: "/").map(String.init)
                let url = components.reduce(docsDir) { partial, component in
                    partial.appendingPathComponent(component)
                }
                resolvedURL = fm.fileExists(atPath: url.path) ? url : nil
            } else {
                resolvedURL = BookStorageCategory.allCases
                    .map { $0.coversURL(in: docsDir).appendingPathComponent(coverName) }
                    .first { fm.fileExists(atPath: $0.path) }
            }
            guard !Task.isCancelled, let url = resolvedURL else { return nil }
            return ComicImageEngine.downsample(url: url, maxDimension: maxDimension)
        }
        let decoded = await withTaskCancellationHandler {
            await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }
        guard let decoded else { return nil }
        let cost: Int
        if let cg = decoded.cgImage {
            cost = cg.bytesPerRow * cg.height
        } else {
            cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
        }
        coverImageCache.setObject(decoded, forKey: coverName as NSString, cost: max(1, cost))
        return Task.isCancelled ? nil : decoded
    }

    func coverImage(for coverName: String?) -> UIImage? {
        guard let coverName, !coverName.isEmpty else { return nil }
        let key = coverName as NSString
        if let cached = coverImageCache.object(forKey: key) {
            return cached
        }
        guard let url = coverURL(for: coverName),
              let image = UIImage(contentsOfFile: url.path) else {
            return nil
        }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        coverImageCache.setObject(image, forKey: key, cost: max(1, cost))
        return image
    }

    // MARK: - Duplicate Detection & Content Hashing

    private struct ImportCandidateInfo: Sendable {
        let format: BookFormat
        let isDirectory: Bool
        let rawFileName: String
        let expectedStoredFileName: String
        let parsedTitle: String
        let normalizedTitle: String
        let fileSize: Int64
    }

    private struct ExistingBookMatchSnapshot: Sendable {
        let id: UUID
        let format: BookFormat
        let fileSize: Int64
        let normalizedTitle: String
        let normalizedStoredFileName: String
        let contentHash: String?
        let fileURL: URL
    }

    private struct DuplicateResolutionResult: Sendable {
        let matchedBookId: UUID?
        let reason: ImportDuplicateMatchReason?
        let candidate: ImportCandidateInfo?
        let incomingContentHash: String?
        let computedExistingHashes: [UUID: String]
    }

    private struct StagedImportPayload: Sendable {
        let stagingRoot: URL
        let stagedContentURL: URL
        let format: BookFormat
        let categoryRaw: String
        let desiredFileName: String
        let title: String
        let author: String
        let originalTitle: String?
        let fileSize: Int64
        let contentHash: String?
        let totalUnits: Int
        let txtEncodingRaw: UInt?
        let txtRuleConfigData: Data?
        let encodedChaptersData: Data?
        let coverJPEGData: Data?
    }

    nonisolated static func normalizedBookTitle(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("《") && clean.hasSuffix("》") && clean.count >= 2 {
            clean = String(clean.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let folded = clean.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        )
        let scalars = folded.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    nonisolated static func normalizedImportFileName(_ raw: String) -> String {
        let cleaned = (raw as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.folding(
            options: [.caseInsensitive, .widthInsensitive],
            locale: .current
        )
    }

    nonisolated static func computeContentHash(for data: Data) -> String {
        hexString(SHA256.hash(data: data))
    }

    private nonisolated static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func computeContentHash(for url: URL, isDirectory: Bool) -> String? {
        var hasher = SHA256()
        let chunkSize = 256 * 1024

        func hashFile(at fileURL: URL) -> Bool {
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                return false
            }
            defer { try? handle.close() }
            while true {
                if Task.isCancelled { return false }
                let chunk: Data
                do {
                    guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else {
                        break
                    }
                    chunk = data
                } catch {
                    return false
                }
                hasher.update(data: chunk)
            }
            return true
        }

        if isDirectory {
            let fm = FileManager()
            let images = ComicImageEngine.collectImageURLs(in: url)
            guard !images.isEmpty else { return nil }
            for (idx, imgURL) in images.enumerated() {
                let size = (try? fm.attributesOfItem(atPath: imgURL.path)[.size] as? Int64) ?? 0
                let header = "\(idx):\(size)\n"
                hasher.update(data: Data(header.utf8))
                guard hashFile(at: imgURL) else { return nil }
            }
        } else {
            guard hashFile(at: url) else { return nil }
        }

        return hexString(hasher.finalize())
    }

    private nonisolated static func inspectImportCandidate(at sourceURL: URL) -> ImportCandidateInfo? {
        let fm = FileManager()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            return nil
        }

        let rawFileName = sourceURL.lastPathComponent
        if isDir.boolValue {
            let images = ComicImageEngine.collectImageURLs(in: sourceURL)
            guard !images.isEmpty else { return nil }
            var totalBytes: Int64 = 0
            for imgURL in images {
                if let attrs = try? fm.attributesOfItem(atPath: imgURL.path),
                   let size = attrs[.size] as? Int64 {
                    totalBytes += size
                }
            }
            let parsedMeta = FilenameMetadataParser.parse(rawName: rawFileName, isComic: true)
            let expectedStoredFileName = makeFormattedComicFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                fileExtension: ""
            )
            return ImportCandidateInfo(
                format: .folder,
                isDirectory: true,
                rawFileName: rawFileName,
                expectedStoredFileName: expectedStoredFileName,
                parsedTitle: parsedMeta.title,
                normalizedTitle: normalizedBookTitle(parsedMeta.title),
                fileSize: totalBytes
            )
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard let format = mapExtensionToFormatStatic(ext) else {
            return nil
        }

        let fileSize = (try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64) ?? 0
        let parsedMeta = FilenameMetadataParser.parse(rawName: rawFileName, isComic: format.isComicArchive)
        let expectedStoredFileName: String
        if format == .txt {
            expectedStoredFileName = makeFormattedNovelFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                fileExtension: ext
            )
        } else {
            expectedStoredFileName = makeFormattedComicFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                fileExtension: ext
            )
        }

        return ImportCandidateInfo(
            format: format,
            isDirectory: false,
            rawFileName: rawFileName,
            expectedStoredFileName: expectedStoredFileName,
            parsedTitle: parsedMeta.title,
            normalizedTitle: normalizedBookTitle(parsedMeta.title),
            fileSize: fileSize
        )
    }

    private func makeExistingBookSnapshots() -> [ExistingBookMatchSnapshot] {
        books.map { book in
            ExistingBookMatchSnapshot(
                id: book.id,
                format: book.format,
                fileSize: book.fileSize,
                normalizedTitle: Self.normalizedBookTitle(book.title),
                normalizedStoredFileName: Self.normalizedImportFileName(URL(fileURLWithPath: book.relativePath).lastPathComponent),
                contentHash: book.contentHash,
                fileURL: fileURL(for: book)
            )
        }
    }

    private nonisolated static func resolveDuplicate(
        for sourceURL: URL,
        snapshots: [ExistingBookMatchSnapshot]
    ) -> DuplicateResolutionResult {
        guard let candidate = inspectImportCandidate(at: sourceURL) else {
            return DuplicateResolutionResult(
                matchedBookId: nil,
                reason: nil,
                candidate: nil,
                incomingContentHash: nil,
                computedExistingHashes: [:]
            )
        }

        let sameFormat = snapshots.filter { $0.format == candidate.format }
        guard !sameFormat.isEmpty else {
            return DuplicateResolutionResult(
                matchedBookId: nil,
                reason: nil,
                candidate: candidate,
                incomingContentHash: nil,
                computedExistingHashes: [:]
            )
        }

        let normRaw = normalizedImportFileName(candidate.rawFileName)
        let normExpected = normalizedImportFileName(candidate.expectedStoredFileName)
        let nameMatches = sameFormat.filter {
            $0.normalizedStoredFileName == normRaw || $0.normalizedStoredFileName == normExpected
        }
        let titleMatches = candidate.normalizedTitle.isEmpty
            ? []
            : sameFormat.filter { $0.normalizedTitle == candidate.normalizedTitle }

        var computedExistingHashes: [UUID: String] = [:]
        var incomingHash: String? = nil

        // Stage 1 pre-filter by format + size; Stage 2 verify by SHA-256 content hash.
        if candidate.fileSize > 0 {
            let nameMatchIDs = Set(nameMatches.map(\.id))
            let sizeMatches = sameFormat
                .filter { $0.fileSize == candidate.fileSize }
                .sorted { lhs, rhs in
                    let lhsNamed = nameMatchIDs.contains(lhs.id)
                    let rhsNamed = nameMatchIDs.contains(rhs.id)
                    return lhsNamed && !rhsNamed
                }

            if !sizeMatches.isEmpty {
                incomingHash = computeContentHash(for: sourceURL, isDirectory: candidate.isDirectory)
                if let incomingHash {
                    for existing in sizeMatches {
                        if Task.isCancelled { break }
                        let existingHash: String?
                        if let cached = existing.contentHash, !cached.isEmpty {
                            existingHash = cached
                        } else if let computed = computeContentHash(for: existing.fileURL, isDirectory: existing.format == .folder) {
                            computedExistingHashes[existing.id] = computed
                            existingHash = computed
                        } else {
                            existingHash = nil
                        }

                        if existingHash == incomingHash {
                            return DuplicateResolutionResult(
                                matchedBookId: existing.id,
                                reason: .identicalContent,
                                candidate: candidate,
                                incomingContentHash: incomingHash,
                                computedExistingHashes: computedExistingHashes
                            )
                        }
                    }
                }
            }
        }

        // Different content (or different size), but same file name or title + format.
        if let namedConflict = nameMatches.first ?? titleMatches.first {
            return DuplicateResolutionResult(
                matchedBookId: namedConflict.id,
                reason: .sameNameDifferentContent,
                candidate: candidate,
                incomingContentHash: incomingHash,
                computedExistingHashes: computedExistingHashes
            )
        }

        return DuplicateResolutionResult(
            matchedBookId: nil,
            reason: nil,
            candidate: candidate,
            incomingContentHash: incomingHash,
            computedExistingHashes: computedExistingHashes
        )
    }

    private func applyDuplicateResolution(_ result: DuplicateResolutionResult) -> ImportDuplicateMatch? {
        for (bookId, hash) in result.computedExistingHashes {
            if let idx = books.firstIndex(where: { $0.id == bookId }), books[idx].contentHash == nil {
                books[idx].contentHash = hash
            }
        }
        guard let matchedId = result.matchedBookId,
              let reason = result.reason,
              let candidate = result.candidate,
              let existing = books.first(where: { $0.id == matchedId }) else {
            return nil
        }
        return ImportDuplicateMatch(
            existingBook: existing,
            reason: reason,
            incomingTitle: candidate.parsedTitle,
            incomingFileName: candidate.rawFileName,
            incomingFormat: candidate.format,
            incomingFileSize: candidate.fileSize,
            incomingContentHash: result.incomingContentHash
        )
    }

    func findDuplicateAsync(for sourceURL: URL) async -> ImportDuplicateMatch? {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let snapshots = makeExistingBookSnapshots()
        let result = await Task.detached(priority: .userInitiated) {
            Self.resolveDuplicate(for: sourceURL, snapshots: snapshots)
        }.value
        return applyDuplicateResolution(result)
    }

    func findDuplicate(for sourceURL: URL) -> ImportDuplicateMatch? {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let snapshots = makeExistingBookSnapshots()
        let result = Self.resolveDuplicate(for: sourceURL, snapshots: snapshots)
        return applyDuplicateResolution(result)
    }

    func findExactDuplicate(for sourceURL: URL) -> BookItem? {
        guard let match = findDuplicate(for: sourceURL), match.isExactFileMatch else {
            return nil
        }
        return match.existingBook
    }

    private nonisolated static func stageImportPayload(
        from sourceURL: URL,
        documentsDirectory: URL,
        rejectLossyTxt: Bool,
        overrideMetadata: (title: String, author: String, originalTitle: String?)?
    ) -> StagedImportPayload? {
        let fm = FileManager()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            return nil
        }

        let stagingRoot = documentsDirectory
            .appendingPathComponent(".import_staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        var succeeded = false
        defer {
            if !succeeded {
                try? fm.removeItem(at: stagingRoot)
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        if isDir.boolValue {
            let images = ComicImageEngine.collectImageURLs(in: sourceURL)
            guard !images.isEmpty else { return nil }

            let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: true)
            let finalTitle = overrideMetadata?.title ?? parsedMeta.title
            let finalAuthor = overrideMetadata?.author ?? (parsedMeta.author ?? "")
            let finalOriginalTitle = overrideMetadata != nil ? overrideMetadata?.originalTitle : parsedMeta.originalTitle
            let desiredFileName = makeFormattedComicFileName(
                title: finalTitle,
                author: finalAuthor,
                originalTitle: finalOriginalTitle,
                fileExtension: ""
            )

            let stagedFolder = stagingRoot.appendingPathComponent("folder", isDirectory: true)
            do {
                try fm.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
            } catch {
                return nil
            }

            var totalBytes: Int64 = 0
            for (idx, imgURL) in images.enumerated() {
                if Task.isCancelled { return nil }
                let ext = imgURL.pathExtension.isEmpty ? "jpg" : imgURL.pathExtension
                let destFile = stagedFolder.appendingPathComponent(
                    String(format: "%05d_%@.%@", idx, imgURL.deletingPathExtension().lastPathComponent, ext)
                )
                guard (try? fm.copyItem(at: imgURL, to: destFile)) != nil,
                      ComicImageEngine.downsample(url: destFile, maxDimension: 64) != nil else {
                    return nil
                }
                if let attrs = try? fm.attributesOfItem(atPath: destFile.path),
                   let size = attrs[.size] as? Int64 {
                    totalBytes += size
                }
            }

            let stagedImages = ComicImageEngine.collectImageURLs(in: stagedFolder)
            guard stagedImages.count == images.count, !Task.isCancelled else { return nil }

            let coverJPEGData: Data? = stagedImages.first
                .flatMap { ComicImageEngine.downsample(url: $0, maxDimension: 700) }
                .flatMap { $0.jpegData(compressionQuality: 0.85) }
            let contentHash = computeContentHash(for: stagedFolder, isDirectory: true)

            succeeded = true
            return StagedImportPayload(
                stagingRoot: stagingRoot,
                stagedContentURL: stagedFolder,
                format: .folder,
                categoryRaw: BookStorageCategory.comic.rawValue,
                desiredFileName: desiredFileName,
                title: finalTitle,
                author: finalAuthor,
                originalTitle: finalOriginalTitle,
                fileSize: totalBytes,
                contentHash: contentHash,
                totalUnits: stagedImages.count,
                txtEncodingRaw: nil,
                txtRuleConfigData: nil,
                encodedChaptersData: nil,
                coverJPEGData: coverJPEGData
            )
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard let format = mapExtensionToFormatStatic(ext) else {
            return nil
        }

        let category = BookStorageCategory.category(for: format)
        let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: format.isComicArchive)
        let finalTitle = overrideMetadata?.title ?? parsedMeta.title
        let finalAuthor = overrideMetadata?.author ?? (parsedMeta.author ?? "")
        let finalOriginalTitle = overrideMetadata != nil ? overrideMetadata?.originalTitle : parsedMeta.originalTitle
        let desiredFileName = (format == .txt)
            ? makeFormattedNovelFileName(title: finalTitle, author: finalAuthor, fileExtension: ext)
            : makeFormattedComicFileName(title: finalTitle, author: finalAuthor, originalTitle: finalOriginalTitle, fileExtension: ext)

        let stagedFile = stagingRoot.appendingPathComponent("payload.\(ext)")
        do {
            try fm.copyItem(at: sourceURL, to: stagedFile)
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }

        let fileSize = (try? fm.attributesOfItem(atPath: stagedFile.path)[.size] as? Int64) ?? 0
        let contentHash = computeContentHash(for: stagedFile, isDirectory: false)

        var totalUnits = 0
        var txtEncoding: UInt?
        var txtRuleConfigData: Data?
        var encodedChaptersData: Data?
        var coverJPEGData: Data?

        switch format {
        case .txt:
            guard let parsed = try? TxtParserService.shared.loadText(from: stagedFile),
                  !parsed.text.isEmpty,
                  (!rejectLossyTxt || !parsed.isLossy) else {
                return nil
            }
            txtEncoding = parsed.encodingRaw
            var txtRule = TxtChapterRuleConfig()
            let plans = SmartChapterSplitter.detect(text: parsed.text, fallbackChunkSize: txtRule.chunkSize)
            let chapters: [ChapterItem]
            if let best = plans.first {
                txtRule.preset = .smartAuto
                txtRule.selectedSmartPlanID = best.id
                chapters = TxtParserService.shared.mapSmartItemsToChapters(best.chapters)
            } else {
                chapters = TxtParserService.shared.segmentChapters(in: parsed.text, config: txtRule)
            }
            guard !chapters.isEmpty, !Task.isCancelled else { return nil }
            guard let chapData = try? encoder.encode(chapters) else { return nil }
            totalUnits = chapters.count
            encodedChaptersData = chapData
            txtRuleConfigData = try? encoder.encode(txtRule)

        case .cbz, .zip:
            guard let archive = try? ZipArchive(url: stagedFile) else { return nil }
            do {
                try archive.validateImages()
            } catch {
                return nil
            }
            let images = archive.sortedImageEntries()
            guard !images.isEmpty, !Task.isCancelled else { return nil }
            totalUnits = images.count
            if let first = images.first,
               let data = try? archive.readData(for: first),
               let img = ComicImageEngine.downsample(data: data, maxDimension: 700) {
                coverJPEGData = img.jpegData(compressionQuality: 0.85)
            }

        case .folder:
            return nil
        }

        guard totalUnits > 0, !Task.isCancelled else { return nil }
        succeeded = true
        return StagedImportPayload(
            stagingRoot: stagingRoot,
            stagedContentURL: stagedFile,
            format: format,
            categoryRaw: category.rawValue,
            desiredFileName: desiredFileName,
            title: finalTitle,
            author: finalAuthor,
            originalTitle: finalOriginalTitle,
            fileSize: fileSize,
            contentHash: contentHash,
            totalUnits: totalUnits,
            txtEncodingRaw: txtEncoding,
            txtRuleConfigData: txtRuleConfigData,
            encodedChaptersData: encodedChaptersData,
            coverJPEGData: coverJPEGData
        )
    }

    private func writeStagedCoverData(
        _ jpegData: Data?,
        for bookId: UUID,
        category: BookStorageCategory,
        preferredBaseName: String
    ) -> String? {
        guard let jpegData else { return nil }
        let coversDir = category.coversURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: coversDir, withIntermediateDirectories: true)
        let cleanBase = preferredBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let coverFileName = "\(cleanBase.isEmpty ? bookId.uuidString : cleanBase)_cover.jpg"
        let destURL = SafeFileNamer.uniqueDestinationURL(in: coversDir, originalFileName: coverFileName)
        do {
            try jpegData.write(to: destURL, options: .atomic)
            return relativePathInDocuments(category: category, subcomponents: ["Covers", destURL.lastPathComponent])
        } catch {
            return nil
        }
    }

    private func writeStagedChaptersData(_ data: Data?, stem: String) -> String? {
        guard let data else { return nil }
        let directory = BookStorageCategory.novel.chaptersURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = SafeFileNamer.uniqueDestinationURL(in: directory, originalFileName: stem + ".json")
        do {
            try data.write(to: url, options: .atomic)
            return relativePathInDocuments(category: .novel, subcomponents: ["Chapters", url.lastPathComponent])
        } catch {
            return nil
        }
    }

    @discardableResult
    func replaceBook(
        _ existingBook: BookItem,
        with sourceURL: URL,
        preserveProgress: Bool,
        updateMetadata: Bool
    ) async -> BookItem? {
        guard !libraryUnavailable, !compressingBookIds.contains(existingBook.id),
              let initialIdx = books.firstIndex(where: { $0.id == existingBook.id }) else {
            return nil
        }
        let snapshotBook = books[initialIdx]
        let docsDir = documentsDirectory
        let overrideMeta: (title: String, author: String, originalTitle: String?)? = updateMetadata
            ? nil
            : (snapshotBook.title, snapshotBook.author, snapshotBook.originalTitle)

        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let staged = await Task.detached(priority: .userInitiated) {
            Self.stageImportPayload(
                from: sourceURL,
                documentsDirectory: docsDir,
                rejectLossyTxt: true,
                overrideMetadata: overrideMeta
            )
        }.value

        guard let staged else { return nil }
        defer { try? fileManager.removeItem(at: staged.stagingRoot) }
        guard !Task.isCancelled,
              !libraryUnavailable,
              !compressingBookIds.contains(existingBook.id),
              let latestIdx = books.firstIndex(where: { $0.id == existingBook.id }),
              let category = BookStorageCategory(rawValue: staged.categoryRaw) else {
            return nil
        }

        let currentBook = books[latestIdx]
        let oldFileURL = fileURL(for: currentBook)
        let oldCoverName = currentBook.coverImageName
        let oldChaptersRelativePath = currentBook.chaptersRelativePath

        let targetFilesDir = category.filesURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: targetFilesDir, withIntermediateDirectories: true)
        let destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: staged.desiredFileName)

        var movedURL: URL?
        var newCoverName: String?
        var newChaptersRelativePath: String?
        var committed = false
        defer {
            if !committed {
                if let movedURL { try? fileManager.removeItem(at: movedURL) }
                if let path = newChaptersRelativePath { try? fileManager.removeItem(at: urlInDocuments(relativePath: path)) }
                removeCoverIfUnreferenced(newCoverName)
            }
        }

        do {
            try fileManager.moveItem(at: staged.stagedContentURL, to: destURL)
            movedURL = destURL
        } catch {
            return nil
        }

        let fileStem = staged.format == .folder
            ? destURL.lastPathComponent
            : destURL.deletingPathExtension().lastPathComponent
        if staged.format == .txt {
            newChaptersRelativePath = writeStagedChaptersData(staged.encodedChaptersData, stem: fileStem)
            guard newChaptersRelativePath != nil else { return nil }
        } else {
            newCoverName = writeStagedCoverData(
                staged.coverJPEGData,
                for: currentBook.id,
                category: category,
                preferredBaseName: fileStem
            )
        }

        let storedRelativePath = relativePathInDocuments(category: category, subcomponents: ["Files", destURL.lastPathComponent])
        let previousSeries = series
        var updatedBook = currentBook
        updatedBook.title = staged.title
        updatedBook.author = staged.author
        updatedBook.originalTitle = staged.originalTitle
        updatedBook.format = staged.format
        updatedBook.novelAnchor = nil
        updatedBook.comicAnchor = nil
        updatedBook.relativePath = storedRelativePath
        updatedBook.fileSize = staged.fileSize
        updatedBook.contentHash = staged.contentHash
        updatedBook.totalUnits = staged.totalUnits

        if staged.format == .txt {
            updatedBook.txtEncodingRaw = staged.txtEncodingRaw
            if let ruleData = staged.txtRuleConfigData {
                updatedBook.txtRuleConfig = try? decoder.decode(TxtChapterRuleConfig.self, from: ruleData)
            } else {
                updatedBook.txtRuleConfig = TxtChapterRuleConfig()
            }
            updatedBook.chaptersRelativePath = newChaptersRelativePath ?? oldChaptersRelativePath
        } else {
            updatedBook.txtEncodingRaw = nil
            updatedBook.txtRuleConfig = nil
            updatedBook.chaptersRelativePath = nil
            if let newCoverName {
                updatedBook.coverImageName = newCoverName
                if let oldCoverName {
                    for sIdx in series.indices where series[sIdx].coverImageName == oldCoverName {
                        series[sIdx].coverImageName = newCoverName
                    }
                }
            }
        }

        if preserveProgress {
            updatedBook.progress = currentBook.progress
            updatedBook.lastOpenedAt = currentBook.lastOpenedAt
            let maxValidIndex = max(0, staged.totalUnits - 1)
            if staged.format == .txt {
                let clampedChapter = max(0, min(currentBook.currentChapterIndex, maxValidIndex))
                updatedBook.currentChapterIndex = clampedChapter
                updatedBook.currentCharOffset = (clampedChapter == currentBook.currentChapterIndex) ? currentBook.currentCharOffset : 0
                updatedBook.currentPageIndex = 0
            } else {
                updatedBook.currentChapterIndex = 0
                updatedBook.currentCharOffset = 0
                updatedBook.currentPageIndex = max(0, min(currentBook.currentPageIndex, maxValidIndex))
            }
        } else {
            updatedBook.progress = 0
            updatedBook.currentChapterIndex = 0
            updatedBook.currentCharOffset = 0
            updatedBook.currentPageIndex = 0
            updatedBook.lastOpenedAt = nil
        }

        books[latestIdx] = updatedBook
        guard commitDatabase() else {
            books[latestIdx] = currentBook
            series = previousSeries
            return nil
        }
        committed = true
        ComicImageEngine.invalidateSizeIndex(for: currentBook.id)
        if oldFileURL.standardizedFileURL != destURL.standardizedFileURL {
            try? fileManager.removeItem(at: oldFileURL)
        }
        if let path = oldChaptersRelativePath, !path.isEmpty, path != newChaptersRelativePath {
            try? fileManager.removeItem(at: urlInDocuments(relativePath: path))
        }
        if oldCoverName != updatedBook.coverImageName {
            removeCoverIfUnreferenced(oldCoverName)
        }
        if updatedBook.format.isComicArchive && preferences.comicCompressionMode != .off {
            enqueueComicCompression(bookIDs: [updatedBook.id])
        }
        return updatedBook
    }

    // MARK: - Importing Books & Folders

    @discardableResult
    func importURL(_ sourceURL: URL, seriesTitle: String? = nil) async -> BookItem? {
        guard !libraryUnavailable else { return nil }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let docsDir = documentsDirectory
        let staged = await Task.detached(priority: .userInitiated) {
            Self.stageImportPayload(
                from: sourceURL,
                documentsDirectory: docsDir,
                rejectLossyTxt: false,
                overrideMetadata: nil
            )
        }.value

        guard let staged else { return nil }
        defer { try? fileManager.removeItem(at: staged.stagingRoot) }
        guard !Task.isCancelled,
              !libraryUnavailable,
              let category = BookStorageCategory(rawValue: staged.categoryRaw) else {
            return nil
        }

        let targetFilesDir = category.filesURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: targetFilesDir, withIntermediateDirectories: true)
        let destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: staged.desiredFileName)

        let bookId = UUID()
        var movedURL: URL?
        var coverName: String?
        var chaptersRelativePath: String?
        var committed = false
        defer {
            if !committed {
                if let movedURL { try? fileManager.removeItem(at: movedURL) }
                if let path = chaptersRelativePath { try? fileManager.removeItem(at: urlInDocuments(relativePath: path)) }
                removeCoverIfUnreferenced(coverName)
            }
        }

        do {
            try fileManager.moveItem(at: staged.stagedContentURL, to: destURL)
            movedURL = destURL
        } catch {
            return nil
        }

        let storedFileName = destURL.lastPathComponent
        let fileStem = staged.format == .folder
            ? storedFileName
            : destURL.deletingPathExtension().lastPathComponent
        let relativePath = relativePathInDocuments(category: category, subcomponents: ["Files", storedFileName])

        var txtRule: TxtChapterRuleConfig? = nil
        if staged.format == .txt {
            chaptersRelativePath = writeStagedChaptersData(staged.encodedChaptersData, stem: fileStem)
            guard chaptersRelativePath != nil else { return nil }
            if let ruleData = staged.txtRuleConfigData {
                txtRule = try? decoder.decode(TxtChapterRuleConfig.self, from: ruleData)
            } else {
                txtRule = TxtChapterRuleConfig()
            }
        } else {
            coverName = writeStagedCoverData(
                staged.coverJPEGData,
                for: bookId,
                category: category,
                preferredBaseName: fileStem
            )
        }

        var book = BookItem(
            id: bookId,
            title: staged.title,
            author: staged.author,
            originalTitle: staged.originalTitle,
            format: staged.format,
            relativePath: relativePath,
            coverImageName: coverName,
            chaptersRelativePath: chaptersRelativePath,
            fileSize: staged.fileSize,
            contentHash: staged.contentHash,
            totalUnits: staged.totalUnits,
            txtEncodingRaw: staged.txtEncodingRaw,
            txtRuleConfig: txtRule
        )
        let previousSeries = series
        assignSeriesIfNeeded(book: &book, seriesTitle: seriesTitle)
        books.insert(book, at: 0)
        guard commitDatabase() else {
            books.removeFirst()
            series = previousSeries
            return nil
        }
        committed = true
        if book.format.isComicArchive && preferences.comicCompressionMode != .off {
            enqueueComicCompression(bookIDs: [book.id])
        }
        return book
    }

    private nonisolated static func cleanedBookTitleForFileNameStatic(_ title: String) -> String {
        var cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.hasPrefix("《") && cleanTitle.hasSuffix("》") && cleanTitle.count >= 2 {
            cleanTitle = String(cleanTitle.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleanTitle.isEmpty ? "未命名" : cleanTitle
    }

    private nonisolated static func stripOuterBracketsStatic(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count >= 2,
              let first = value.first,
              let last = value.last,
              (first == "[" || first == "【"),
              (last == "]" || last == "】") {
            var depth = 0
            var closesBeforeEnd = false
            let endIdx = value.index(before: value.endIndex)
            var idx = value.startIndex
            while idx < endIdx {
                let ch = value[idx]
                if ch == "[" || ch == "【" {
                    depth += 1
                } else if ch == "]" || ch == "】" {
                    depth -= 1
                    if depth == 0 {
                        closesBeforeEnd = true
                        break
                    }
                }
                idx = value.index(after: idx)
            }
            guard !closesBeforeEnd, depth == 1 else { break }
            value = String(value.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    nonisolated static func makeFormattedNovelFileName(title: String, author: String, fileExtension: String) -> String {
        let cleanTitle = cleanedBookTitleForFileNameStatic(title)
        let cleanAuthor = stripOuterBracketsStatic(author)
        let cleanExt = fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        let baseName = cleanAuthor.isEmpty ? "《\(cleanTitle)》" : "[\(cleanAuthor)]《\(cleanTitle)》"
        let rawName = cleanExt.isEmpty ? baseName : "\(baseName).\(cleanExt)"
        return rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    nonisolated static func makeFormattedComicFileName(
        title: String,
        author: String,
        originalTitle: String?,
        fileExtension: String
    ) -> String {
        let cleanTitle = cleanedBookTitleForFileNameStatic(title)
        let cleanAuthor = stripOuterBracketsStatic(author)
        let cleanOriginal = stripOuterBracketsStatic(originalTitle ?? "")
        let cleanExt = fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        var baseName = ""
        if !cleanAuthor.isEmpty {
            baseName += "[\(cleanAuthor)]"
        }
        baseName += "《\(cleanTitle)》"
        if !cleanOriginal.isEmpty {
            baseName += "[\(cleanOriginal)]"
        }

        let rawName = (cleanExt.isEmpty || cleanExt.lowercased() == "folder")
            ? baseName
            : "\(baseName).\(cleanExt)"
        return rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    func formattedNovelFileName(title: String, author: String, fileExtension: String) -> String {
        Self.makeFormattedNovelFileName(title: title, author: author, fileExtension: fileExtension)
    }

    func formattedComicFileName(
        title: String,
        author: String,
        originalTitle: String?,
        fileExtension: String
    ) -> String {
        Self.makeFormattedComicFileName(
            title: title,
            author: author,
            originalTitle: originalTitle,
            fileExtension: fileExtension
        )
    }

    func expectedFormattedFileName(for book: BookItem, currentURL: URL) -> String {
        switch book.format {
        case .txt:
            let currentExt = currentURL.pathExtension.lowercased()
            let fileExt = currentExt.isEmpty ? book.format.rawValue : currentExt
            return formattedNovelFileName(
                title: book.title,
                author: book.author,
                fileExtension: fileExt
            )
        case .cbz, .zip:
            let currentExt = currentURL.pathExtension.lowercased()
            let fileExt = currentExt.isEmpty ? book.format.rawValue : currentExt
            return formattedComicFileName(
                title: book.title,
                author: book.author,
                originalTitle: book.originalTitle,
                fileExtension: fileExt
            )
        case .folder:
            return formattedComicFileName(
                title: book.title,
                author: book.author,
                originalTitle: book.originalTitle,
                fileExtension: ""
            )
        }
    }

    // The caller removes either the staged path on rollback or the source after commit.
    func stageBookRename(from source: URL, to name: String, in directory: URL) throws -> URL? {
        if source.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL {
            if source.lastPathComponent == name { return nil }
            // On a case-insensitive volume both spellings resolve to the same file.
            if source.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame,
               (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false,
               fileManager.fileExists(atPath: directory.appendingPathComponent(name).path) {
                return nil
            }
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = SafeFileNamer.uniqueDestinationURL(in: directory, originalFileName: name)
        // Hard links avoid duplicating large archives. Folders and volumes without link
        // support use a copy so the original name always remains readable during the save.
        if (try source.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            do {
                try fileManager.linkItem(at: source, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                throw error
            } catch {
                // The filesystem may not allow hard links.
            }
        }
        // A failed recursive copy can leave a partial folder. Only clean up our own
        // temporary path, never a destination another operation might have created.
        let temporary = directory.appendingPathComponent("." + UUID().uuidString + ".tmp")
        defer { try? fileManager.removeItem(at: temporary) }
        try fileManager.copyItem(at: source, to: temporary)
        try fileManager.moveItem(at: temporary, to: destination)
        return destination
    }

    private nonisolated static func mapExtensionToFormatStatic(_ ext: String) -> BookFormat? {
        switch ext {
        case "txt": return .txt
        case "cbz": return .cbz
        case "zip": return .zip
        default: return nil
        }
    }

    private func mapExtensionToFormat(_ ext: String) -> BookFormat? {
        Self.mapExtensionToFormatStatic(ext)
    }

    private func generateCoverForFolder(images: [URL], bookId: UUID, preferredBaseName: String? = nil) -> String? {
        guard let first = images.first,
              let img = ComicImageEngine.downsample(url: first, maxDimension: 700) else {
            return nil
        }
        return saveCoverImage(img, for: bookId, category: .comic, preferredBaseName: preferredBaseName)
    }

    @discardableResult
    func saveCoverImage(
        _ image: UIImage,
        for bookId: UUID,
        category overrideCategory: BookStorageCategory? = nil,
        preferredBaseName: String? = nil
    ) -> String? {
        let book = books.first(where: { $0.id == bookId })
        let category = overrideCategory ?? book.map { BookStorageCategory.category(for: $0.format) } ?? .novel
        let coversDir = category.coversURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: coversDir, withIntermediateDirectories: true)

        let rawBase = preferredBaseName
            ?? book.map {
                $0.format == .folder
                    ? URL(fileURLWithPath: $0.relativePath).lastPathComponent
                    : URL(fileURLWithPath: $0.relativePath).deletingPathExtension().lastPathComponent
            }
            ?? bookId.uuidString
        let cleanBase = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let coverFileName = "\(cleanBase.isEmpty ? bookId.uuidString : cleanBase)_cover.jpg"
        let destURL = SafeFileNamer.uniqueDestinationURL(in: coversDir, originalFileName: coverFileName)

        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try data.write(to: destURL, options: .atomic)
            return relativePathInDocuments(category: category, subcomponents: ["Covers", destURL.lastPathComponent])
        } catch {
            return nil
        }
    }

    func removeCoverIfUnreferenced(_ coverName: String?) {
        guard let coverName, !coverName.isEmpty else { return }
        let stillUsedByBook = books.contains { $0.coverImageName == coverName }
        let stillUsedBySeries = series.contains { $0.coverImageName == coverName }
        guard !stillUsedByBook && !stillUsedBySeries else {
            return
        }
        coverImageCache.removeObject(forKey: coverName as NSString)
        if let url = coverURL(for: coverName) {
            try? fileManager.removeItem(at: url)
        }
    }

    func updateCustomCover(for bookId: UUID, image: UIImage) {
        guard !libraryUnavailable, let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        var updated = books[idx]
        let category = BookStorageCategory.category(for: updated.format)
        if let name = saveCoverImage(image, for: bookId, category: category) {
            updated.coverImageName = name
            updateBook(updated)
        }
    }

    // MARK: - Chapters Persistence

    func stageChapters(_ chapters: [ChapterItem], stem: String) -> String? {
        guard !chapters.isEmpty else { return nil }
        let directory = BookStorageCategory.novel.chaptersURL(in: documentsDirectory)
        let url = SafeFileNamer.uniqueDestinationURL(in: directory, originalFileName: stem + ".json")
        do {
            try encoder.encode(chapters).write(to: url, options: .atomic)
            return relativePathInDocuments(category: .novel, subcomponents: ["Chapters", url.lastPathComponent])
        } catch { return nil }
    }

    private func chaptersFileURL(for book: BookItem) -> URL? {
        guard BookStorageCategory.category(for: book.format) == .novel else { return nil }
        if let rel = book.chaptersRelativePath, !rel.isEmpty {
            return urlInDocuments(relativePath: rel)
        }
        let stem = URL(fileURLWithPath: book.relativePath).deletingPathExtension().lastPathComponent
        let namedURL = BookStorageCategory.novel.chaptersURL(in: documentsDirectory).appendingPathComponent("\(stem).json")
        if fileManager.fileExists(atPath: namedURL.path) {
            return namedURL
        }
        return BookStorageCategory.novel.chaptersURL(in: documentsDirectory).appendingPathComponent("\(book.id.uuidString).json")
    }

    @discardableResult
    func saveChapters(_ chapters: [ChapterItem], for bookId: UUID, preferredBaseName: String? = nil) -> String? {
        let chaptersDir = BookStorageCategory.novel.chaptersURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: chaptersDir, withIntermediateDirectories: true)

        let bookIndex = books.firstIndex(where: { $0.id == bookId })
        let destURL: URL
        let relPath: String

        if let idx = bookIndex, let existingRel = books[idx].chaptersRelativePath, !existingRel.isEmpty {
            destURL = urlInDocuments(relativePath: existingRel)
            relPath = existingRel
        } else {
            let rawStem = preferredBaseName
                ?? bookIndex.map { URL(fileURLWithPath: books[$0].relativePath).deletingPathExtension().lastPathComponent }
                ?? bookId.uuidString
            let cleanStem = rawStem.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = "\(cleanStem.isEmpty ? bookId.uuidString : cleanStem).json"
            destURL = SafeFileNamer.uniqueDestinationURL(in: chaptersDir, originalFileName: fileName)
            relPath = relativePathInDocuments(category: .novel, subcomponents: ["Chapters", destURL.lastPathComponent])
        }

        do { try encoder.encode(chapters).write(to: destURL, options: .atomic) }
        catch { return nil }
        if let idx = bookIndex, books[idx].chaptersRelativePath != relPath {
            books[idx].chaptersRelativePath = relPath
            saveDatabase()
        }
        return relPath
    }

    func loadCachedChapters(for book: BookItem) -> [ChapterItem]? {
        if let url = chaptersFileURL(for: book),
           let data = try? Data(contentsOf: url),
           let cached = try? decoder.decode([ChapterItem].self, from: data),
           !cached.isEmpty {
            return cached
        }
        return nil
    }

    func loadChapters(for book: BookItem) -> [ChapterItem] {
        if let cached = loadCachedChapters(for: book) {
            return cached
        }
        let sourceURL = fileURL(for: book)
        let stem = URL(fileURLWithPath: book.relativePath).deletingPathExtension().lastPathComponent
        if book.format == .txt,
           let parsed = try? TxtParserService.shared.loadText(from: sourceURL, preferredEncodingRaw: book.txtEncodingRaw) {
            let chapters = TxtParserService.shared.segmentChapters(in: parsed.text, config: book.txtRuleConfig ?? TxtChapterRuleConfig())
            saveChapters(chapters, for: book.id, preferredBaseName: stem)
            return chapters
        }
        return []
    }

    // MARK: - Active Font

    func activeUIFont(size: CGFloat) -> UIFont {
        if let name = preferences.novelFontFamily.uiFontName,
           let font = UIFont(name: name, size: size) {
            return font
        }
        return UIFont.systemFont(ofSize: size)
    }
}