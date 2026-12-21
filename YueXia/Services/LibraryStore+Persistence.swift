import Foundation

extension LibraryStore {
    private static let filenameMetadataMigrationKey = "yuexia_filename_metadata_migrated_v1"
    private static let bookFilenameFormatMigrationKey = "yuexia_book_filename_format_migrated_v1"
    private static let categoryStorageMigrationKey = "yuexia_category_storage_migrated_v2"

    // MARK: - Persistence & Migration

    func migrateDatabaseToRootIfNeeded() {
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

    private func makeDatabaseSnapshot() -> LibraryDatabase {
        LibraryDatabase(
            books: books,
            series: series,
            annotations: annotations,
            preferences: preferences
        )
    }

    private func applyDatabase(_ db: LibraryDatabase) {
        self.books = db.books
        self.series = db.series
        self.annotations = db.annotations
        self.preferences = db.preferences
    }

    private func decodeDatabase(at url: URL) -> LibraryDatabase? {
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              !data.isEmpty,
              let db = try? decoder.decode(LibraryDatabase.self, from: data) else {
            return nil
        }
        return db
    }

    func loadDatabase() {
        if let db = decodeDatabase(at: databaseURL) {
            applyDatabase(db)
            return
        }
        if let backupDB = decodeDatabase(at: databaseBackupURL) {
            applyDatabase(backupDB)
            saveDatabase()
            return
        }
        let fresh = LibraryDatabase()
        applyDatabase(fresh)
        saveDatabase()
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

    func migrateCategoryStorageIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.categoryStorageMigrationKey) else { return }

        let legacyLibraryDir = documentsDirectory.appendingPathComponent("Library", isDirectory: true)
        let legacyFilesDir = legacyLibraryDir.appendingPathComponent("Files", isDirectory: true)
        let legacyChaptersDir = legacyLibraryDir.appendingPathComponent("Chapters", isDirectory: true)
        let legacyCoversDir = legacyLibraryDir.appendingPathComponent("Covers", isDirectory: true)
        let legacyLibraryClipsDir = legacyLibraryDir.appendingPathComponent("ClippedPanels", isDirectory: true)
        let legacyRootClipsDir = documentsDirectory.appendingPathComponent("ClippedPanels", isDirectory: true)
        let legacyRootExportsDir = documentsDirectory.appendingPathComponent("Exports", isDirectory: true)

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
        flushPendingSave()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)

        if fileManager.fileExists(atPath: databaseURL.path) {
            removeDirectoryIfEmpty(legacyLibraryDir)
            removeDirectoryIfEmpty(legacyRootClipsDir)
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

    func migrateLegacyFilenameMetadataIfNeeded() {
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

    func migrateBookFilenameFormatIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.bookFilenameFormatMigrationKey) else { return }

        var didMutate = false
        var mutatedCategories: Set<BookStorageCategory> = []

        for i in books.indices {
            let currentURL = fileURL(for: books[i])
            guard fileManager.fileExists(atPath: currentURL.path) else { continue }

            let category = BookStorageCategory.category(for: books[i].format)
            let filesDir = category.filesURL(in: documentsDirectory)
            let targetFileName = expectedFormattedFileName(for: books[i], currentURL: currentURL)

            let isInFilesDir = currentURL.deletingLastPathComponent().standardizedFileURL == filesDir.standardizedFileURL
            if isInFilesDir && currentURL.lastPathComponent == targetFileName {
                continue
            }

            if let renamedURL = renameBookFile(from: currentURL, toDesiredFileName: targetFileName, in: filesDir) {
                books[i].relativePath = relativePathInDocuments(
                    category: category,
                    subcomponents: ["Files", renamedURL.lastPathComponent]
                )
                didMutate = true
                mutatedCategories.insert(category)
            }
        }

        if didMutate {
            saveDatabase()
            syncBookmarksNotesJSON(for: Array(mutatedCategories))
        }
        UserDefaults.standard.set(true, forKey: Self.bookFilenameFormatMigrationKey)
    }

    private nonisolated static func writeDatabaseSnapshot(
        _ snapshot: LibraryDatabase,
        to targetURL: URL,
        backupURL: URL
    ) {
        let localEncoder = JSONEncoder()
        localEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        localEncoder.dateEncodingStrategy = .iso8601
        guard let newData = try? localEncoder.encode(snapshot) else { return }

        let fm = FileManager()
        if fm.fileExists(atPath: targetURL.path),
           let existingData = try? Data(contentsOf: targetURL),
           !existingData.isEmpty {
            let localDecoder = JSONDecoder()
            localDecoder.dateDecodingStrategy = .iso8601
            if (try? localDecoder.decode(LibraryDatabase.self, from: existingData)) != nil {
                try? existingData.write(to: backupURL, options: .atomic)
            }
        }

        try? newData.write(to: targetURL, options: .atomic)
    }

    func saveDatabase() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        let snapshot = makeDatabaseSnapshot()
        let targetURL = databaseURL
        let backupURL = databaseBackupURL
        persistenceQueue.async {
            Self.writeDatabaseSnapshot(snapshot, to: targetURL, backupURL: backupURL)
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
        if debouncedSaveTask != nil {
            debouncedSaveTask?.cancel()
            debouncedSaveTask = nil
            let snapshot = makeDatabaseSnapshot()
            let targetURL = databaseURL
            let backupURL = databaseBackupURL
            persistenceQueue.sync {
                Self.writeDatabaseSnapshot(snapshot, to: targetURL, backupURL: backupURL)
            }
        } else {
            persistenceQueue.sync {}
        }
    }

    // MARK: - Backup & Restore

    func exportFullBackupJSON() -> URL? {
        try? fileManager.createDirectory(at: tempExportsDirectory, withIntermediateDirectories: true)
        let fileName = "YueXia-Backup-\(Int(Date().timeIntervalSince1970)).json"
        let outURL = tempExportsDirectory.appendingPathComponent(fileName)
        let db = LibraryDatabase(
            books: books,
            series: series,
            annotations: annotations,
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

        // Merge annotations, preferences, and matching books cleanly
        for ann in restored.annotations {
            if !annotations.contains(where: { $0.id == ann.id }) {
                annotations.append(ann)
            }
        }
        for restoredBook in restored.books {
            if let idx = books.firstIndex(where: { $0.id == restoredBook.id }) {
                books[idx].note = restoredBook.note
                books[idx].progress = max(books[idx].progress, restoredBook.progress)
            }
        }
        preferences = restored.preferences
        saveDatabase()
        flushPendingSave()
        syncBookmarksNotesJSON(for: BookStorageCategory.allCases)
        return true
    }
}