import Foundation
import UIKit

enum ImportDuplicateMatchReason: Equatable {
    case exactFileAndSize
    case normalizedTitleAndFormat

    var displayDescription: String {
        switch self {
        case .exactFileAndSize:
            return "文件名与大小完全一致"
        case .normalizedTitleAndFormat:
            return "书名与格式相同"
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

    var isExactFileMatch: Bool {
        reason == .exactFileAndSize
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

    // MARK: - Duplicate Detection & Replacement

    private struct ImportCandidateInfo {
        let format: BookFormat
        let rawFileName: String
        let expectedStoredFileName: String
        let parsedTitle: String
        let normalizedTitle: String
        let fileSize: Int64
    }

    static func normalizedBookTitle(_ raw: String) -> String {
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

    static func normalizedImportFileName(_ raw: String) -> String {
        let cleaned = (raw as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.folding(
            options: [.caseInsensitive, .widthInsensitive],
            locale: .current
        )
    }

    private func inspectImportCandidate(at sourceURL: URL) -> ImportCandidateInfo? {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            return nil
        }

        let rawFileName = sourceURL.lastPathComponent
        if isDir.boolValue {
            let images = ComicImageEngine.collectImageURLs(in: sourceURL)
            guard !images.isEmpty else { return nil }
            var totalBytes: Int64 = 0
            for imgURL in images {
                if let attrs = try? fileManager.attributesOfItem(atPath: imgURL.path),
                   let size = attrs[.size] as? Int64 {
                    totalBytes += size
                }
            }
            let parsedMeta = FilenameMetadataParser.parse(rawName: rawFileName, isComic: true)
            let expectedStoredFileName = formattedComicFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                fileExtension: ""
            )
            return ImportCandidateInfo(
                format: .folder,
                rawFileName: rawFileName,
                expectedStoredFileName: expectedStoredFileName,
                parsedTitle: parsedMeta.title,
                normalizedTitle: Self.normalizedBookTitle(parsedMeta.title),
                fileSize: totalBytes
            )
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard let format = mapExtensionToFormat(ext) else {
            return nil
        }

        let fileSize = (try? fileManager.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64) ?? 0
        let parsedMeta = FilenameMetadataParser.parse(rawName: rawFileName, isComic: format.isComicArchive)
        let expectedStoredFileName: String
        if format == .txt {
            expectedStoredFileName = formattedNovelFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                fileExtension: ext
            )
        } else {
            expectedStoredFileName = formattedComicFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                fileExtension: ext
            )
        }

        return ImportCandidateInfo(
            format: format,
            rawFileName: rawFileName,
            expectedStoredFileName: expectedStoredFileName,
            parsedTitle: parsedMeta.title,
            normalizedTitle: Self.normalizedBookTitle(parsedMeta.title),
            fileSize: fileSize
        )
    }

    func findDuplicate(for sourceURL: URL) -> ImportDuplicateMatch? {
        guard let candidate = inspectImportCandidate(at: sourceURL) else {
            return nil
        }

        if candidate.fileSize > 0 {
            let normRaw = Self.normalizedImportFileName(candidate.rawFileName)
            let normExpected = Self.normalizedImportFileName(candidate.expectedStoredFileName)
            if let existing = books.first(where: { book in
                guard book.format == candidate.format && book.fileSize == candidate.fileSize else {
                    return false
                }
                let stored = Self.normalizedImportFileName(URL(fileURLWithPath: book.relativePath).lastPathComponent)
                return stored == normRaw || stored == normExpected
            }) {
                return ImportDuplicateMatch(
                    existingBook: existing,
                    reason: .exactFileAndSize,
                    incomingTitle: candidate.parsedTitle,
                    incomingFileName: candidate.rawFileName,
                    incomingFormat: candidate.format,
                    incomingFileSize: candidate.fileSize
                )
            }
        }

        if !candidate.normalizedTitle.isEmpty,
           let existing = books.first(where: { book in
               book.format == candidate.format
                   && Self.normalizedBookTitle(book.title) == candidate.normalizedTitle
           }) {
            return ImportDuplicateMatch(
                existingBook: existing,
                reason: .normalizedTitleAndFormat,
                incomingTitle: candidate.parsedTitle,
                incomingFileName: candidate.rawFileName,
                incomingFormat: candidate.format,
                incomingFileSize: candidate.fileSize
            )
        }

        return nil
    }

    func findExactDuplicate(for sourceURL: URL) -> BookItem? {
        guard let match = findDuplicate(for: sourceURL), match.isExactFileMatch else {
            return nil
        }
        return match.existingBook
    }

    private nonisolated static func validatedArchive(at url: URL) async -> ZipArchive? {
        guard let archive = try? ZipArchive(url: url) else { return nil }
        do {
            try archive.validateImages()
            return archive
        } catch { return nil }
    }

    @discardableResult
    func replaceBook(
        _ existingBook: BookItem,
        with sourceURL: URL,
        preserveProgress: Bool,
        updateMetadata: Bool
    ) async -> BookItem? {
        guard !libraryUnavailable, !compressingBookIds.contains(existingBook.id),
              let idx = books.firstIndex(where: { $0.id == existingBook.id }) else {
            return nil
        }
        let currentBook = books[idx]
        let oldFileURL = fileURL(for: currentBook)
        let oldCoverName = currentBook.coverImageName
        let oldChaptersRelativePath = currentBook.chaptersRelativePath

        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            return nil
        }

        let newFormat: BookFormat
        let category: BookStorageCategory
        let targetFilesDir: URL
        var stagedURL: URL?
        var committed = false
        let destURL: URL
        let desiredFileName: String
        let finalTitle: String
        let finalAuthor: String
        let finalOriginalTitle: String?
        var fileSize: Int64 = 0
        var totalUnits = 0
        var newCoverName: String?
        var newChaptersRelativePath: String?
        var txtEncoding: UInt?
        var txtRule: TxtChapterRuleConfig?
        defer {
            if !committed {
                if let stagedURL { try? fileManager.removeItem(at: stagedURL) }
                if let path = newChaptersRelativePath { try? fileManager.removeItem(at: urlInDocuments(relativePath: path)) }
                removeCoverIfUnreferenced(newCoverName)
            }
        }

        if isDir.boolValue {
            let images = ComicImageEngine.collectImageURLs(in: sourceURL)
            guard !images.isEmpty else { return nil }

            newFormat = .folder
            category = .comic
            targetFilesDir = category.filesURL(in: documentsDirectory)
            try? fileManager.createDirectory(at: targetFilesDir, withIntermediateDirectories: true)

            let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: true)
            finalTitle = updateMetadata ? parsedMeta.title : currentBook.title
            finalAuthor = updateMetadata ? (parsedMeta.author ?? "") : currentBook.author
            finalOriginalTitle = updateMetadata ? parsedMeta.originalTitle : currentBook.originalTitle

            desiredFileName = formattedComicFileName(
                title: finalTitle,
                author: finalAuthor,
                originalTitle: finalOriginalTitle,
                fileExtension: ""
            )
            destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: desiredFileName)
            do {
                try fileManager.createDirectory(at: destURL, withIntermediateDirectories: true)
            } catch {
                return nil
            }

            stagedURL = destURL
            var copiedCount = 0
            for (imageIdx, imgURL) in images.enumerated() {
                let ext = imgURL.pathExtension.isEmpty ? "jpg" : imgURL.pathExtension
                let destFile = destURL.appendingPathComponent(
                    String(format: "%05d_%@.%@", imageIdx, imgURL.deletingPathExtension().lastPathComponent, ext)
                )
                do {
                    try fileManager.copyItem(at: imgURL, to: destFile)
                    guard ComicImageEngine.downsample(url: destFile, maxDimension: 64) != nil else { return nil }
                    copiedCount += 1
                    if let attrs = try? fileManager.attributesOfItem(atPath: destFile.path),
                       let size = attrs[.size] as? Int64 {
                        fileSize += size
                    }
                } catch {
                    continue
                }
            }
            guard copiedCount == images.count else { return nil }
            totalUnits = copiedCount
            newCoverName = generateCoverForFolder(
                images: ComicImageEngine.collectImageURLs(in: destURL),
                bookId: currentBook.id,
                preferredBaseName: destURL.lastPathComponent
            )
        } else {
            let ext = sourceURL.pathExtension.lowercased()
            guard let mappedFormat = mapExtensionToFormat(ext) else {
                return nil
            }

            newFormat = mappedFormat
            category = BookStorageCategory.category(for: newFormat)
            targetFilesDir = category.filesURL(in: documentsDirectory)
            try? fileManager.createDirectory(at: targetFilesDir, withIntermediateDirectories: true)

            let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: newFormat.isComicArchive)
            finalTitle = updateMetadata ? parsedMeta.title : currentBook.title
            finalAuthor = updateMetadata ? (parsedMeta.author ?? "") : currentBook.author
            finalOriginalTitle = updateMetadata ? parsedMeta.originalTitle : currentBook.originalTitle

