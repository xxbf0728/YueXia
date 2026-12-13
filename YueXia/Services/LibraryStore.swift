import Foundation
import SwiftUI
import UIKit
import PDFKit
import CoreText
import Observation

struct LibraryDatabase: Codable {
    var books: [BookItem] = []
    var series: [BookSeries] = []
    var annotations: [AnnotationItem] = []
    var tags: [String] = ["待看", "收藏", "名场面", "伏笔", "生肉", "完结"]
    var preferences: ReaderPreferences = ReaderPreferences()
}

struct RegisteredCustomFont: Identifiable, Hashable {
    let fileName: String
    let postScriptName: String
    let displayName: String

    var id: String { fileName }
}

@MainActor
@Observable
final class LibraryStore {
    var books: [BookItem] = []
    var series: [BookSeries] = []
    var annotations: [AnnotationItem] = []
    var tags: [String] = []
    var preferences: ReaderPreferences = ReaderPreferences()
    var customFonts: [RegisteredCustomFont] = []
    var statusBanner: String?

    private static let filenameMetadataMigrationKey = "yuexia_filename_metadata_migrated_v1"

    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()
    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    // MARK: - Directory Structure

    var documentsRoot: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library", isDirectory: true)
    }

    var filesDirectory: URL { documentsRoot.appendingPathComponent("Files", isDirectory: true) }
    var coversDirectory: URL { documentsRoot.appendingPathComponent("Covers", isDirectory: true) }
    var chaptersDirectory: URL { documentsRoot.appendingPathComponent("Chapters", isDirectory: true) }
    var fontsDirectory: URL { documentsRoot.appendingPathComponent("Fonts", isDirectory: true) }
    var exportsDirectory: URL { documentsRoot.appendingPathComponent("Exports", isDirectory: true) }
    var clippedPanelsDirectory: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClippedPanels", isDirectory: true)
    }
    var databaseURL: URL { documentsRoot.appendingPathComponent("database.json") }

    init() {
        ensureDirectoriesExist()
        loadDatabase()
        migrateLegacyFilenameMetadataIfNeeded()
        loadAndRegisterCustomFonts()
    }

    private func ensureDirectoriesExist() {
        for dir in [documentsRoot, filesDirectory, coversDirectory, chaptersDirectory, fontsDirectory, exportsDirectory, clippedPanelsDirectory] {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Persistence

    func loadDatabase() {
        guard fileManager.fileExists(atPath: databaseURL.path),
              let data = try? Data(contentsOf: databaseURL),
              let db = try? decoder.decode(LibraryDatabase.self, from: data) else {
            let fresh = LibraryDatabase()
            self.books = fresh.books
            self.series = fresh.series
            self.annotations = fresh.annotations
            self.tags = fresh.tags
            self.preferences = fresh.preferences
            saveDatabase()
            return
        }
        self.books = db.books
        self.series = db.series
        self.annotations = db.annotations
        self.tags = db.tags
        self.preferences = db.preferences
    }

    private func migrateLegacyFilenameMetadataIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.filenameMetadataMigrationKey) else { return }

        var didMutate = false
        for i in books.indices {
            let parsed = FilenameMetadataParser.parse(rawName: books[i].title, isComic: books[i].isComicExperience)
            if parsed.title != books[i].title {
                books[i].title = parsed.title
                didMutate = true
            }

            let existingAuthor = books[i].author.trimmingCharacters(in: .whitespacesAndNewlines)
            if existingAuthor.isEmpty, let parsedAuthor = parsed.author, !parsedAuthor.isEmpty {
                books[i].author = parsedAuthor
                didMutate = true
            }

            let existingOriginal = books[i].originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if existingOriginal.isEmpty, let parsedOriginal = parsed.originalTitle, !parsedOriginal.isEmpty {
                books[i].originalTitle = parsedOriginal
                didMutate = true
            }
        }

        if didMutate {
            saveDatabase()
        }
        UserDefaults.standard.set(true, forKey: Self.filenameMetadataMigrationKey)
    }

    func saveDatabase() {
        let db = LibraryDatabase(
            books: books,
            series: series,
            annotations: annotations,
            tags: tags,
            preferences: preferences
        )
        if let data = try? encoder.encode(db) {
            try? data.write(to: databaseURL, options: .atomic)
        }
    }

    // MARK: - File Path Helpers

    func fileURL(for book: BookItem) -> URL {
        filesDirectory.appendingPathComponent(book.relativePath)
    }

    func coverURL(for coverName: String?) -> URL? {
        guard let coverName, !coverName.isEmpty else { return nil }
        let url = coversDirectory.appendingPathComponent(coverName)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func coverImage(for coverName: String?) -> UIImage? {
        guard let url = coverURL(for: coverName) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    func clippedPanelURL(for fileName: String?) -> URL? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let url = clippedPanelsDirectory.appendingPathComponent(fileName)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func clippedPanelImage(for fileName: String?) -> UIImage? {
        guard let url = clippedPanelURL(for: fileName) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    @discardableResult
    func saveClippedPanelImage(_ image: UIImage, annotationId: UUID = UUID()) -> String? {
        try? fileManager.createDirectory(at: clippedPanelsDirectory, withIntermediateDirectories: true)
        let fileName = "\(annotationId.uuidString).jpg"
        let url = clippedPanelsDirectory.appendingPathComponent(fileName)
        guard let data = image.jpegData(compressionQuality: 0.90) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    // MARK: - Importing Books, Folders & Fonts

    @discardableResult
    func importURL(_ sourceURL: URL, seriesTitle: String? = nil) async -> BookItem? {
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

            let folderName = bookId.uuidString
            let destFolder = filesDirectory.appendingPathComponent(folderName, isDirectory: true)
            try? fileManager.createDirectory(at: destFolder, withIntermediateDirectories: true)

            var totalBytes: Int64 = 0
            for (idx, imgURL) in images.enumerated() {
                let ext = imgURL.pathExtension.isEmpty ? "jpg" : imgURL.pathExtension
                let destFile = destFolder.appendingPathComponent(String(format: "%05d_%@.%@", idx, imgURL.deletingPathExtension().lastPathComponent, ext))
                try? fileManager.copyItem(at: imgURL, to: destFile)
                if let attrs = try? fileManager.attributesOfItem(atPath: destFile.path),
                   let size = attrs[.size] as? Int64 {
                    totalBytes += size
                }
            }

            let coverName = generateCoverForFolder(images: ComicImageEngine.collectImageURLs(in: destFolder), bookId: bookId)
            let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: true)
            var book = BookItem(
                id: bookId,
                title: parsedMeta.title,
                author: parsedMeta.author ?? "",
                originalTitle: parsedMeta.originalTitle,
                format: .folder,
                relativePath: folderName,
                coverImageName: coverName,
                fileSize: totalBytes,
                totalUnits: images.count
            )
            assignSeriesIfNeeded(book: &book, seriesTitle: seriesTitle)
            books.insert(book, at: 0)
            saveDatabase()
            return book
        }

        let ext = sourceURL.pathExtension.lowercased()
        if ext == "ttf" || ext == "otf" {
            importCustomFont(from: sourceURL)
            return nil
        }

        guard let format = mapExtensionToFormat(ext) else {
            return nil
        }

        let safeBaseName = "\(bookId.uuidString).\(ext)"
        let destURL = filesDirectory.appendingPathComponent(safeBaseName)
        do {
            if fileManager.fileExists(atPath: destURL.path) {
                try fileManager.removeItem(at: destURL)
            }
            try fileManager.copyItem(at: sourceURL, to: destURL)
        } catch {
            return nil
        }

        let fileSize = (try? fileManager.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
        let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: format.isComicArchive)
        var title = parsedMeta.title
        var author = parsedMeta.author ?? ""
        let originalTitle = parsedMeta.originalTitle
        var coverName: String?
        var totalUnits = 0
        var txtEncoding: UInt?
        let txtRule = TxtChapterRuleConfig()

        switch format {
        case .txt:
            if let parsed = try? TxtParserService.shared.loadText(from: destURL) {
                txtEncoding = parsed.encodingRaw
                let chapters = TxtParserService.shared.segmentChapters(in: parsed.text, config: txtRule)
                totalUnits = chapters.count
                saveChapters(chapters, for: bookId)
            }
        case .epub:
            if let epubData = try? EpubParserService.shared.parseBook(bookId: bookId, epubURL: destURL) {
                if let rawEpubTitle = epubData.title?.trimmingCharacters(in: .whitespacesAndNewlines), !rawEpubTitle.isEmpty {
                    let parsedEpubTitle = FilenameMetadataParser.parse(rawName: rawEpubTitle, isComic: false)
                    title = parsedEpubTitle.title
                    if author.isEmpty, let parsedAuthor = parsedEpubTitle.author {
                        author = parsedAuthor
                    }
                }
                if let epubAuthor = epubData.author?.trimmingCharacters(in: .whitespacesAndNewlines), !epubAuthor.isEmpty {
                    author = epubAuthor
                }
                totalUnits = epubData.chapters.count
                saveChapters(epubData.chapters, for: bookId)
                if let rawCover = epubData.coverData, let img = UIImage(data: rawCover) {
                    coverName = saveCoverImage(img, for: bookId)
                }
            }
        case .cbz, .zip:
            if let archive = try? ZipArchive(url: destURL) {
                let images = archive.sortedImageEntries()
                totalUnits = images.count
                if let first = images.first,
                   let data = try? archive.readData(for: first),
                   let img = ComicImageEngine.downsample(data: data, maxDimension: 700) {
                    coverName = saveCoverImage(img, for: bookId)
                }
            }
        case .pdf:
            if let doc = PDFDocument(url: destURL) {
                totalUnits = doc.pageCount
                if let rawPdfTitle = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String {
                    let trimmedPdfTitle = rawPdfTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedPdfTitle.isEmpty {
                        let parsedPdfTitle = FilenameMetadataParser.parse(rawName: trimmedPdfTitle, isComic: false)
                        title = parsedPdfTitle.title
                        if author.isEmpty, let parsedAuthor = parsedPdfTitle.author {
                            author = parsedAuthor
                        }
                    }
                }
                if let rawPdfAuthor = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String {
                    let trimmedPdfAuthor = rawPdfAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedPdfAuthor.isEmpty {
                        author = trimmedPdfAuthor
                    }
                }
                if let firstPage = doc.page(at: 0) {
                    let thumb = firstPage.thumbnail(of: CGSize(width: 480, height: 680), for: .mediaBox)
                    coverName = saveCoverImage(thumb, for: bookId)
                }
            }
        case .folder:
            break
        }

        var book = BookItem(
            id: bookId,
            title: title,
            author: author,
            originalTitle: originalTitle,
            format: format,
            relativePath: safeBaseName,
            coverImageName: coverName,
            fileSize: fileSize,
            totalUnits: totalUnits,
            txtEncodingRaw: txtEncoding,
            txtRuleConfig: format == .txt ? txtRule : nil
        )
        assignSeriesIfNeeded(book: &book, seriesTitle: seriesTitle)
        books.insert(book, at: 0)
        saveDatabase()
        return book
    }

    private func mapExtensionToFormat(_ ext: String) -> BookFormat? {
        switch ext {
        case "txt": return .txt
        case "epub": return .epub
        case "cbz": return .cbz
        case "zip": return .zip
        case "pdf": return .pdf
        default: return nil
        }
    }

    private func generateCoverForFolder(images: [URL], bookId: UUID) -> String? {
        guard let first = images.first,
              let img = ComicImageEngine.downsample(url: first, maxDimension: 700) else {
            return nil
        }
        return saveCoverImage(img, for: bookId)
    }

    @discardableResult
    func saveCoverImage(_ image: UIImage, for bookId: UUID) -> String? {
        let fileName = "\(bookId.uuidString)_cover.jpg"
        let url = coversDirectory.appendingPathComponent(fileName)
        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    func updateCustomCover(for bookId: UUID, image: UIImage) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        if let name = saveCoverImage(image, for: bookId) {
            books[idx].coverImageName = name
            saveDatabase()
        }
    }

    // MARK: - Chapters Persistence

    private func chaptersURL(for bookId: UUID) -> URL {
        chaptersDirectory.appendingPathComponent("\(bookId.uuidString).json")
    }

    func saveChapters(_ chapters: [ChapterItem], for bookId: UUID) {
        if let data = try? encoder.encode(chapters) {
            try? data.write(to: chaptersURL(for: bookId), options: .atomic)
        }
    }

    func loadChapters(for book: BookItem) -> [ChapterItem] {
        let url = chaptersURL(for: book.id)
        if let data = try? Data(contentsOf: url),
           let cached = try? decoder.decode([ChapterItem].self, from: data),
           !cached.isEmpty {
            return cached
        }
        let sourceURL = fileURL(for: book)
        if book.format == .txt,
           let parsed = try? TxtParserService.shared.loadText(from: sourceURL, preferredEncodingRaw: book.txtEncodingRaw) {
            let chapters = TxtParserService.shared.segmentChapters(in: parsed.text, config: book.txtRuleConfig ?? TxtChapterRuleConfig())
            saveChapters(chapters, for: book.id)
            return chapters
        }
        if book.format == .epub,
           let epub = try? EpubParserService.shared.parseBook(bookId: book.id, epubURL: sourceURL) {
            saveChapters(epub.chapters, for: book.id)
            return epub.chapters
        }
        return []
    }

    // MARK: - Book & Series CRUD

    func updateBook(_ book: BookItem) {
        guard let idx = books.firstIndex(where: { $0.id == book.id }) else { return }
        books[idx] = book
        for tag in book.tags {
            registerTagIfNeeded(tag)
        }
        saveDatabase()
    }

    func updateProgress(
        bookId: UUID,
        progress: Double,
        chapterIndex: Int? = nil,
        charOffset: Int? = nil,
        pageIndex: Int? = nil,
        totalUnits: Int? = nil
    ) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].progress = max(0, min(1, progress))
        books[idx].lastOpenedAt = Date()
        if let chapterIndex { books[idx].currentChapterIndex = chapterIndex }
        if let charOffset { books[idx].currentCharOffset = charOffset }
        if let pageIndex { books[idx].currentPageIndex = pageIndex }
        if let totalUnits { books[idx].totalUnits = totalUnits }
        saveDatabase()
    }

    func deleteBook(_ book: BookItem) {
        let removedClips = annotations.filter { $0.bookId == book.id }.compactMap(\.clippedImageName)
        for fileName in removedClips {
            try? fileManager.removeItem(at: clippedPanelsDirectory.appendingPathComponent(fileName))
        }
        books.removeAll { $0.id == book.id }
        annotations.removeAll { $0.bookId == book.id }
        for sIdx in series.indices {
            series[sIdx].bookIds.removeAll { $0 == book.id }
        }
        try? fileManager.removeItem(at: fileURL(for: book))
        if let cover = book.coverImageName {
            try? fileManager.removeItem(at: coversDirectory.appendingPathComponent(cover))
        }
        try? fileManager.removeItem(at: chaptersURL(for: book.id))
        let epubCache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EPUB/\(book.id.uuidString)")
        try? fileManager.removeItem(at: epubCache)
        saveDatabase()
    }

    func createSeries(title: String, initialBookIds: [UUID] = [], tags: [String] = []) -> BookSeries {
        let newSeries = BookSeries(
            title: title,
            tags: tags,
            coverImageName: initialBookIds.first.flatMap { id in books.first(where: { $0.id == id })?.coverImageName },
            bookIds: initialBookIds
        )
        series.insert(newSeries, at: 0)
        for (order, bId) in initialBookIds.enumerated() {
            if let idx = books.firstIndex(where: { $0.id == bId }) {
                books[idx].seriesId = newSeries.id
                books[idx].seriesOrder = order
            }
        }
        tags.forEach { registerTagIfNeeded($0) }
        saveDatabase()
        return newSeries
    }

    func assignBook(_ bookId: UUID, toSeries seriesId: UUID?) {
        guard let bIdx = books.firstIndex(where: { $0.id == bookId }) else { return }
        if let oldSeriesId = books[bIdx].seriesId,
           let oldIdx = series.firstIndex(where: { $0.id == oldSeriesId }) {
            series[oldIdx].bookIds.removeAll { $0 == bookId }
        }
        books[bIdx].seriesId = seriesId
        if let seriesId, let sIdx = series.firstIndex(where: { $0.id == seriesId }) {
            if !series[sIdx].bookIds.contains(bookId) {
                series[sIdx].bookIds.append(bookId)
            }
            books[bIdx].seriesOrder = series[sIdx].bookIds.count - 1
            if series[sIdx].coverImageName == nil {
                series[sIdx].coverImageName = books[bIdx].coverImageName
            }
            series[sIdx].updatedAt = Date()
        }
        saveDatabase()
    }

    private func assignSeriesIfNeeded(book: inout BookItem, seriesTitle: String?) {
        guard let rawTitle = seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTitle.isEmpty else { return }
        if let sIdx = series.firstIndex(where: { $0.title == rawTitle }) {
            book.seriesId = series[sIdx].id
            book.seriesOrder = series[sIdx].bookIds.count
            series[sIdx].bookIds.append(book.id)
            series[sIdx].updatedAt = Date()
        } else {
            let created = BookSeries(
                title: rawTitle,
                coverImageName: book.coverImageName,
                bookIds: [book.id]
            )
            series.insert(created, at: 0)
            book.seriesId = created.id
            book.seriesOrder = 0
        }
    }

    func booksInSeries(_ item: BookSeries) -> [BookItem] {
        let lookup = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let ordered = item.bookIds.compactMap { lookup[$0] }
        if !ordered.isEmpty { return ordered }
        return books.filter { $0.seriesId == item.id }.sorted { $0.seriesOrder < $1.seriesOrder }
    }

    func nextVolume(after book: BookItem) -> BookItem? {
        guard let sId = book.seriesId,
              let s = series.first(where: { $0.id == sId }) else { return nil }
        let list = booksInSeries(s)
        guard let idx = list.firstIndex(where: { $0.id == book.id }), idx + 1 < list.count else {
            return nil
        }
        return list[idx + 1]
    }

    func deleteSeries(_ item: BookSeries, deleteBooks: Bool) {
        let members = booksInSeries(item)
        if deleteBooks {
            for b in members {
                self.deleteBook(b)
            }
        } else {
            for idx in books.indices where books[idx].seriesId == item.id {
                books[idx].seriesId = nil
            }
        }
        series.removeAll { $0.id == item.id }
        saveDatabase()
    }

    // MARK: - Tags & Annotations

    func registerTagIfNeeded(_ tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !tags.contains(clean) {
            tags.append(clean)
        }
    }

    func renameTag(from oldName: String, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, oldName != clean else { return }
        if let idx = tags.firstIndex(of: oldName) {
            tags[idx] = clean
            tags = Array(NSOrderedSet(array: tags)) as? [String] ?? tags
        }
        for i in books.indices {
            if let tIdx = books[i].tags.firstIndex(of: oldName) {
                books[i].tags[tIdx] = clean
                books[i].tags = Array(NSOrderedSet(array: books[i].tags)) as? [String] ?? books[i].tags
            }
        }
        for i in series.indices {
            if let tIdx = series[i].tags.firstIndex(of: oldName) {
                series[i].tags[tIdx] = clean
            }
        }
        for i in annotations.indices {
            if let tIdx = annotations[i].tags.firstIndex(of: oldName) {
                annotations[i].tags[tIdx] = clean
            }
        }
        saveDatabase()
    }

    func deleteTag(_ tagName: String) {
        tags.removeAll { $0 == tagName }
        for i in books.indices { books[i].tags.removeAll { $0 == tagName } }
        for i in series.indices { series[i].tags.removeAll { $0 == tagName } }
        for i in annotations.indices { annotations[i].tags.removeAll { $0 == tagName } }
        saveDatabase()
    }

    func upsertAnnotation(_ item: AnnotationItem) {
        var copy = item
        copy.updatedAt = Date()
        copy.tags.forEach { registerTagIfNeeded($0) }
        if let idx = annotations.firstIndex(where: { $0.id == copy.id }) {
            annotations[idx] = copy
        } else {
            annotations.insert(copy, at: 0)
        }
        saveDatabase()
    }

    func deleteAnnotation(_ id: UUID) {
        if let existing = annotations.first(where: { $0.id == id }),
           let fileName = existing.clippedImageName {
            try? fileManager.removeItem(at: clippedPanelsDirectory.appendingPathComponent(fileName))
        }
        annotations.removeAll { $0.id == id }
        saveDatabase()
    }

    func annotations(for bookId: UUID) -> [AnnotationItem] {
        annotations.filter { $0.bookId == bookId }
    }

    // MARK: - Custom Fonts

    func importCustomFont(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let dest = fontsDirectory.appendingPathComponent(url.lastPathComponent)
        try? fileManager.removeItem(at: dest)
        try? fileManager.copyItem(at: url, to: dest)
        loadAndRegisterCustomFonts()
    }

    func loadAndRegisterCustomFonts() {
        guard let urls = try? fileManager.contentsOfDirectory(at: fontsDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        var loaded: [RegisteredCustomFont] = []
        for url in urls where ["ttf", "otf"].contains(url.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if let provider = CGDataProvider(url: url as CFURL),
               let cgFont = CGFont(provider),
               let psName = cgFont.postScriptName as String? {
                let display = (cgFont.fullName as String?) ?? url.deletingPathExtension().lastPathComponent
                loaded.append(
                    RegisteredCustomFont(
                        fileName: url.lastPathComponent,
                        postScriptName: psName,
                        displayName: display
                    )
                )
            }
        }
        customFonts = loaded.sorted { $0.displayName < $1.displayName }
    }

    func deleteCustomFont(_ font: RegisteredCustomFont) {
        let url = fontsDirectory.appendingPathComponent(font.fileName)
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        try? fileManager.removeItem(at: url)
        if preferences.customFontFileName == font.fileName {
            preferences.customFontFileName = nil
            preferences.novelFontFamily = .system
            saveDatabase()
        }
        loadAndRegisterCustomFonts()
    }

    func activeUIFont(size: CGFloat) -> UIFont {
        if preferences.novelFontFamily == .custom,
           let customFile = preferences.customFontFileName,
           let reg = customFonts.first(where: { $0.fileName == customFile }),
           let font = UIFont(name: reg.postScriptName, size: size) {
            return font
        }
        if let name = preferences.novelFontFamily.uiFontName,
           let font = UIFont(name: name, size: size) {
            return font
        }
        return UIFont.systemFont(ofSize: size)
    }

    // MARK: - Export, Backup & Cache

    func markdownForBook(_ bookId: UUID, items overrideItems: [AnnotationItem]? = nil) -> String {
        let book = books.first(where: { $0.id == bookId })
        let bookTitle = book?.title ?? "未知书目"
        let list = overrideItems ?? annotations(for: bookId)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var md = "# 《\(bookTitle)》阅读笔记\n\n"
        var meta: [String] = []
        if let author = book?.author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.append("作者：\(author)")
        }
        meta.append("共 \(list.count) 条")
        meta.append("导出于 \(formatter.string(from: Date()))")
        md += "> \(meta.joined(separator: " · "))\n\n"

        let comicClips = list.filter { $0.kind.isComicClip }
        let nonComicItems = list.filter { !$0.kind.isComicClip }

        if !nonComicItems.isEmpty {
            let groupedByChapter = Dictionary(grouping: nonComicItems, by: { $0.chapterIndex ?? Int.max })
            for chapterIdx in groupedByChapter.keys.sorted() {
                let chapterItems = (groupedByChapter[chapterIdx] ?? []).sorted {
                    let locA = $0.rangeLocation ?? $0.pageIndex ?? 0
                    let locB = $1.rangeLocation ?? $1.pageIndex ?? 0
                    if locA != locB { return locA < locB }
                    return $0.createdAt < $1.createdAt
                }
                let heading = chapterItems.first(where: { !($0.chapterTitle ?? "").isEmpty })?.chapterTitle
                    ?? (chapterIdx == Int.max ? "未分章位置" : "第 \(chapterIdx + 1) 章")
                md += "## \(heading)\n\n"

                for item in chapterItems {
                    let cleanQuote = item.quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    if item.kind == .bookmark {
                        if cleanQuote.isEmpty {
                            md += "- **书签**（\(item.locationSummary)）\n"
                        } else {
                            md += "- **书签**：\(cleanQuote)\n"
                        }
                        if !cleanNote.isEmpty {
                            md += "  - 短评：\(cleanNote)\n"
                        }
                        md += "\n"
                    } else {
                        if !cleanQuote.isEmpty {
                            md += "> \(cleanQuote.replacingOccurrences(of: "\n", with: "\n> "))\n\n"
                        }
                        if !cleanNote.isEmpty {
                            md += "- **\(item.color.title)** · \(cleanNote)\n\n"
                        } else {
                            md += "- **\(item.color.title)**\n\n"
                        }
                    }
                }
            }
        }

        if !comicClips.isEmpty {
            if !nonComicItems.isEmpty {
                md += "## 漫画截格收藏\n\n"
            }
            let sortedClips = comicClips.sorted {
                let pA = $0.pageIndex ?? 0
                let pB = $1.pageIndex ?? 0
                if pA != pB { return pA < pB }
                return $0.createdAt < $1.createdAt
            }
            for item in sortedClips {
                let cleanNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                let pageLabel = item.locationSummary
                if cleanNote.isEmpty {
                    md += "- **\(item.kind.title)** · \(pageLabel)\n"
                } else {
                    md += "- **\(item.kind.title)** · \(pageLabel)：\(cleanNote)\n"
                }
            }
            md += "\n"
        }

        return md
    }

    func exportBookMarkdownFile(_ bookId: UUID, items overrideItems: [AnnotationItem]? = nil) -> URL? {
        let md = markdownForBook(bookId, items: overrideItems)
        let rawTitle = books.first(where: { $0.id == bookId })?.title ?? "YueXia-Notes"
        let safeTitle = rawTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = "\(safeTitle.isEmpty ? "YueXia-Notes" : safeTitle)-笔记.md"
        let outURL = exportsDirectory.appendingPathComponent(fileName)
        do {
            try Data(md.utf8).write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    func exportNotesMarkdown(filteredBy: [AnnotationItem]? = nil) -> URL? {
        let items = filteredBy ?? annotations
        let grouped = Dictionary(grouping: items, by: { $0.bookId })
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var md = "# 阅匣 (YueXia) 阅读笔记导出\n\n"
        md += "> 导出时间：\(formatter.string(from: Date())) · 共 \(items.count) 条笔记\n\n---\n\n"

        for (_, list) in grouped.sorted(by: { ($0.value.first?.updatedAt ?? .distantPast) > ($1.value.first?.updatedAt ?? .distantPast) }) {
            if let bookId = list.first?.bookId {
                md += markdownForBook(bookId, items: list)
                md += "---\n\n"
            }
        }

        let fileName = "YueXia-Notes-\(Int(Date().timeIntervalSince1970)).md"
        let outURL = exportsDirectory.appendingPathComponent(fileName)
        try? Data(md.utf8).write(to: outURL, options: .atomic)
        return outURL
    }

    func exportFullBackupJSON() -> URL? {
        let fileName = "YueXia-Backup-\(Int(Date().timeIntervalSince1970)).json"
        let outURL = exportsDirectory.appendingPathComponent(fileName)
        let db = LibraryDatabase(
            books: books,
            series: series,
            annotations: annotations,
            tags: tags,
            preferences: preferences
        )
        guard let data = try? encoder.encode(db) else { return nil }
        try? data.write(to: outURL, options: .atomic)
        return outURL
    }

    func restoreBackupJSON(from url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: url),
              let restored = try? decoder.decode(LibraryDatabase.self, from: data) else {
            return false
        }

        // Merge annotations, tags, preferences, and matching books cleanly
        for tag in restored.tags { registerTagIfNeeded(tag) }
        for ann in restored.annotations {
            if !annotations.contains(where: { $0.id == ann.id }) {
                annotations.append(ann)
            }
        }
        for restoredBook in restored.books {
            if let idx = books.firstIndex(where: { $0.id == restoredBook.id }) {
                books[idx].tags = restoredBook.tags
                books[idx].note = restoredBook.note
                books[idx].progress = max(books[idx].progress, restoredBook.progress)
            }
        }
        preferences = restored.preferences
        saveDatabase()
        return true
    }

    func calculateCacheSizeBytes() -> Int64 {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var total: Int64 = 0
        for dir in [caches, exportsDirectory] {
            if let enumerator = fileManager.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let url as URL in enumerator {
                    if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                       let size = values.fileSize {
                        total += Int64(size)
                    }
                }
            }
        }
        return total
    }

    func clearCache() {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        if let items = try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
            for item in items { try? fileManager.removeItem(at: item) }
        }
        if let exports = try? fileManager.contentsOfDirectory(at: exportsDirectory, includingPropertiesForKeys: nil) {
            for item in exports { try? fileManager.removeItem(at: item) }
        }
    }
}
