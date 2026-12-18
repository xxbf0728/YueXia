import Foundation
import UIKit
import PDFKit
import CoreText
import Observation

enum BookStorageCategory: String, CaseIterable {
    case novel = "小说"
    case comic = "漫画"
    case pdf = "PDF"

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
        case .txt, .epub:
            return .novel
        case .cbz, .zip, .folder:
            return .comic
        case .pdf:
            return .pdf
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
    var pdfBytes: Int64 = 0
    var cacheBytes: Int64 = 0

    var totalBooksBytes: Int64 { novelBytes + comicBytes + pdfBytes }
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

    @ObservationIgnored private let coverImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored private let clippedPanelImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 100
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()
    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    @ObservationIgnored nonisolated(unsafe) private var debouncedSaveTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var lifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated(unsafe) private var compressionQueueTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var bannerDismissTask: Task<Void, Never>?
    @ObservationIgnored private var pendingCompressionIDs: [UUID] = []
    @ObservationIgnored private var activeCompressionMode: ComicCompressionMode = .heic
    @ObservationIgnored private var currentBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var compressingBookIds: Set<UUID> = []

    private static let filenameMetadataMigrationKey = "yuexia_filename_metadata_migrated_v1"
    private static let categoryStorageMigrationKey = "yuexia_category_storage_migrated_v2"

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

    var documentsDirectory: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var databaseURL: URL {
        documentsDirectory.appendingPathComponent("database.json")
    }

    var clippedPanelsDirectory: URL {
        BookStorageCategory.comic.clippedPanelsURL(in: documentsDirectory)
    }

    var allBookFilesDirectories: [URL] {
        BookStorageCategory.allCases.map { $0.filesURL(in: documentsDirectory) }
    }