            desiredFileName = (newFormat == .txt)
                ? formattedNovelFileName(title: finalTitle, author: finalAuthor, fileExtension: ext)
                : formattedComicFileName(
                    title: finalTitle,
                    author: finalAuthor,
                    originalTitle: finalOriginalTitle,
                    fileExtension: ext
                )
            destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: desiredFileName)
            do {
                try fileManager.copyItem(at: sourceURL, to: destURL)
            } catch {
                return nil
            }

            stagedURL = destURL
            fileSize = (try? fileManager.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
            let fileStem = destURL.deletingPathExtension().lastPathComponent

            switch newFormat {
            case .txt:
                var ruleConfig = TxtChapterRuleConfig()
                if let parsed = try? TxtParserService.shared.loadText(from: destURL), !parsed.isLossy, !parsed.text.isEmpty {
                    txtEncoding = parsed.encodingRaw
                    let plans = SmartChapterSplitter.detect(text: parsed.text, fallbackChunkSize: ruleConfig.chunkSize)
                    let chapters: [ChapterItem]
                    if let best = plans.first {
                        ruleConfig.preset = .smartAuto
                        ruleConfig.selectedSmartPlanID = best.id
                        chapters = TxtParserService.shared.mapSmartItemsToChapters(best.chapters)
                    } else {
                        chapters = TxtParserService.shared.segmentChapters(in: parsed.text, config: ruleConfig)
                    }
                    totalUnits = chapters.count
                    newChaptersRelativePath = stageChapters(chapters, stem: fileStem)
                    guard newChaptersRelativePath != nil else { return nil }
                }
                txtRule = ruleConfig
            case .cbz, .zip:
                if let archive = await Self.validatedArchive(at: destURL) {
                    let images = archive.sortedImageEntries()
                    totalUnits = images.count
                    if let first = images.first,
                       let data = try? archive.readData(for: first),
                       let img = ComicImageEngine.downsample(data: data, maxDimension: 700) {
                        newCoverName = saveCoverImage(img, for: currentBook.id, category: category, preferredBaseName: fileStem)
                    }
                }
            case .folder:
                break
            }
        }

        guard totalUnits > 0, !Task.isCancelled else { return nil }
        let storedRelativePath = relativePathInDocuments(category: category, subcomponents: ["Files", destURL.lastPathComponent])

        let previousSeries = series
        guard books.contains(currentBook), !compressingBookIds.contains(currentBook.id) else { return nil }
        var updatedBook = currentBook
        updatedBook.title = finalTitle
        updatedBook.author = finalAuthor
        updatedBook.originalTitle = finalOriginalTitle
        updatedBook.format = newFormat
        updatedBook.novelAnchor = nil
        updatedBook.comicAnchor = nil
        updatedBook.relativePath = storedRelativePath
        updatedBook.fileSize = fileSize
        updatedBook.totalUnits = totalUnits

        if newFormat == .txt {
            updatedBook.txtEncodingRaw = txtEncoding
            updatedBook.txtRuleConfig = txtRule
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
            let maxValidIndex = max(0, totalUnits - 1)
            if newFormat == .txt {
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

        guard let latestIdx = books.firstIndex(where: { $0.id == currentBook.id }) else {
            return nil
        }
        books[latestIdx] = updatedBook
        guard commitDatabase() else {
            books[latestIdx] = currentBook
            series = previousSeries
            return nil
        }
        committed = true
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

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            return nil
        }

        let bookId = UUID()

        if isDir.boolValue {
            let images = ComicImageEngine.collectImageURLs(in: sourceURL)
            guard !images.isEmpty else { return nil }

            let comicFilesDir = BookStorageCategory.comic.filesURL(in: documentsDirectory)
            try? fileManager.createDirectory(at: comicFilesDir, withIntermediateDirectories: true)
            let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: true)
            let initialFolderName = formattedComicFileName(
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                fileExtension: ""
            )
            let destFolder = SafeFileNamer.uniqueDestinationURL(in: comicFilesDir, originalFileName: initialFolderName)
            let folderName = destFolder.lastPathComponent
            do { try fileManager.createDirectory(at: destFolder, withIntermediateDirectories: true) }
            catch { return nil }
            var committed = false
            defer { if !committed { try? fileManager.removeItem(at: destFolder) } }

            var totalBytes: Int64 = 0
            for (idx, imgURL) in images.enumerated() {
                let ext = imgURL.pathExtension.isEmpty ? "jpg" : imgURL.pathExtension
                let destFile = destFolder.appendingPathComponent(String(format: "%05d_%@.%@", idx, imgURL.deletingPathExtension().lastPathComponent, ext))
                guard !Task.isCancelled,
                      (try? fileManager.copyItem(at: imgURL, to: destFile)) != nil,
                      ComicImageEngine.downsample(url: destFile, maxDimension: 64) != nil else { return nil }
                if let attrs = try? fileManager.attributesOfItem(atPath: destFile.path),
                   let size = attrs[.size] as? Int64 {
                    totalBytes += size
                }
            }

            let coverName = generateCoverForFolder(
                images: ComicImageEngine.collectImageURLs(in: destFolder),
                bookId: bookId,
                preferredBaseName: folderName
            )
            let relativePath = relativePathInDocuments(category: .comic, subcomponents: ["Files", folderName])
            var book = BookItem(
                id: bookId,
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                format: .folder,
                relativePath: relativePath,
                coverImageName: coverName,
                fileSize: totalBytes,
                totalUnits: images.count
            )
            let previousSeries = series
            assignSeriesIfNeeded(book: &book, seriesTitle: seriesTitle)
            books.insert(book, at: 0)
            guard commitDatabase() else {
                books.removeFirst()
                series = previousSeries
                removeCoverIfUnreferenced(coverName)
                return nil
            }
            committed = true
            if book.format.isComicArchive && preferences.comicCompressionMode != .off {
                enqueueComicCompression(bookIDs: [book.id])
            }
            return book
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard let format = mapExtensionToFormat(ext) else {
            return nil
        }

        let category = BookStorageCategory.category(for: format)
        let targetFilesDir = category.filesURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: targetFilesDir, withIntermediateDirectories: true)

        let isNovel = (format == .txt)
        let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: format.isComicArchive)
        let title = parsedMeta.title
        let author = parsedMeta.author ?? ""
        let originalTitle = parsedMeta.originalTitle

        let initialFileName = isNovel
            ? formattedNovelFileName(title: title, author: author, fileExtension: ext)
            : formattedComicFileName(title: title, author: author, originalTitle: originalTitle, fileExtension: ext)
        let destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: initialFileName)
        do {
            try fileManager.copyItem(at: sourceURL, to: destURL)
        } catch {
            return nil
        }

        let storedFileName = destURL.lastPathComponent
        let fileStem = destURL.deletingPathExtension().lastPathComponent
        let relativePath = relativePathInDocuments(category: category, subcomponents: ["Files", storedFileName])

        let fileSize = (try? fileManager.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
        var coverName: String?
        var chaptersRelativePath: String?
        var totalUnits = 0
        var txtEncoding: UInt?
        var txtRule = TxtChapterRuleConfig()
        var committed = false
        defer {
            if !committed {
                try? fileManager.removeItem(at: destURL)
                if let path = chaptersRelativePath { try? fileManager.removeItem(at: urlInDocuments(relativePath: path)) }
                removeCoverIfUnreferenced(coverName)
            }
        }

        switch format {
        case .txt:
            if let parsed = try? TxtParserService.shared.loadText(from: destURL), !parsed.text.isEmpty {
                txtEncoding = parsed.encodingRaw
                let plans = SmartChapterSplitter.detect(text: parsed.text, fallbackChunkSize: txtRule.chunkSize)
                let chapters: [ChapterItem]
                if let best = plans.first {
                    txtRule.preset = .smartAuto
                    txtRule.selectedSmartPlanID = best.id
                    chapters = TxtParserService.shared.mapSmartItemsToChapters(best.chapters)
                } else {
                    chapters = TxtParserService.shared.segmentChapters(in: parsed.text, config: txtRule)
                }
                totalUnits = chapters.count
                chaptersRelativePath = stageChapters(chapters, stem: fileStem)
                guard chaptersRelativePath != nil else { return nil }
            }
        case .cbz, .zip:
            if let archive = await Self.validatedArchive(at: destURL) {
                let images = archive.sortedImageEntries()
                totalUnits = images.count
                if let first = images.first,
                   let data = try? archive.readData(for: first),
                   let img = ComicImageEngine.downsample(data: data, maxDimension: 700) {
                    coverName = saveCoverImage(img, for: bookId, category: category, preferredBaseName: fileStem)
                }
            }
        case .folder:
            break
        }

        guard totalUnits > 0, !Task.isCancelled else { return nil }
        var book = BookItem(
            id: bookId,
            title: title,
            author: author,
            originalTitle: originalTitle,
            format: format,
            relativePath: relativePath,
            coverImageName: coverName,
            chaptersRelativePath: chaptersRelativePath,
            fileSize: fileSize,
            totalUnits: totalUnits,
            txtEncodingRaw: txtEncoding,
            txtRuleConfig: format == .txt ? txtRule : nil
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

    private func cleanedBookTitleForFileName(_ title: String) -> String {
        var cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.hasPrefix("《") && cleanTitle.hasSuffix("》") && cleanTitle.count >= 2 {
            cleanTitle = String(cleanTitle.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleanTitle.isEmpty ? "未命名" : cleanTitle
    }

    private func stripOuterBrackets(_ raw: String) -> String {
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

    func formattedNovelFileName(title: String, author: String, fileExtension: String) -> String {
        let cleanTitle = cleanedBookTitleForFileName(title)
        let cleanAuthor = stripOuterBrackets(author)
        let cleanExt = fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        let baseName = cleanAuthor.isEmpty ? "《\(cleanTitle)》" : "[\(cleanAuthor)]《\(cleanTitle)》"
        let rawName = cleanExt.isEmpty ? baseName : "\(baseName).\(cleanExt)"
        return rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    func formattedComicFileName(
        title: String,
        author: String,
        originalTitle: String?,
        fileExtension: String
    ) -> String {
        let cleanTitle = cleanedBookTitleForFileName(title)
        let cleanAuthor = stripOuterBrackets(author)
        let cleanOriginal = stripOuterBrackets(originalTitle ?? "")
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

    func renameBookFile(from currentURL: URL, toDesiredFileName desiredFileName: String, in directory: URL) -> URL? {
        let normalizedCurrentURL = currentURL.standardizedFileURL
        let normalizedDirectory = directory.standardizedFileURL
        let sanitizedDesiredName = desiredFileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitizedDesiredName.isEmpty else {
            return nil
        }

        let currentName = normalizedCurrentURL.lastPathComponent
        let isSameDir = normalizedCurrentURL.deletingLastPathComponent().standardizedFileURL == normalizedDirectory

        if isSameDir && currentName == sanitizedDesiredName {
            return nil
        }

        try? fileManager.createDirectory(at: normalizedDirectory, withIntermediateDirectories: true)

        if isSameDir && currentName.caseInsensitiveCompare(sanitizedDesiredName) == .orderedSame {
            let tempURL = normalizedDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")
            do {
                try fileManager.moveItem(at: normalizedCurrentURL, to: tempURL)
                let exactDestURL = normalizedDirectory.appendingPathComponent(sanitizedDesiredName)
                do {
                    try fileManager.moveItem(at: tempURL, to: exactDestURL)
                    return exactDestURL
                } catch {
                    try? fileManager.moveItem(at: tempURL, to: normalizedCurrentURL)
                    return nil
                }
            } catch {
                return nil
            }
        }

        let destURL = SafeFileNamer.uniqueDestinationURL(in: normalizedDirectory, originalFileName: sanitizedDesiredName)
        do {
            try fileManager.moveItem(at: normalizedCurrentURL, to: destURL)
            return destURL
        } catch {
            return nil
        }
    }

    private func mapExtensionToFormat(_ ext: String) -> BookFormat? {
        switch ext {
        case "txt": return .txt
        case "cbz": return .cbz
        case "zip": return .zip
        default: return nil
        }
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
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let oldCover = books[idx].coverImageName
        let category = BookStorageCategory.category(for: books[idx].format)
        if let name = saveCoverImage(image, for: bookId, category: category) {
            books[idx].coverImageName = name
            removeCoverIfUnreferenced(oldCover)
            saveDatabase()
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