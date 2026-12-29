import Foundation
import UIKit
import Observation

enum BookStorageCategory: String, CaseIterable {
    case novel = "小说"
    case comic = "漫画"

    func rootURL(in documents: URL) -> URL {
        documents.appendingPathComponent(rawValue, isDirectory: true)
    }

    func filesURL(in documents: URL) -> URL {
        rootURL(in: documents).appendingPathComponent("Files", isDirectory: true)
    }

    func chaptersURL(in documents: URL) -> URL {
        rootURL(in: documents).appendingPathComponent("Chapters", isDirectory: true)
    }

    func coversURL(in documents: URL) -> URL {
        rootURL(in: documents).appendingPathComponent("Covers", isDirectory: true)
    }

    func bookmarksURL(in documents: URL) -> URL {
        rootURL(in: documents).appendingPathComponent("Bookmarks", isDirectory: true)
    }

    func clippedPanelsURL(in documents: URL) -> URL {
        bookmarksURL(in: documents).appendingPathComponent("ClippedPanels", isDirectory: true)
    }

    static func category(for format: BookFormat) -> BookStorageCategory {
        switch format {
        case .txt:
            return .novel
        case .cbz, .zip, .folder:
            return .comic
        }
    }

    static func category(for book: BookItem) -> BookStorageCategory {
        category(for: book.format)
    }
}

enum SafeFileNamer {
    static func uniqueDestinationURL(in directory: URL, originalFileName: String) -> URL {
        let cleaned = originalFileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = cleaned.isEmpty ? "未命名" : cleaned
        let base = (safeName as NSString).deletingPathExtension
        let ext = (safeName as NSString).pathExtension

        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(safeName)
        var index = 2
        while fm.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            index += 1
        }
        return candidate
    }
}

struct LibraryDatabase: Codable {
    var books: [BookItem] = []
    var series: [BookSeries] = []
    var annotations: [AnnotationItem] = []
    var preferences: ReaderPreferences = ReaderPreferences()
}

struct StorageUsageBreakdown: Sendable {
    var novelBytes: Int64 = 0
    var comicBytes: Int64 = 0
    var cacheBytes: Int64 = 0

    var totalBooksBytes: Int64 { novelBytes + comicBytes }
    var totalBytes: Int64 { totalBooksBytes + cacheBytes }
}

@MainActor
@Observable
final class LibraryStore {
    var libraryUnavailable = false
    var storageError: String?
    var hasUnsavedChanges = false
    @ObservationIgnored private let storageRoot: URL?
    var books: [BookItem] = []
    var series: [BookSeries] = []
    var annotations: [AnnotationItem] = []
    var preferences: ReaderPreferences = ReaderPreferences()

    var isCompressingComics: Bool = false
    var compressionCompletedCount: Int = 0
    var compressionTotalCount: Int = 0
    var compressionSavedBytes: Int64 = 0
    var compressionFinishedBanner: String? = nil
    var activeReadingBookID: UUID? = nil
    var currentCompressingBookTitle: String? = nil