    private var customFontsDirectory: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fonts", isDirectory: true)
    }

    private var tempExportsDirectory: URL {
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
            BookStorageCategory.comic.clippedPanelsURL(in: documentsDirectory),

            BookStorageCategory.pdf.rootURL(in: documentsDirectory),
            BookStorageCategory.pdf.filesURL(in: documentsDirectory),
            BookStorageCategory.pdf.coversURL(in: documentsDirectory),
            BookStorageCategory.pdf.bookmarksURL(in: documentsDirectory)
        ]
        dirs.append(customFontsDirectory)
        for dir in dirs {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func urlInDocuments(relativePath: String) -> URL {
        let components = relativePath.split(separator: "/").map(String.init)
        return components.reduce(documentsDirectory) { partial, component in
            partial.appendingPathComponent(component)
        }
    }

    private func relativePathInDocuments(category: BookStorageCategory, subcomponents: [String]) -> String {
        ([category.rawValue] + subcomponents).joined(separator: "/")
    }

    // MARK: - Persistence & Migration

    private func migrateDatabaseToRootIfNeeded() {
        let legacyLibraryDir = documentsDirectory.appendingPathComponent("Library", isDirectory: true)
        let legacyDatabaseURL = legacyLibraryDir.appendingPathComponent("database.json")
        guard !fileManager.fileExists(atPath: databaseURL.path),
              fileManager.fileExists(atPath: legacyDatabaseURL.path) else {
            return
        }
        do {
            try fileManager.moveItem(at: legacyDatabaseURL, to: databaseURL)
        } catch {
            if let data = try? Data(contentsOf: legacyDatabaseURL) {
                try? data.write(to: databaseURL, options: .atomic)
                try? fileManager.removeItem(at: legacyDatabaseURL)
            }
        }
    }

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

    private func moveOrCopyReplacing(from src: URL, to dst: URL) -> Bool {
        guard fileManager.fileExists(atPath: src.path) else { return false }
        if src.standardizedFileURL == dst.standardizedFileURL { return true }
        try? fileManager.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fileManager.moveItem(at: src, to: dst)
            return true
        } catch {
            do {
                try fileManager.copyItem(at: src, to: dst)
                try? fileManager.removeItem(at: src)
                return true
            } catch {
                return false
            }
        }
    }

    private func restoredOriginalFileName(for book: BookItem, currentURL: URL) -> String {
        let stem = currentURL.deletingPathExtension().lastPathComponent
        let currentExt = currentURL.pathExtension
        guard UUID(uuidString: stem) != nil else {
            return currentURL.lastPathComponent
        }

        let rawTitle = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackOrig = book.originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosenTitle = !rawTitle.isEmpty ? rawTitle : (!fallbackOrig.isEmpty ? fallbackOrig : "未命名")

        if book.format == .folder {
            return chosenTitle
        }

        let targetExt = currentExt.isEmpty ? book.format.rawValue : currentExt
        if chosenTitle.lowercased().hasSuffix(".\(targetExt.lowercased())") {
            return chosenTitle
        }
        return "\(chosenTitle).\(targetExt)"
    }

    private func migrateCategoryStorageIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.categoryStorageMigrationKey) else { return }

        let legacyLibraryDir = documentsDirectory.appendingPathComponent("Library", isDirectory: true)
        let legacyFilesDir = legacyLibraryDir.appendingPathComponent("Files", isDirectory: true)
        let legacyChaptersDir = legacyLibraryDir.appendingPathComponent("Chapters", isDirectory: true)
        let legacyCoversDir = legacyLibraryDir.appendingPathComponent("Covers", isDirectory: true)
        let legacyLibraryFontsDir = legacyLibraryDir.appendingPathComponent("Fonts", isDirectory: true)
        let legacyLibraryClipsDir = legacyLibraryDir.appendingPathComponent("ClippedPanels", isDirectory: true)
        let legacyRootClipsDir = documentsDirectory.appendingPathComponent("ClippedPanels", isDirectory: true)
        let legacyRootFontsDir = documentsDirectory.appendingPathComponent("Fonts", isDirectory: true)
        let legacyRootExportsDir = documentsDirectory.appendingPathComponent("Exports", isDirectory: true)

        // Move custom fonts out of Documents into Application Support/Fonts
        try? fileManager.createDirectory(at: customFontsDirectory, withIntermediateDirectories: true)
        for fontDir in [legacyLibraryFontsDir, legacyRootFontsDir] {
            if let urls = try? fileManager.contentsOfDirectory(at: fontDir, includingPropertiesForKeys: nil) {
                for url in urls where ["ttf", "otf"].contains(url.pathExtension.lowercased()) {
                    let dest = customFontsDirectory.appendingPathComponent(url.lastPathComponent)
                    if !fileManager.fileExists(atPath: dest.path) {
                        _ = moveOrCopyReplacing(from: url, to: dest)
                    }
                }
            }
        }

        var coverPathMap: [String: String] = [:]

        for i in books.indices {
            let category = BookStorageCategory.category(for: books[i].format)
            let targetFilesDir = category.filesURL(in: documentsDirectory)
            let targetCoversDir = category.coversURL(in: documentsDirectory)
            let targetChaptersDir = category.chaptersURL(in: documentsDirectory)

            // 1. Book file / folder
            let rel = books[i].relativePath
            let candidateFileSources: [URL] = rel.contains("/")
                ? [urlInDocuments(relativePath: rel)]
                : [
                    legacyFilesDir.appendingPathComponent(rel),
                    targetFilesDir.appendingPathComponent(rel)
                ]

            var currentStem = (books[i].title.trimmingCharacters(in: .whitespacesAndNewlines))
            if currentStem.isEmpty { currentStem = books[i].id.uuidString }

            if let sourceURL = candidateFileSources.first(where: { fileManager.fileExists(atPath: $0.path) }) {
                let alreadyInTarget = sourceURL.deletingLastPathComponent().standardizedFileURL == targetFilesDir.standardizedFileURL
                if alreadyInTarget {
                    let expectedRel = relativePathInDocuments(category: category, subcomponents: ["Files", sourceURL.lastPathComponent])
                    books[i].relativePath = expectedRel
                    currentStem = books[i].format == .folder
                        ? sourceURL.lastPathComponent
                        : sourceURL.deletingPathExtension().lastPathComponent
                } else {
                    let desiredName = restoredOriginalFileName(for: books[i], currentURL: sourceURL)
                    let destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: desiredName)
                    if moveOrCopyReplacing(from: sourceURL, to: destURL) {
                        books[i].relativePath = relativePathInDocuments(category: category, subcomponents: ["Files", destURL.lastPathComponent])
                        currentStem = books[i].format == .folder
                            ? destURL.lastPathComponent
                            : destURL.deletingPathExtension().lastPathComponent
                    }
                }
            }

            // 2. Chapters cache (novel only)
            if category == .novel {
                let legacyChapterFile = legacyChaptersDir.appendingPathComponent("\(books[i].id.uuidString).json")
                let existingChapterURL: URL? = {
                    if let existingRel = books[i].chaptersRelativePath, !existingRel.isEmpty {
                        let u = urlInDocuments(relativePath: existingRel)
                        if fileManager.fileExists(atPath: u.path) { return u }
                    }
                    if fileManager.fileExists(atPath: legacyChapterFile.path) {
                        return legacyChapterFile
                    }
                    return nil
                }()

                if let srcChapter = existingChapterURL {
                    let alreadyInTarget = srcChapter.deletingLastPathComponent().standardizedFileURL == targetChaptersDir.standardizedFileURL
                    if alreadyInTarget {
                        books[i].chaptersRelativePath = relativePathInDocuments(category: .novel, subcomponents: ["Chapters", srcChapter.lastPathComponent])
                    } else {
                        let destChapter = SafeFileNamer.uniqueDestinationURL(in: targetChaptersDir, originalFileName: "\(currentStem).json")
                        if moveOrCopyReplacing(from: srcChapter, to: destChapter) {
                            books[i].chaptersRelativePath = relativePathInDocuments(category: .novel, subcomponents: ["Chapters", destChapter.lastPathComponent])
                        }
                    }
                }
            }

            // 3. Cover image
            if let oldCover = books[i].coverImageName, !oldCover.isEmpty {
                let coverCandidates: [URL] = oldCover.contains("/")
                    ? [urlInDocuments(relativePath: oldCover)]
                    : [
                        legacyCoversDir.appendingPathComponent(oldCover),
                        targetCoversDir.appendingPathComponent(oldCover)
                    ]

                if let srcCover = coverCandidates.first(where: { fileManager.fileExists(atPath: $0.path) }) {
                    let alreadyInTarget = srcCover.deletingLastPathComponent().standardizedFileURL == targetCoversDir.standardizedFileURL
                    if alreadyInTarget {
                        let newRel = relativePathInDocuments(category: category, subcomponents: ["Covers", srcCover.lastPathComponent])
                        coverPathMap[oldCover] = newRel
                        books[i].coverImageName = newRel
                    } else {
                        let ext = srcCover.pathExtension.isEmpty ? "jpg" : srcCover.pathExtension
                        let destCover = SafeFileNamer.uniqueDestinationURL(in: targetCoversDir, originalFileName: "\(currentStem)_cover.\(ext)")
                        if moveOrCopyReplacing(from: srcCover, to: destCover) {
                            let newRel = relativePathInDocuments(category: category, subcomponents: ["Covers", destCover.lastPathComponent])
                            coverPathMap[oldCover] = newRel
                            books[i].coverImageName = newRel
                        }
                    }
                }
            }
        }

        // Update series covers
        for sIdx in series.indices {
            guard let oldCover = series[sIdx].coverImageName, !oldCover.isEmpty else { continue }
            if let mapped = coverPathMap[oldCover] {
                series[sIdx].coverImageName = mapped
                continue
            }
            if !oldCover.contains("/") {
                let legacySrc = legacyCoversDir.appendingPathComponent(oldCover)
                if fileManager.fileExists(atPath: legacySrc.path) {
                    let firstBookCategory = series[sIdx].bookIds
                        .compactMap { id in books.first(where: { $0.id == id }) }
                        .first
                        .map { BookStorageCategory.category(for: $0.format) } ?? .novel
                    let targetCoversDir = firstBookCategory.coversURL(in: documentsDirectory)
                    let ext = legacySrc.pathExtension.isEmpty ? "jpg" : legacySrc.pathExtension
                    let destCover = SafeFileNamer.uniqueDestinationURL(in: targetCoversDir, originalFileName: "\(series[sIdx].title)_cover.\(ext)")
                    if moveOrCopyReplacing(from: legacySrc, to: destCover) {
                        series[sIdx].coverImageName = relativePathInDocuments(category: firstBookCategory, subcomponents: ["Covers", destCover.lastPathComponent])
                    }
                }
            }
        }

        // Migrate ClippedPanels
        let bookById = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let targetClipsDir = clippedPanelsDirectory
        for i in annotations.indices {
            guard let oldClip = annotations[i].clippedImageName, !oldClip.isEmpty else { continue }
            let clipCandidates: [URL] = oldClip.contains("/")
                ? [urlInDocuments(relativePath: oldClip)]
                : [
                    legacyRootClipsDir.appendingPathComponent(oldClip),
                    legacyLibraryClipsDir.appendingPathComponent(oldClip),
                    targetClipsDir.appendingPathComponent(oldClip)
                ]

            if let srcClip = clipCandidates.first(where: { fileManager.fileExists(atPath: $0.path) }) {
                let alreadyInTarget = srcClip.deletingLastPathComponent().standardizedFileURL == targetClipsDir.standardizedFileURL
                if alreadyInTarget {
                    annotations[i].clippedImageName = relativePathInDocuments(category: .comic, subcomponents: ["Bookmarks", "ClippedPanels", srcClip.lastPathComponent])
                } else {
                    let ext = srcClip.pathExtension.isEmpty ? "jpg" : srcClip.pathExtension
                    let desiredClipName: String
                    if let book = bookById[annotations[i].bookId] {
                        desiredClipName = "\(book.title)_P\((annotations[i].pageIndex ?? 0) + 1).\(ext)"
                    } else {
                        desiredClipName = srcClip.lastPathComponent
                    }
                    let destClip = SafeFileNamer.uniqueDestinationURL(in: targetClipsDir, originalFileName: desiredClipName)
                    if moveOrCopyReplacing(from: srcClip, to: destClip) {
                        annotations[i].clippedImageName = relativePathInDocuments(category: .comic, subcomponents: ["Bookmarks", "ClippedPanels", destClip.lastPathComponent])
                    }
                }
            }
        }

        saveDatabase()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)

        if fileManager.fileExists(atPath: databaseURL.path) {
            removeDirectoryIfEmpty(legacyLibraryDir)
            removeDirectoryIfEmpty(legacyRootClipsDir)
            removeDirectoryIfEmpty(legacyRootFontsDir)
            removeDirectoryIfEmpty(legacyRootExportsDir)
        }

        UserDefaults.standard.set(true, forKey: Self.categoryStorageMigrationKey)
    }

    @discardableResult
    private func removeDirectoryIfEmpty(_ directoryURL: URL) -> Bool {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return true }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return false
        }
        var allRemoved = true
        for entry in entries {
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if !removeDirectoryIfEmpty(entry) {
                    allRemoved = false
                }
            } else {
                allRemoved = false
            }
        }
        guard allRemoved else { return false }
        let remaining = (try? fileManager.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        guard remaining.isEmpty else { return false }
        try? fileManager.removeItem(at: directoryURL)
        return !fileManager.fileExists(atPath: directoryURL.path)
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
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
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

    func scheduleDebouncedSave(delaySeconds: Double = 0.6) {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.debouncedSaveTask = nil
            self.saveDatabase()
        }
    }

    func flushPendingSave() {
        guard debouncedSaveTask != nil else { return }
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        saveDatabase()
    }

    private func syncBookmarksNotesJSON(for categories: [BookStorageCategory] = BookStorageCategory.allCases) {
        let bookById = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        let uniqueCategories = Array(Set(categories))

        for category in uniqueCategories {
            let dir = category.bookmarksURL(in: documentsDirectory)
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

            let entries: [CategoryBookmarksExport.Entry] = annotations
                .compactMap { ann in
                    guard let book = bookById[ann.bookId],
                          BookStorageCategory.category(for: book.format) == category else {
                        return nil
                    }
                    return CategoryBookmarksExport.Entry(
                        bookTitle: book.title,
                        bookRelativePath: book.relativePath,
                        annotation: ann
                    )
                }
                .sorted { $0.annotation.updatedAt > $1.annotation.updatedAt }

            let payload = CategoryBookmarksExport(
                category: category.rawValue,
                updatedAt: Date(),
                count: entries.count,
                items: entries
            )
            let outURL = category.bookmarksNotesURL(in: documentsDirectory)
            if let data = try? encoder.encode(payload) {
                try? data.write(to: outURL, options: .atomic)
            }
        }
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

    func clippedPanelURL(for fileName: String?) -> URL? {
        guard let fileName, !fileName.isEmpty else { return nil }
        if fileName.contains("/") {
            let url = urlInDocuments(relativePath: fileName)
            return fileManager.fileExists(atPath: url.path) ? url : nil
        }
        let url = clippedPanelsDirectory.appendingPathComponent(fileName)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func clippedPanelImage(for fileName: String?) -> UIImage? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let key = fileName as NSString
        if let cached = clippedPanelImageCache.object(forKey: key) {
            return cached
        }
        guard let url = clippedPanelURL(for: fileName),
              let image = UIImage(contentsOfFile: url.path) else {
            return nil
        }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        clippedPanelImageCache.setObject(image, forKey: key, cost: max(1, cost))
        return image
    }

    @discardableResult
    func saveClippedPanelImage(
        _ image: UIImage,
        annotationId: UUID = UUID(),
        bookTitle: String? = nil,
        pageIndex: Int? = nil
    ) -> String? {
        let clipsDir = clippedPanelsDirectory
        try? fileManager.createDirectory(at: clipsDir, withIntermediateDirectories: true)

        let rawTitle = bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desiredFileName: String
        if !rawTitle.isEmpty, let pageIndex {
            desiredFileName = "\(rawTitle)_P\(pageIndex + 1).jpg"
        } else if !rawTitle.isEmpty {
            desiredFileName = "\(rawTitle)_\(annotationId.uuidString.prefix(8)).jpg"
        } else {
            desiredFileName = "\(annotationId.uuidString).jpg"
        }

        let destURL = SafeFileNamer.uniqueDestinationURL(in: clipsDir, originalFileName: desiredFileName)
        guard let data = image.jpegData(compressionQuality: 0.90) else { return nil }
        do {
            try data.write(to: destURL, options: .atomic)
            return relativePathInDocuments(category: .comic, subcomponents: ["Bookmarks", "ClippedPanels", destURL.lastPathComponent])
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

            let comicFilesDir = BookStorageCategory.comic.filesURL(in: documentsDirectory)
            try? fileManager.createDirectory(at: comicFilesDir, withIntermediateDirectories: true)
            let destFolder = SafeFileNamer.uniqueDestinationURL(in: comicFilesDir, originalFileName: sourceURL.lastPathComponent)
            let folderName = destFolder.lastPathComponent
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

            let coverName = generateCoverForFolder(
                images: ComicImageEngine.collectImageURLs(in: destFolder),
                bookId: bookId,
                preferredBaseName: folderName
            )
            let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: true)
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
            assignSeriesIfNeeded(book: &book, seriesTitle: seriesTitle)
            books.insert(book, at: 0)
            saveDatabase()
            if book.format.isComicArchive && preferences.comicCompressionMode != .off {
                enqueueComicCompression(bookIDs: [book.id])
            }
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

        let category = BookStorageCategory.category(for: format)
        let targetFilesDir = category.filesURL(in: documentsDirectory)
        try? fileManager.createDirectory(at: targetFilesDir, withIntermediateDirectories: true)

        let isNovel = (format == .txt || format == .epub)
        let parsedMeta = FilenameMetadataParser.parse(rawName: sourceURL.lastPathComponent, isComic: format.isComicArchive)
        var title = parsedMeta.title
        var author = parsedMeta.author ?? ""
        let originalTitle = parsedMeta.originalTitle

        let initialFileName = isNovel
            ? formattedNovelFileName(title: title, author: author, fileExtension: ext)
            : sourceURL.lastPathComponent
        var destURL = SafeFileNamer.uniqueDestinationURL(in: targetFilesDir, originalFileName: initialFileName)
        do {
            try fileManager.copyItem(at: sourceURL, to: destURL)
        } catch {
            return nil
        }

        var storedFileName = destURL.lastPathComponent
        var fileStem = destURL.deletingPathExtension().lastPathComponent
        var relativePath = relativePathInDocuments(category: category, subcomponents: ["Files", storedFileName])

        let fileSize = (try? fileManager.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
        var coverName: String?
        var chaptersRelativePath: String?
        var totalUnits = 0
        var txtEncoding: UInt?
        var txtRule = TxtChapterRuleConfig()

        switch format {
        case .txt:
            if let parsed = try? TxtParserService.shared.loadText(from: destURL) {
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
                chaptersRelativePath = saveChapters(chapters, for: bookId, preferredBaseName: fileStem)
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
                let finalFileName = formattedNovelFileName(title: title, author: author, fileExtension: ext)
                if finalFileName != initialFileName,
                   let renamedURL = renameNovelFile(from: destURL, toDesiredFileName: finalFileName, in: targetFilesDir) {
                    destURL = renamedURL
                    storedFileName = destURL.lastPathComponent
                    fileStem = destURL.deletingPathExtension().lastPathComponent
                    relativePath = relativePathInDocuments(category: category, subcomponents: ["Files", storedFileName])
                }
                totalUnits = epubData.chapters.count
                chaptersRelativePath = saveChapters(epubData.chapters, for: bookId, preferredBaseName: fileStem)
                if let rawCover = epubData.coverData, let img = UIImage(data: rawCover) {
                    coverName = saveCoverImage(img, for: bookId, category: category, preferredBaseName: fileStem)
                }
            }
        case .cbz, .zip:
            if let archive = try? ZipArchive(url: destURL) {
                let images = archive.sortedImageEntries()
                totalUnits = images.count
                if let first = images.first,
                   let data = try? archive.readData(for: first),
                   let img = ComicImageEngine.downsample(data: data, maxDimension: 700) {
                    coverName = saveCoverImage(img, for: bookId, category: category, preferredBaseName: fileStem)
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
                    coverName = saveCoverImage(thumb, for: bookId, category: category, preferredBaseName: fileStem)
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
            relativePath: relativePath,
            coverImageName: coverName,
            chaptersRelativePath: chaptersRelativePath,
            fileSize: fileSize,
            totalUnits: totalUnits,
            txtEncodingRaw: txtEncoding,
            txtRuleConfig: format == .txt ? txtRule : nil
        )
        assignSeriesIfNeeded(book: &book, seriesTitle: seriesTitle)
        books.insert(book, at: 0)
        saveDatabase()
        if book.format.isComicArchive && preferences.comicCompressionMode != .off {
            enqueueComicCompression(bookIDs: [book.id])
        }
        return book
    }

    func formattedNovelFileName(title: String, author: String, fileExtension: String) -> String {
        var cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.hasPrefix("《") && cleanTitle.hasSuffix("》") && cleanTitle.count >= 2 {
            cleanTitle = String(cleanTitle.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if cleanTitle.isEmpty {
            cleanTitle = "未命名"
        }

        let cleanAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExt = fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        let baseName = cleanAuthor.isEmpty ? "《\(cleanTitle)》" : "《\(cleanTitle)》by\(cleanAuthor)"
        let rawName = cleanExt.isEmpty ? baseName : "\(baseName).\(cleanExt)"
        return rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    private func renameNovelFile(from currentURL: URL, toDesiredFileName desiredFileName: String, in directory: URL) -> URL? {
        let currentName = currentURL.lastPathComponent
        let isSameDir = currentURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL

        if isSameDir && currentName == desiredFileName {
            return nil
        }

        if isSameDir && currentName.caseInsensitiveCompare(desiredFileName) == .orderedSame {
            let tempURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
            do {
                try fileManager.moveItem(at: currentURL, to: tempURL)
                let exactDestURL = directory.appendingPathComponent(desiredFileName)
                do {
                    try fileManager.moveItem(at: tempURL, to: exactDestURL)
                    return exactDestURL
                } catch {
                    try? fileManager.moveItem(at: tempURL, to: currentURL)
                    return nil
                }
            } catch {
                return nil
            }
        }

        let destURL = SafeFileNamer.uniqueDestinationURL(in: directory, originalFileName: desiredFileName)
        do {
            try fileManager.moveItem(at: currentURL, to: destURL)
            return destURL
        } catch {
            return nil
        }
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

    private func removeCoverIfUnreferenced(_ coverName: String?) {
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
            if let idx = bookIndex {
                books[idx].chaptersRelativePath = relPath
                saveDatabase()
            }
        }

        if let data = try? encoder.encode(chapters) {
            try? data.write(to: destURL, options: .atomic)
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
        if book.format == .epub,
           let epub = try? EpubParserService.shared.parseBook(bookId: book.id, epubURL: sourceURL) {
            saveChapters(epub.chapters, for: book.id, preferredBaseName: stem)
            return epub.chapters
        }
        return []
    }

    // MARK: - Book & Series CRUD

    func updateBook(_ book: BookItem) {
        guard let idx = books.firstIndex(where: { $0.id == book.id }) else { return }
        let oldBook = books[idx]
        var updatedBook = book

        if (updatedBook.format == .txt || updatedBook.format == .epub) &&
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

        let epubCache = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EPUB/\(book.id.uuidString)")
        try? fileManager.removeItem(at: epubCache)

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

    // MARK: - Tags & Annotations

    func registerTagIfNeeded(_ tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !tags.contains(clean) {
            tags.append(clean)
        }
    }

    private func deduplicatedTags(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(list.count)
        for tag in list where seen.insert(tag).inserted {
            result.append(tag)
        }
        return result
    }

    func renameTag(from oldName: String, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, oldName != clean else { return }
        if let idx = tags.firstIndex(of: oldName) {
            tags[idx] = clean
            tags = deduplicatedTags(tags)
        }
        for i in books.indices {
            if let tIdx = books[i].tags.firstIndex(of: oldName) {
                books[i].tags[tIdx] = clean
                books[i].tags = deduplicatedTags(books[i].tags)
            }
        }
        for i in series.indices {
            if let tIdx = series[i].tags.firstIndex(of: oldName) {
                series[i].tags[tIdx] = clean
                series[i].tags = deduplicatedTags(series[i].tags)
            }
        }
        for i in annotations.indices {
            if let tIdx = annotations[i].tags.firstIndex(of: oldName) {
                annotations[i].tags[tIdx] = clean
                annotations[i].tags = deduplicatedTags(annotations[i].tags)
            }
        }
        saveDatabase()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
    }

    func deleteTag(_ tagName: String) {
        tags.removeAll { $0 == tagName }
        for i in books.indices { books[i].tags.removeAll { $0 == tagName } }
        for i in series.indices { series[i].tags.removeAll { $0 == tagName } }
        for i in annotations.indices { annotations[i].tags.removeAll { $0 == tagName } }
        saveDatabase()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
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
        if let book = books.first(where: { $0.id == copy.bookId }) {
            syncBookmarksNotesJSON(for: [BookStorageCategory.category(for: book.format)])
        } else {
            syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
        }
    }

    func deleteAnnotation(_ id: UUID) {
        let existing = annotations.first(where: { $0.id == id })
        let affectedCategory = existing.flatMap { item in
            books.first(where: { $0.id == item.bookId }).map { BookStorageCategory.category(for: $0.format) }
        }
        if let fileName = existing?.clippedImageName {
            clippedPanelImageCache.removeObject(forKey: fileName as NSString)
            if let clipURL = clippedPanelURL(for: fileName) {
                try? fileManager.removeItem(at: clipURL)
            }
        }
        annotations.removeAll { $0.id == id }
        saveDatabase()
        if let affectedCategory {
            syncBookmarksNotesJSON(for: [affectedCategory])
        } else {
            syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
        }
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
        try? fileManager.createDirectory(at: customFontsDirectory, withIntermediateDirectories: true)
        let dest = customFontsDirectory.appendingPathComponent(url.lastPathComponent)
        try? fileManager.removeItem(at: dest)
        try? fileManager.copyItem(at: url, to: dest)
        loadAndRegisterCustomFonts()
    }

    func loadAndRegisterCustomFonts() {
        guard let urls = try? fileManager.contentsOfDirectory(at: customFontsDirectory, includingPropertiesForKeys: nil) else {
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
        let url = customFontsDirectory.appendingPathComponent(font.fileName)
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
        let formatter = Self.exportDateFormatter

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
        try? fileManager.createDirectory(at: tempExportsDirectory, withIntermediateDirectories: true)
        let md = markdownForBook(bookId, items: overrideItems)
        let rawTitle = books.first(where: { $0.id == bookId })?.title ?? "YueXia-Notes"
        let safeTitle = rawTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = "\(safeTitle.isEmpty ? "YueXia-Notes" : safeTitle)-笔记.md"
        let outURL = tempExportsDirectory.appendingPathComponent(fileName)
        do {
            try Data(md.utf8).write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    func exportNotesMarkdown(filteredBy: [AnnotationItem]? = nil) -> URL? {
        try? fileManager.createDirectory(at: tempExportsDirectory, withIntermediateDirectories: true)
        let items = filteredBy ?? annotations
        let grouped = Dictionary(grouping: items, by: { $0.bookId })
        let formatter = Self.exportDateFormatter

        var md = "# 阅匣 (YueXia) 阅读笔记导出\n\n"
        md += "> 导出时间：\(formatter.string(from: Date())) · 共 \(items.count) 条笔记\n\n---\n\n"

        for (_, list) in grouped.sorted(by: { ($0.value.first?.updatedAt ?? .distantPast) > ($1.value.first?.updatedAt ?? .distantPast) }) {
            if let bookId = list.first?.bookId {
                md += markdownForBook(bookId, items: list)
                md += "---\n\n"
            }
        }

        let fileName = "YueXia-Notes-\(Int(Date().timeIntervalSince1970)).md"
        let outURL = tempExportsDirectory.appendingPathComponent(fileName)
        try? Data(md.utf8).write(to: outURL, options: .atomic)
        return outURL
    }

    func exportFullBackupJSON() -> URL? {
        try? fileManager.createDirectory(at: tempExportsDirectory, withIntermediateDirectories: true)
        let fileName = "YueXia-Backup-\(Int(Date().timeIntervalSince1970)).json"
        let outURL = tempExportsDirectory.appendingPathComponent(fileName)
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
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
        return true
    }

    // MARK: - Comic Compression & Storage Stats

    func enqueueComicCompression(bookIDs: [UUID], mode: ComicCompressionMode? = nil) {
        let effectiveMode = mode ?? (preferences.comicCompressionMode == .off ? .heic : preferences.comicCompressionMode)
        guard effectiveMode != .off else { return }
        activeCompressionMode = effectiveMode
        let validIDs = bookIDs.filter { id in
            guard let b = books.first(where: { $0.id == id }), b.format.isComicArchive else { return false }
            return !pendingCompressionIDs.contains(id) && !compressingBookIds.contains(id)
        }
        guard !validIDs.isEmpty else { return }
        pendingCompressionIDs.append(contentsOf: validIDs)
        compressionTotalCount += validIDs.count
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        compressionFinishedBanner = nil
        if compressionQueueTask == nil {
            startCompressionWorker()
        }
    }

    func cancelBackgroundCompression() {
        compressionQueueTask?.cancel()
        compressionQueueTask = nil
        pendingCompressionIDs.removeAll()
        isCompressingComics = false
        compressionCompletedCount = 0
        compressionTotalCount = 0
        compressionSavedBytes = 0
        currentCompressingBookTitle = nil
        if currentBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(currentBackgroundTaskID)
            currentBackgroundTaskID = .invalid
        }
    }

    private func startCompressionWorker() {
        isCompressingComics = true
        compressionQueueTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, !self.pendingCompressionIDs.isEmpty {
                let nextID = self.pendingCompressionIDs.removeFirst()
                if self.activeReadingBookID == nextID {
                    self.compressionCompletedCount += 1
                    continue
                }
                guard let book = self.books.first(where: { $0.id == nextID }) else {
                    self.compressionCompletedCount += 1
                    continue
                }
                self.currentCompressingBookTitle = book.title
                let taskID = UIApplication.shared.beginBackgroundTask(withName: "ComicCompress") { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.cancelBackgroundCompression()
                        self.cleanupCompressionTempDirectory()
                    }
                }
                self.currentBackgroundTaskID = taskID
                let saved = await self.compressComicBookSilently(book, mode: self.activeCompressionMode)
                if self.currentBackgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(self.currentBackgroundTaskID)
                    self.currentBackgroundTaskID = .invalid
                }
                guard !Task.isCancelled else { return }
                self.compressionSavedBytes += max(0, saved)
                self.compressionCompletedCount += 1
            }
            guard !Task.isCancelled else { return }
            let totalSaved = self.compressionSavedBytes
            self.isCompressingComics = false
            self.compressionQueueTask = nil
            self.compressionCompletedCount = 0
            self.compressionTotalCount = 0
            self.compressionSavedBytes = 0
            self.currentCompressingBookTitle = nil
            if totalSaved > 0 {
                let mb = ByteCountFormatter.string(fromByteCount: totalSaved, countStyle: .file)
                self.compressionFinishedBanner = "优化完成 · 共省 \(mb)"
                self.bannerDismissTask?.cancel()
                self.bannerDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    guard !Task.isCancelled else { return }
                    self?.compressionFinishedBanner = nil
                }
            }
        }
    }

    private func compressComicBookSilently(_ book: BookItem, mode: ComicCompressionMode) async -> Int64 {
        do {
            let result = try await compressComicBook(book, mode: mode)
            return max(0, result.savedBytes)
        } catch {
            return 0
        }
    }

    func compressComicBook(
        _ book: BookItem,
        mode: ComicCompressionMode,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> ComicCompressionResult {
        guard book.format.isComicArchive else {
            throw ComicCompressionError.unsupportedFormat
        }
        if compressingBookIds.contains(book.id) {
            return ComicCompressionResult(
                originalBytes: book.fileSize,
                newBytes: book.fileSize,
                reencodedPageCount: 0,
                totalPageCount: book.totalUnits,
                didModify: false
            )
        }

        compressingBookIds.insert(book.id)
        defer { compressingBookIds.remove(book.id) }

        let bookId = book.id
        let targetURL = fileURL(for: book)
        let result = try await ComicCompressionService.compressComic(
            at: targetURL,
            format: book.format,
            mode: mode,
            canReplace: { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    return self.activeReadingBookID != bookId && self.books.contains(where: { $0.id == bookId })
                }
            },
            onProgress: onProgress
        )

        if result.didModify, let idx = books.firstIndex(where: { $0.id == book.id }) {
            books[idx].fileSize = result.newBytes
            saveDatabase()
        }
        return result
    }

    func calculateStorageBreakdown() async -> StorageUsageBreakdown {
        let novelURL = BookStorageCategory.novel.rootURL(in: documentsDirectory)
        let comicURL = BookStorageCategory.comic.rootURL(in: documentsDirectory)
        let pdfURL = BookStorageCategory.pdf.rootURL(in: documentsDirectory)
        let cachesURL = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let includeCompressionTemp = compressingBookIds.isEmpty
        let compressionTempURL = ComicCompressionService.tempDirectoryURL

        return await Task.detached(priority: .utility) {
            let novel = ComicCompressionService.directorySize(at: novelURL)
            let comic = ComicCompressionService.directorySize(at: comicURL)
            let pdf = ComicCompressionService.directorySize(at: pdfURL)
            var cache = ComicCompressionService.directorySize(at: cachesURL)
            if includeCompressionTemp {
                cache += ComicCompressionService.directorySize(at: compressionTempURL)
            }
            return StorageUsageBreakdown(
                novelBytes: novel,
                comicBytes: comic,
                pdfBytes: pdf,
                cacheBytes: cache
            )
        }.value
    }

    func calculateCacheSizeBytes() -> Int64 {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var total = ComicCompressionService.directorySize(at: caches)
        if compressingBookIds.isEmpty {
            total += ComicCompressionService.directorySize(at: ComicCompressionService.tempDirectoryURL)
        }
        return total
    }

    private func cleanupCompressionTempDirectory() {
        let tempDir = ComicCompressionService.tempDirectoryURL
        if let items = try? fileManager.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
            for item in items { try? fileManager.removeItem(at: item) }
        }
    }

    func clearCache() {
        coverImageCache.removeAllObjects()
        clippedPanelImageCache.removeAllObjects()
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        if let items = try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) {
            for item in items { try? fileManager.removeItem(at: item) }
        }
        if compressingBookIds.isEmpty {
            cleanupCompressionTempDirectory()
        }
    }
}
