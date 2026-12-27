import Foundation
import UIKit

extension LibraryStore {
    // MARK: - Comic Compression & Storage Stats

    func enqueueComicCompression(bookIDs: [UUID], mode: ComicCompressionMode? = nil) {
        let effectiveMode = mode ?? (preferences.comicCompressionMode == .off ? .heic : preferences.comicCompressionMode)
        guard effectiveMode != .off else { return }
        var seen = Set<UUID>()
        let validIDs = bookIDs.filter { id in
            guard seen.insert(id).inserted else { return false }
            guard let b = books.first(where: { $0.id == id }), b.format.isComicArchive else { return false }
            return !pendingCompressionIDs.contains(id) && !compressingBookIds.contains(id)
        }
        guard !validIDs.isEmpty else { return }
        for id in validIDs {
            if let book = books.first(where: { $0.id == id }) {
                compressionSettings[id] = (effectiveMode, book.relativePath)
            }
        }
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
        compressionSettings.removeAll()
        showCompressionResult("优化已取消 · 已处理 \(compressionCompletedCount) 本")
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
            var failures = 0
            var unchanged = 0
            while !Task.isCancelled, !self.pendingCompressionIDs.isEmpty {
                let nextID = self.pendingCompressionIDs.removeFirst()
                guard let settings = self.compressionSettings.removeValue(forKey: nextID),
                      self.activeReadingBookID != nextID,
                      let book = self.books.first(where: { $0.id == nextID && $0.relativePath == settings.path }) else {
                    self.compressionCompletedCount += 1
                    unchanged += 1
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
                do {
                    let result = try await self.compressComicBook(book, mode: settings.mode)
                    guard !Task.isCancelled else { return }
                    self.compressionSavedBytes += result.savedBytes
                    if !result.didModify { unchanged += 1 }
                } catch { failures += 1 }
                guard !Task.isCancelled else { return }
                if self.currentBackgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(self.currentBackgroundTaskID)
                    self.currentBackgroundTaskID = .invalid
                }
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
            if totalSaved > 0 || failures > 0 || unchanged > 0 {
                let mb = ByteCountFormatter.string(fromByteCount: totalSaved, countStyle: .file)
                self.showCompressionResult("节省 \(mb) · 未改 \(unchanged) · 失败 \(failures)")
            }
        }
    }

    private func showCompressionResult(_ message: String) {
        compressionFinishedBanner = message
        bannerDismissTask?.cancel()
        bannerDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.compressionFinishedBanner = nil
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
                    return !Task.isCancelled && self.activeReadingBookID != bookId && self.books.contains(where: { $0.id == bookId && self.fileURL(for: $0) == targetURL })
                }
            },
            onProgress: onProgress
        )

        if result.didModify, let idx = books.firstIndex(where: { $0.id == book.id && $0.relativePath == book.relativePath }) {
            books[idx].fileSize = result.newBytes
            books[idx].contentHash = nil
            ComicImageEngine.invalidateSizeIndex(for: book.id)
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