    @ObservationIgnored let coverImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored let clippedPanelImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 100
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    @ObservationIgnored let persistenceQueue = DispatchQueue(label: "com.yuexia.library.persistence", qos: .utility)
    @ObservationIgnored nonisolated(unsafe) var debouncedSaveTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var lifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated(unsafe) var compressionQueueTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) var bannerDismissTask: Task<Void, Never>?
    @ObservationIgnored var pendingCompressionIDs: [UUID] = []
    @ObservationIgnored var compressionSettings: [UUID: (mode: ComicCompressionMode, path: String)] = [:]
    @ObservationIgnored var currentBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    var compressingBookIds: Set<UUID> = []

    let fileManager = FileManager.default
    let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()
    let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    // MARK: - Directory Structure

    var documentsDirectory: URL {
        storageRoot ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var databaseURL: URL {
        documentsDirectory.appendingPathComponent("database.json")
    }

    var databaseBackupURL: URL {
        databaseURL.appendingPathExtension("bak")
    }

    var clippedPanelsDirectory: URL {
        BookStorageCategory.comic.clippedPanelsURL(in: documentsDirectory)
    }

    var allBookFilesDirectories: [URL] {
        BookStorageCategory.allCases.map { $0.filesURL(in: documentsDirectory) }
    }

    func openLibrary() {
        ensureDirectoriesExist()
        loadDatabase()
        guard !libraryUnavailable, storageRoot == nil else { return }
        migrateCategoryStorageIfNeeded()
        guard !libraryUnavailable else { return }
        migrateLegacyFilenameMetadataIfNeeded()
        guard !libraryUnavailable else { return }
        migrateBookFilenameFormatIfNeeded()
    }

    init(storageRoot: URL? = nil) {
        self.storageRoot = storageRoot
        openLibrary()

        let flushNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        lifecycleObservers = flushNames.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.flushPendingSave()
                }
            }
        }
        let memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.coverImageCache.removeAllObjects()
                self?.clippedPanelImageCache.removeAllObjects()
            }
        }
        lifecycleObservers.append(memoryObserver)
    }

    deinit {
        debouncedSaveTask?.cancel()
        compressionQueueTask?.cancel()
        bannerDismissTask?.cancel()
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func ensureDirectoriesExist() {
        let dirs: [URL] = [
            BookStorageCategory.novel.rootURL(in: documentsDirectory),
            BookStorageCategory.novel.filesURL(in: documentsDirectory),
            BookStorageCategory.novel.chaptersURL(in: documentsDirectory),
            BookStorageCategory.novel.coversURL(in: documentsDirectory),
            BookStorageCategory.novel.bookmarksURL(in: documentsDirectory),

            BookStorageCategory.comic.rootURL(in: documentsDirectory),
            BookStorageCategory.comic.filesURL(in: documentsDirectory),
            BookStorageCategory.comic.coversURL(in: documentsDirectory),
            BookStorageCategory.comic.bookmarksURL(in: documentsDirectory),
            BookStorageCategory.comic.clippedPanelsURL(in: documentsDirectory)
        ]
        for dir in dirs {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func urlInDocuments(relativePath: String) -> URL {
        let components = relativePath.split(separator: "/").map(String.init)
        return components.reduce(documentsDirectory) { partial, component in
            partial.appendingPathComponent(component)
        }
    }

    func relativePathInDocuments(category: BookStorageCategory, subcomponents: [String]) -> String {
        ([category.rawValue] + subcomponents).joined(separator: "/")
    }

    // MARK: - File Path Helpers

    func fileURL(for book: BookItem) -> URL {
        if book.relativePath.contains("/") {
            return urlInDocuments(relativePath: book.relativePath)
        }
        return BookStorageCategory.category(for: book.format)
            .filesURL(in: documentsDirectory)
            .appendingPathComponent(book.relativePath)
    }

    // MARK: - Book & Series CRUD

    func updateBook(_ book: BookItem) {
        guard !libraryUnavailable, let idx = books.firstIndex(where: { $0.id == book.id }) else { return }
        let oldBook = books[idx]
        guard book.relativePath == oldBook.relativePath, book.format == oldBook.format else {
            storageError = "书籍文件已变更，请重新打开后再试。"
            return
        }
        var updatedBook = book

        let shouldRenameFile: Bool
        switch updatedBook.format {
        case .txt:
            shouldRenameFile = oldBook.title != updatedBook.title || oldBook.author != updatedBook.author
        case .cbz, .zip, .folder:
            shouldRenameFile = oldBook.title != updatedBook.title
                || oldBook.author != updatedBook.author
                || oldBook.originalTitle != updatedBook.originalTitle
        }

        let coverChanged = oldBook.coverImageName != updatedBook.coverImageName
        guard shouldRenameFile || coverChanged else {
            books[idx] = updatedBook
            saveDatabase()
            return
        }

        let source = fileURL(for: oldBook)
        var stagedURL: URL?
        if shouldRenameFile {
            let category = BookStorageCategory.category(for: oldBook.format)
            let filesDir = category.filesURL(in: documentsDirectory)
            let name = expectedFormattedFileName(for: updatedBook, currentURL: source)
            do {
                stagedURL = try stageBookRename(from: source, to: name, in: filesDir)
            } catch {
                if coverChanged { removeCoverIfUnreferenced(updatedBook.coverImageName) }
                storageError = "书籍改名失败，已保留原书目信息。请检查文件和可用空间。"
                return
            }
            if let stagedURL {
                updatedBook.relativePath = relativePathInDocuments(
                    category: category, subcomponents: ["Files", stagedURL.lastPathComponent]
                )
            }
        }

        // Keep every file referenced by the on-disk index until its replacement is durable.
        books[idx] = updatedBook
        guard commitDatabase() else {
            books[idx] = oldBook
            if let stagedURL { try? fileManager.removeItem(at: stagedURL) }
            if coverChanged { removeCoverIfUnreferenced(updatedBook.coverImageName) }
            return
        }
        if stagedURL != nil { try? fileManager.removeItem(at: source) }
        if coverChanged { removeCoverIfUnreferenced(oldBook.coverImageName) }
    }

    func markBookOpened(_ bookId: UUID) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].lastOpenedAt = Date()
        scheduleDebouncedSave()
    }

    func updateProgress(
        bookId: UUID,
        progress: Double,
        chapterIndex: Int? = nil,
        charOffset: Int? = nil,
        pageIndex: Int? = nil,
        totalUnits: Int? = nil,
        novelAnchor: NovelAnchor? = nil,
        comicAnchor: ComicAnchor? = nil,
        updateLastReadDate: Bool = true
    ) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let clampedProgress = max(0, min(1, progress))
        var didChange = false
        if chapterIndex != nil && books[idx].novelAnchor != novelAnchor {
            books[idx].novelAnchor = novelAnchor
            didChange = true
        }
        if pageIndex != nil && books[idx].comicAnchor != comicAnchor {
            books[idx].comicAnchor = comicAnchor
            didChange = true
        }
        if books[idx].progress != clampedProgress {
            books[idx].progress = clampedProgress
            didChange = true
        }
        if updateLastReadDate {
            books[idx].lastOpenedAt = Date()
            didChange = true
        }
        if let chapterIndex, books[idx].currentChapterIndex != chapterIndex {
            books[idx].currentChapterIndex = chapterIndex
            didChange = true
        }
        if let charOffset, books[idx].currentCharOffset != charOffset {
            books[idx].currentCharOffset = charOffset
            didChange = true
        }
        if let pageIndex, books[idx].currentPageIndex != pageIndex {
            books[idx].currentPageIndex = pageIndex
            didChange = true
        }
        if let totalUnits, books[idx].totalUnits != totalUnits {
            books[idx].totalUnits = totalUnits
            didChange = true
        }
        if didChange {
            scheduleDebouncedSave()
        }
    }

    private func removeBookFiles(_ book: BookItem, removedClips: [String]) {
        for fileName in removedClips {
            clippedPanelImageCache.removeObject(forKey: fileName as NSString)
            if let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
        }
        try? fileManager.removeItem(at: fileURL(for: book))
        ComicImageEngine.invalidateSizeIndex(for: book.id)
        removeCoverIfUnreferenced(book.coverImageName)

        if let chapterRel = book.chaptersRelativePath, !chapterRel.isEmpty {
            try? fileManager.removeItem(at: urlInDocuments(relativePath: chapterRel))
        }
        let legacyChapterURL = BookStorageCategory.novel.chaptersURL(in: documentsDirectory).appendingPathComponent("\(book.id.uuidString).json")
        try? fileManager.removeItem(at: legacyChapterURL)
    }

    @discardableResult
    func deleteBooks(_ targets: [BookItem]) -> Bool {
        let requested = Set(targets.map(\.id))
        let live = books.filter { requested.contains($0.id) }
        guard !live.isEmpty, !libraryUnavailable else { return false }
        let previous = (books, annotations, series)
        for book in live {
            books.removeAll { $0.id == book.id }
            annotations.removeAll { $0.bookId == book.id }
            for sIdx in series.indices {
                series[sIdx].bookIds.removeAll { $0 == book.id }
                if let cover = book.coverImageName, series[sIdx].coverImageName == cover {
                    series[sIdx].coverImageName = nil
                }
            }
        }
        guard commitDatabase() else {
            (books, annotations, series) = previous
            return false
        }
        for book in live {
            let clips = previous.1.filter { $0.bookId == book.id }.compactMap(\.clippedImageName)
            removeBookFiles(book, removedClips: clips)
        }
        return true
    }

    func deleteBook(_ book: BookItem) {
        deleteBooks([book])
    }

    func togglePin(book: BookItem) {
        guard let idx = books.firstIndex(where: { $0.id == book.id }) else { return }
        books[idx].isPinned.toggle()
        saveDatabase()
    }

    func createSeries(title: String, initialBookIds: [UUID] = []) -> BookSeries {
        let newSeries = BookSeries(
            title: title,
            coverImageName: initialBookIds.first.flatMap { id in books.first(where: { $0.id == id })?.coverImageName },
            bookIds: initialBookIds
        )
        series.insert(newSeries, at: 0)
        for (order, bId) in initialBookIds.enumerated() {
            if let idx = books.firstIndex(where: { $0.id == bId }) {
                if let oldSeriesId = books[idx].seriesId,
                   let oldIdx = series.firstIndex(where: { $0.id == oldSeriesId && $0.id != newSeries.id }) {
                    series[oldIdx].bookIds.removeAll { $0 == bId }
                }
                books[idx].seriesId = newSeries.id
                books[idx].seriesOrder = order
            }
        }
        saveDatabase()
        return newSeries
    }

    @discardableResult
    func createSeries(title: String, bookIDs: [UUID]) -> BookSeries {
        createSeries(title: title, initialBookIds: bookIDs)
    }

    private func assignBookWithoutSaving(_ bookId: UUID, toSeries seriesId: UUID?) -> Bool {
        guard let bIdx = books.firstIndex(where: { $0.id == bookId }) else { return false }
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
        return true
    }

    func assignBooks(_ bookIds: [UUID], toSeries seriesId: UUID?) {
        guard !bookIds.isEmpty else { return }
        var didMutate = false
        for bookId in bookIds {
            if assignBookWithoutSaving(bookId, toSeries: seriesId) {
                didMutate = true
            }
        }
        if didMutate {
            saveDatabase()
        }
    }

    func assignBook(_ bookId: UUID, toSeries seriesId: UUID?) {
        assignBooks([bookId], toSeries: seriesId)
    }

    func assignSeriesIfNeeded(book: inout BookItem, seriesTitle: String?) {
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
        if !item.bookIds.isEmpty {
            let lookup = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
            let ordered = item.bookIds.compactMap { lookup[$0] }
            if !ordered.isEmpty { return ordered }
        }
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
            if !members.isEmpty && !self.deleteBooks(members) { return }
        } else {
            for idx in books.indices where books[idx].seriesId == item.id {
                books[idx].seriesId = nil
            }
        }
        series.removeAll { $0.id == item.id }
        saveDatabase()
    }
}