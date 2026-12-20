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

    func bookmarksNotesURL(in documents: URL) -> URL {
        bookmarksURL(in: documents).appendingPathComponent("bookmarks_notes.json")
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

struct CategoryBookmarksExport: Codable {
    struct Entry: Codable {
        var bookTitle: String
        var bookRelativePath: String
        var annotation: AnnotationItem
    }

    var category: String
    var updatedAt: Date
    var count: Int
    var items: [Entry]
}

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
    var books: [BookItem] = []
    var series: [BookSeries] = []
    var annotations: [AnnotationItem] = []
    var tags: [String] = []
    var preferences: ReaderPreferences = ReaderPreferences()
    var customFonts: [RegisteredCustomFont] = []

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
    @ObservationIgnored var activeCompressionMode: ComicCompressionMode = .heic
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
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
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

    var customFontsDirectory: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fonts", isDirectory: true)
    }

    var tempExportsDirectory: URL {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exports", isDirectory: true)
    }

    func customFontURL(for fileName: String) -> URL {
        customFontsDirectory.appendingPathComponent(fileName)
    }

    init() {
        ensureDirectoriesExist()
        migrateDatabaseToRootIfNeeded()
        loadDatabase()
        migrateCategoryStorageIfNeeded()
        migrateLegacyFilenameMetadataIfNeeded()
        loadAndRegisterCustomFonts()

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
        var dirs: [URL] = [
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
        dirs.append(customFontsDirectory)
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
        guard let idx = books.firstIndex(where: { $0.id == book.id }) else { return }
        let oldBook = books[idx]
        var updatedBook = book

        if updatedBook.format == .txt &&
            (oldBook.title != updatedBook.title || oldBook.author != updatedBook.author) {
            let currentURL = fileURL(for: updatedBook)
            if fileManager.fileExists(atPath: currentURL.path) {
                let filesDir = BookStorageCategory.novel.filesURL(in: documentsDirectory)
                try? fileManager.createDirectory(at: filesDir, withIntermediateDirectories: true)
                let currentExt = currentURL.pathExtension.lowercased()
                let fileExt = currentExt.isEmpty ? updatedBook.format.rawValue : currentExt
                let targetFileName = formattedNovelFileName(
                    title: updatedBook.title,
                    author: updatedBook.author,
                    fileExtension: fileExt
                )
                if let renamedURL = renameNovelFile(from: currentURL, toDesiredFileName: targetFileName, in: filesDir) {
                    updatedBook.relativePath = relativePathInDocuments(
                        category: .novel,
                        subcomponents: ["Files", renamedURL.lastPathComponent]
                    )
                }
            }
        }

        let oldCover = oldBook.coverImageName
        books[idx] = updatedBook
        if oldCover != updatedBook.coverImageName {
            removeCoverIfUnreferenced(oldCover)
        }
        for tag in updatedBook.tags {
            registerTagIfNeeded(tag)
        }
        saveDatabase()
        syncBookmarksNotesJSON(for: [BookStorageCategory.category(for: updatedBook.format)])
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
        updateLastReadDate: Bool = true
    ) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let clampedProgress = max(0, min(1, progress))
        var didChange = false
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

    private func removeBookWithoutPersisting(_ book: BookItem) -> Set<BookStorageCategory> {
        let category = BookStorageCategory.category(for: book.format)
        let removedClips = annotations.filter { $0.bookId == book.id }.compactMap(\.clippedImageName)
        for fileName in removedClips {
            clippedPanelImageCache.removeObject(forKey: fileName as NSString)
            if let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
        }
        books.removeAll { $0.id == book.id }
        annotations.removeAll { $0.bookId == book.id }
        for sIdx in series.indices {
            series[sIdx].bookIds.removeAll { $0 == book.id }
            if let cover = book.coverImageName, series[sIdx].coverImageName == cover {
                series[sIdx].coverImageName = nil
            }
        }

        try? fileManager.removeItem(at: fileURL(for: book))
        removeCoverIfUnreferenced(book.coverImageName)

        if let chapterRel = book.chaptersRelativePath, !chapterRel.isEmpty {
            try? fileManager.removeItem(at: urlInDocuments(relativePath: chapterRel))
        }
        let legacyChapterURL = BookStorageCategory.novel.chaptersURL(in: documentsDirectory).appendingPathComponent("\(book.id.uuidString).json")
        try? fileManager.removeItem(at: legacyChapterURL)

        var syncTargets: Set<BookStorageCategory> = [category]
        if !removedClips.isEmpty && category != .comic {
            syncTargets.insert(.comic)
        }
        return syncTargets
    }

    func deleteBooks(_ targets: [BookItem]) {
        guard !targets.isEmpty else { return }
        var syncTargets: Set<BookStorageCategory> = []
        for book in targets {
            syncTargets.formUnion(removeBookWithoutPersisting(book))
        }
        saveDatabase()
        syncBookmarksNotesJSON(for: Array(syncTargets))
    }

    func deleteBook(_ book: BookItem) {
        deleteBooks([book])
    }

    func togglePin(book: BookItem) {
        guard let idx = books.firstIndex(where: { $0.id == book.id }) else { return }
        books[idx].isPinned.toggle()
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
                if let oldSeriesId = books[idx].seriesId,
                   let oldIdx = series.firstIndex(where: { $0.id == oldSeriesId && $0.id != newSeries.id }) {
                    series[oldIdx].bookIds.removeAll { $0 == bId }
                }
                books[idx].seriesId = newSeries.id
                books[idx].seriesOrder = order
            }
        }
        tags.forEach { registerTagIfNeeded($0) }
        saveDatabase()
        return newSeries
    }

    @discardableResult
    func createSeries(title: String, bookIDs: [UUID]) -> BookSeries {
        createSeries(title: title, initialBookIds: bookIDs, tags: [])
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
        var syncTargets: Set<BookStorageCategory> = []
        if deleteBooks {
            for b in members {
                syncTargets.formUnion(removeBookWithoutPersisting(b))
            }
        } else {
            for idx in books.indices where books[idx].seriesId == item.id {
                books[idx].seriesId = nil
            }
        }
        series.removeAll { $0.id == item.id }
        saveDatabase()
        if !syncTargets.isEmpty {
            syncBookmarksNotesJSON(for: Array(syncTargets))
        }
    }
}