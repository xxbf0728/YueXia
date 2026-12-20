import Foundation
import UIKit

extension LibraryStore {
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
        let cachesURL = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let includeCompressionTemp = compressingBookIds.isEmpty
        let compressionTempURL = ComicCompressionService.tempDirectoryURL

        return await Task.detached(priority: .utility) {
            let novel = ComicCompressionService.directorySize(at: novelURL)
            let comic = ComicCompressionService.directorySize(at: comicURL)
            var cache = ComicCompressionService.directorySize(at: cachesURL)
            if includeCompressionTemp {
                cache += ComicCompressionService.directorySize(at: compressionTempURL)
            }
            return StorageUsageBreakdown(
                novelBytes: novel,
                comicBytes: comic,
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