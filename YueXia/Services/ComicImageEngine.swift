import Foundation
import UIKit
import CoreGraphics
import ImageIO

enum ComicPageHalf: String, Hashable, Codable {
    case full
    case left
    case right

    var suffix: String {
        switch self {
        case .full: return "full"
        case .left: return "left"
        case .right: return "right"
        }
    }

    var badgeText: String? {
        switch self {
        case .full: return nil
        case .left: return "左半页"
        case .right: return "右半页"
        }
    }
}

struct VirtualComicPage: Identifiable, Hashable {
    let index: Int
    let physicalPageIndex: Int
    let half: ComicPageHalf
    let isWideSpread: Bool

    init(index: Int, physicalPageIndex: Int, half: ComicPageHalf, isWideSpread: Bool = false) {
        self.index = index
        self.physicalPageIndex = physicalPageIndex
        self.half = half
        self.isWideSpread = isWideSpread
    }

    var id: String {
        "\(physicalPageIndex)_\(half.suffix)"
    }
}

enum ComicSourceKind {
    case zip(archive: ZipArchive, entries: [ZipEntry])
    case folder(files: [URL])
}

struct ComicSourceFingerprint: Codable, Equatable, Sendable {
    let pageCount: Int
    let fileSize: Int64
    let modificationTimestamp: TimeInterval
}

private struct ComicPixelSize: Codable, Equatable, Sendable {
    let width: Double
    let height: Double

    var cgSize: CGSize { CGSize(width: width, height: height) }
}

private struct ComicSizeIndexRecord: Codable, Sendable {
    let fingerprint: ComicSourceFingerprint
    let sizes: [Int: ComicPixelSize]
}

private final class ComicSegmentBox {
    let segments: [UIImage]
    let totalSize: CGSize
    let pixelCost: Int

    init(segments: [UIImage]) {
        self.segments = segments
        var maxW: CGFloat = 0
        var totalH: CGFloat = 0
        var cost = 0
        for img in segments {
            let pxW = CGFloat(img.cgImage?.width ?? Int(img.size.width * img.scale))
            let pxH = CGFloat(img.cgImage?.height ?? Int(img.size.height * img.scale))
            maxW = max(maxW, pxW)
            totalH += pxH
            cost += max(1, Int(pxW * pxH * 4))
        }
        self.totalSize = CGSize(width: maxW, height: totalH)
        self.pixelCost = max(1, cost)
    }
}

final class ComicImageEngine {
    private let bookId: UUID
    private let fileURL: URL
    private let source: ComicSourceKind
    private let sizeIndexCacheDir: URL
    private let sourceFingerprint: ComicSourceFingerprint

    private let cache = NSCache<NSString, UIImage>()
    private let segmentCache = NSCache<NSString, ComicSegmentBox>()
    private let thumbCache = NSCache<NSString, UIImage>()
    private let sizeCacheLock = NSLock()
    private let zipReadLock = NSLock()
    private let prefetchLock = NSLock()
    private let inFlightLock = NSLock()
    private let protectedCacheLock = NSLock()

    private var physicalSizes: [Int: CGSize] = [:]
    private var zipFileHandle: FileHandle?
    private var prefetchTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var inFlightLoads: [String: (id: UUID, task: Task<[UIImage]?, Never>)] = [:]
    private var backgroundIndexTask: Task<Void, Never>?
    private var lastFocusIndex: Int?
    private var protectedVisibleKeys: Set<String> = []
    private var protectedVisibleBoxes: [String: ComicSegmentBox] = [:]
    private var memoryWarningObserver: NSObjectProtocol?

    let physicalPageCount: Int

    static func defaultSizeIndexCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("ComicSizeIndex", isDirectory: true)
    }

    static func invalidateSizeIndex(for bookId: UUID, cacheDirectory: URL? = nil) {
        let dir = cacheDirectory ?? defaultSizeIndexCacheDirectory()
        let url = dir.appendingPathComponent("\(bookId.uuidString).json")
        try? FileManager.default.removeItem(at: url)
    }

    init(book: BookItem, fileURL: URL, sizeIndexCacheDirectory: URL? = nil) throws {
        self.bookId = book.id
        self.fileURL = fileURL
        self.sizeIndexCacheDir = sizeIndexCacheDirectory ?? Self.defaultSizeIndexCacheDirectory()
        cache.totalCostLimit = 90 * 1024 * 1024
        segmentCache.totalCostLimit = 180 * 1024 * 1024
        thumbCache.countLimit = 150

        switch book.format {
        case .cbz, .zip:
            let archive = try ZipArchive(url: fileURL)
            let images = archive.sortedImageEntries()
            self.source = .zip(archive: archive, entries: images)
            self.physicalPageCount = images.count
        case .folder:
            let files = Self.collectImageURLs(in: fileURL)
            self.source = .folder(files: files)
            self.physicalPageCount = files.count
        default:
            throw NSError(domain: "YueXia.Comic", code: -2, userInfo: [NSLocalizedDescriptionKey: "不支持作为漫画打开的格式"])
        }

        self.sourceFingerprint = Self.computeSourceFingerprint(source: source, fileURL: fileURL)
        loadPersistedSizeIndexIfValid()

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMemoryWarning()
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        backgroundIndexTask?.cancel()
        cancelAndClearPrefetchTasks()
        zipReadLock.lock()
        try? zipFileHandle?.close()
        zipFileHandle = nil
        zipReadLock.unlock()
    }

    var isSizeIndexComplete: Bool {
        sizeCacheLock.lock()
        defer { sizeCacheLock.unlock() }
        return physicalPageCount == 0 || physicalSizes.count >= physicalPageCount
    }

    var cachedSizeCount: Int {
        sizeCacheLock.lock()
        defer { sizeCacheLock.unlock() }
        return physicalSizes.count
    }

    var activePrefetchCount: Int {
        prefetchLock.lock()
        defer { prefetchLock.unlock() }
        return prefetchTasks.count
    }

    private var sizeIndexFileURL: URL {
        sizeIndexCacheDir.appendingPathComponent("\(bookId.uuidString).json")
    }

    private static func computeSourceFingerprint(source: ComicSourceKind, fileURL: URL) -> ComicSourceFingerprint {
        let fm = FileManager()
        switch source {
        case .zip(_, let entries):
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            let modDate = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return ComicSourceFingerprint(
                pageCount: entries.count,
                fileSize: size,
                modificationTimestamp: floor(modDate)
            )
        case .folder(let files):
            var totalBytes: Int64 = 0
            var maxMod: TimeInterval = 0
            for file in files {
                if let attrs = try? fm.attributesOfItem(atPath: file.path) {
                    if let sz = attrs[.size] as? Int64 { totalBytes += sz }
                    if let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 {
                        maxMod = max(maxMod, mod)
                    }
                }
            }
            return ComicSourceFingerprint(
                pageCount: files.count,
                fileSize: totalBytes,
                modificationTimestamp: floor(maxMod)
            )
        }
    }

    private func loadPersistedSizeIndexIfValid() {
        let url = sizeIndexFileURL
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(ComicSizeIndexRecord.self, from: data) else {
            return
        }
        guard record.fingerprint == sourceFingerprint else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        sizeCacheLock.lock()
        for (idx, sz) in record.sizes where idx >= 0 && idx < physicalPageCount {
            physicalSizes[idx] = sz.cgSize
        }
        sizeCacheLock.unlock()
    }

    private func persistSizeIndex() {
        sizeCacheLock.lock()
        let snapshot = physicalSizes
        sizeCacheLock.unlock()
        guard !snapshot.isEmpty else { return }

        var encodedSizes: [Int: ComicPixelSize] = [:]
        encodedSizes.reserveCapacity(snapshot.count)
        for (idx, sz) in snapshot {
            encodedSizes[idx] = ComicPixelSize(width: Double(sz.width), height: Double(sz.height))
        }
        let record = ComicSizeIndexRecord(fingerprint: sourceFingerprint, sizes: encodedSizes)
        guard let data = try? JSONEncoder().encode(record) else { return }
        let fm = FileManager()
        try? fm.createDirectory(at: sizeIndexCacheDir, withIntermediateDirectories: true)
        try? data.write(to: sizeIndexFileURL, options: .atomic)
    }

    func cachedAspectRatio(for virtualPage: VirtualComicPage) -> CGFloat? {
        sizeCacheLock.lock()
        let size = physicalSizes[virtualPage.physicalPageIndex]
        sizeCacheLock.unlock()
        guard let size, size.width > 0, size.height > 0 else { return nil }
        let effectiveWidth = (virtualPage.half == .full) ? size.width : (size.width * 0.5)
        guard effectiveWidth > 0 else { return nil }
        return size.height / effectiveWidth
    }

    private static let wideSpreadAspectRatioThreshold: CGFloat = 1.18

    private func assembleVirtualPages(
        splitDoublePages: Bool,
        direction: ComicReadingDirection,
        isPortrait: Bool,
        sizes: [Int: CGSize]
    ) -> [VirtualComicPage] {
        let shouldSplit = splitDoublePages && isPortrait && direction != .verticalWebtoon
        var result: [VirtualComicPage] = []
        result.reserveCapacity(physicalPageCount)
        for idx in 0..<physicalPageCount {
            let isWide = sizes[idx].map {
                $0.height > 0 && ($0.width / $0.height) > Self.wideSpreadAspectRatioThreshold
            } ?? false
            if shouldSplit && isWide {
                let firstHalf: ComicPageHalf = (direction == .rightToLeft) ? .right : .left
                let secondHalf: ComicPageHalf = (direction == .rightToLeft) ? .left : .right
                result.append(VirtualComicPage(index: result.count, physicalPageIndex: idx, half: firstHalf, isWideSpread: false))
                result.append(VirtualComicPage(index: result.count, physicalPageIndex: idx, half: secondHalf, isWideSpread: false))
            } else {
                result.append(VirtualComicPage(index: result.count, physicalPageIndex: idx, half: .full, isWideSpread: isWide))
            }
        }
        return result
    }

    private func snapshotPhysicalSizes() -> [Int: CGSize] {
        sizeCacheLock.lock()
        defer { sizeCacheLock.unlock() }
        return physicalSizes
    }

    func buildVirtualPages(
        splitDoublePages: Bool,
        direction: ComicReadingDirection,
        isPortrait: Bool,
        detectWideSpreads: Bool = false,
        priorityAnchorPage: Int? = nil
    ) async -> [VirtualComicPage] {
        guard physicalPageCount > 0 else { return [] }
        let shouldSplit = splitDoublePages && isPortrait && direction != .verticalWebtoon
        if !shouldSplit && !detectWideSpreads {
            return (0..<physicalPageCount).map {
                VirtualComicPage(index: $0, physicalPageIndex: $0, half: .full, isWideSpread: false)
            }
        }

        // If full index is already cached (reopen hit), assemble immediately with zero I/O.
        if isSizeIndexComplete {
            return assembleVirtualPages(
                splitDoublePages: splitDoublePages,
                direction: direction,
                isPortrait: isPortrait,
                sizes: snapshotPhysicalSizes()
            )
        }

        let probeAllNow = (priorityAnchorPage == nil) || (physicalPageCount <= 24)
        let anchor = max(0, min(physicalPageCount - 1, priorityAnchorPage ?? 0))
        let targetIndices: [Int]
        if probeAllNow {
            targetIndices = Array(0..<physicalPageCount)
        } else {
            let lo = max(0, anchor - 4)
            let hi = min(physicalPageCount - 1, anchor + 8)
            var ordered = [anchor]
            for idx in lo...hi where idx != anchor {
                ordered.append(idx)
            }
            targetIndices = ordered
        }

        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            for idx in targetIndices {
                if Task.isCancelled { return }
                _ = self.physicalImageSize(at: idx)
            }
            if probeAllNow && !Task.isCancelled {
                self.persistSizeIndex()
            }
        }.value

        return assembleVirtualPages(
            splitDoublePages: splitDoublePages,
            direction: direction,
            isPortrait: isPortrait,
            sizes: snapshotPhysicalSizes()
        )
    }

    func completeSizeIndex(priorityAnchorPage: Int) async -> Bool {
        guard physicalPageCount > 0 else { return false }
        if isSizeIndexComplete {
            return false
        }

        let anchor = max(0, min(physicalPageCount - 1, priorityAnchorPage))
        backgroundIndexTask?.cancel()

        let task = Task.detached(priority: .utility) { [weak self] () -> Bool in
            guard let self else { return false }
            let total = self.physicalPageCount
            var ordered: [Int] = []
            ordered.reserveCapacity(total)
            for distance in 0..<total {
                let forward = anchor + distance
                if forward < total { ordered.append(forward) }
                if distance > 0 {
                    let backward = anchor - distance
                    if backward >= 0 { ordered.append(backward) }
                }
            }

            var probedCount = 0
            var discoveredWideSpread = false
            for idx in ordered {
                if Task.isCancelled { return false }
                self.sizeCacheLock.lock()
                let alreadyKnown = self.physicalSizes[idx] != nil
                self.sizeCacheLock.unlock()
                if alreadyKnown { continue }
                if let size = self.physicalImageSize(at: idx),
                   size.height > 0,
                   (size.width / size.height) > Self.wideSpreadAspectRatioThreshold {
                    discoveredWideSpread = true
                }
                probedCount += 1
                if probedCount % 8 == 0 {
                    await Task.yield()
                }
            }

            guard !Task.isCancelled else { return false }
            self.persistSizeIndex()
            return discoveredWideSpread
        }

        backgroundIndexTask = Task { _ = await task.value }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func buildSpreadGroups(
        from pages: [VirtualComicPage],
        isDoublePage: Bool,
        coverOffset: Bool
    ) -> [[VirtualComicPage]] {
        guard !pages.isEmpty else { return [] }
        if !isDoublePage {
            return pages.map { [$0] }
        }
        var groups: [[VirtualComicPage]] = []
        var idx = 0
        if coverOffset {
            groups.append([pages[0]])
            idx = 1
        }
        while idx < pages.count {
            let first = pages[idx]
            if first.isWideSpread {
                groups.append([first])
                idx += 1
            } else if idx + 1 < pages.count {
                let second = pages[idx + 1]
                if second.isWideSpread {
                    groups.append([first])
                    idx += 1
                } else {
                    groups.append([first, second])
                    idx += 2
                }
            } else {
                groups.append([first])
                idx += 1
            }
        }
        return groups
    }

    private func imageCacheKeyString(for virtualPage: VirtualComicPage, autoCrop: Bool) -> String {
        "\(bookId.uuidString)_\(virtualPage.physicalPageIndex)_\(virtualPage.half.suffix)_\(autoCrop ? 1 : 0)"
    }

    private func imageCacheKey(for virtualPage: VirtualComicPage, autoCrop: Bool) -> NSString {
        imageCacheKeyString(for: virtualPage, autoCrop: autoCrop) as NSString
    }

    func cachedImage(for virtualPage: VirtualComicPage, autoCrop: Bool = false) -> UIImage? {
        let key = imageCacheKey(for: virtualPage, autoCrop: autoCrop)
        if let direct = cache.object(forKey: key) {
            return direct
        }
        return segmentCache.object(forKey: key)?.segments.first
    }

    func cachedSegments(for virtualPage: VirtualComicPage, autoCrop: Bool = false) -> [UIImage]? {
        let key = imageCacheKey(for: virtualPage, autoCrop: autoCrop)
        if let box = segmentCache.object(forKey: key), !box.segments.isEmpty {
            return box.segments
        }
        if let direct = cache.object(forKey: key) {
            return [direct]
        }
        return nil
    }

    func loadImage(
        for virtualPage: VirtualComicPage,
        autoCrop: Bool
    ) async -> UIImage? {
        let key = imageCacheKey(for: virtualPage, autoCrop: autoCrop)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        return await loadPageSegments(for: virtualPage, autoCrop: autoCrop)?.first
    }

    func loadPageSegments(
        for virtualPage: VirtualComicPage,
        autoCrop: Bool,
        targetWidthPixels: CGFloat = 1290
    ) async -> [UIImage]? {
        let keyString = imageCacheKeyString(for: virtualPage, autoCrop: autoCrop)
        let key = keyString as NSString
        if let box = segmentCache.object(forKey: key), !box.segments.isEmpty {
            recordProtectedIfVisible(key: keyString, box: box)
            return box.segments
        }

        inFlightLock.lock()
        if let box = segmentCache.object(forKey: key), !box.segments.isEmpty {
            inFlightLock.unlock()
            recordProtectedIfVisible(key: keyString, box: box)
            return box.segments
        }
        if let existing = inFlightLoads[keyString] {
            inFlightLock.unlock()
            return await existing.task.value
        }

        let taskId = UUID()
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> [UIImage]? in
            guard let self else { return nil }
            defer {
                self.removeInFlightLoad(forKey: keyString, id: taskId)
            }
            guard !Task.isCancelled else { return nil }

            let physSize = self.physicalImageSize(at: virtualPage.physicalPageIndex)
            let resolvedMaxDim: CGFloat
            if let physSize, physSize.width > 0, physSize.height > 0 {
                resolvedMaxDim = Self.resolvedDecodeMaxDimension(
                    pixelWidth: physSize.width,
                    pixelHeight: physSize.height,
                    half: virtualPage.half,
                    targetScreenWidthPixels: targetWidthPixels
                )
            } else {
                resolvedMaxDim = (virtualPage.half != .full) ? 3600 : 2600
            }

            guard var image = self.decodePhysicalImage(
                at: virtualPage.physicalPageIndex,
                maxDimension: resolvedMaxDim
            ) else {
                return nil
            }
            guard !Task.isCancelled else { return nil }

            if virtualPage.half != .full {
                image = Self.cropHalf(image: image, half: virtualPage.half)
            }
            if autoCrop {
                image = Self.smartCropMargins(image: image)
            }

            let segments = Self.sliceIntoVerticalSegments(image, maxSegmentHeight: 2048)
            guard !segments.isEmpty else { return nil }

            let box = ComicSegmentBox(segments: segments)
            self.segmentCache.setObject(box, forKey: keyString as NSString, cost: box.pixelCost)
            if let rep = segments.first {
                let repCost = Int(rep.size.width * rep.size.height * rep.scale * rep.scale * 4)
                self.cache.setObject(rep, forKey: keyString as NSString, cost: max(1, repCost))
            }
            self.recordProtectedIfVisible(key: keyString, box: box)
            return segments
        }
        inFlightLoads[keyString] = (id: taskId, task: task)
        inFlightLock.unlock()

        return await task.value
    }

    func loadDetailCrop(
        for virtualPage: VirtualComicPage,
        normalizedRect: CGRect,
        autoCrop: Bool,
        targetMaxPixels: CGFloat = 2200
    ) async -> UIImage? {
        guard !autoCrop else { return nil }
        let clamped = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard clamped.width > 0.02, clamped.height > 0.02 else { return nil }

        return await Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
            guard let self, !Task.isCancelled else { return nil }
            guard let physSize = self.physicalImageSize(at: virtualPage.physicalPageIndex),
                  physSize.width > 0, physSize.height > 0 else {
                return nil
            }

            // Skip if displayed bitmap is already near native source resolution.
            let displayedMax = Self.resolvedDecodeMaxDimension(
                pixelWidth: physSize.width,
                pixelHeight: physSize.height,
                half: virtualPage.half,
                targetScreenWidthPixels: 1290
            )
            let nativeLongEdge = max(physSize.width, physSize.height)
            guard nativeLongEdge > displayedMax * 1.08 else { return nil }

            // Cap full decode safely at 36 MP so high-res pages never OOM.
            let totalPixels = physSize.width * physSize.height
            let capRatio: CGFloat = totalPixels > 36_000_000 ? sqrt(36_000_000 / totalPixels) : 1.0
            let fullMaxDim = max(displayedMax, ceil(nativeLongEdge * capRatio))

            return autoreleasepool {
                guard !Task.isCancelled,
                      var fullImage = self.decodePhysicalImage(at: virtualPage.physicalPageIndex, maxDimension: fullMaxDim) else {
                    return nil
                }
                if virtualPage.half != .full {
                    fullImage = Self.cropHalf(image: fullImage, half: virtualPage.half)
                }
                guard let cg = fullImage.cgImage else { return nil }
                let cropRect = CGRect(
                    x: floor(clamped.origin.x * CGFloat(cg.width)),
                    y: floor(clamped.origin.y * CGFloat(cg.height)),
                    width: ceil(clamped.size.width * CGFloat(cg.width)),
                    height: ceil(clamped.size.height * CGFloat(cg.height))
                ).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                guard cropRect.width >= 32, cropRect.height >= 32,
                      let cropped = cg.cropping(to: cropRect) else {
                    return nil
                }
                let longSide = max(CGFloat(cropped.width), CGFloat(cropped.height))
                if longSide > targetMaxPixels {
                    let scale = targetMaxPixels / longSide
                    let outW = max(1, Int(round(CGFloat(cropped.width) * scale)))
                    let outH = max(1, Int(round(CGFloat(cropped.height) * scale)))
                    if let ctx = CGContext(
                        data: nil,
                        width: outW,
                        height: outH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) {
                        ctx.interpolationQuality = .high
                        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
                        if let scaledCG = ctx.makeImage() {
                            return UIImage(cgImage: scaledCG)
                        }
                    }
                }
                return UIImage(cgImage: cropped)
            }
        }.value
    }

    private func recordProtectedIfVisible(key: String, box: ComicSegmentBox) {
        protectedCacheLock.lock()
        if protectedVisibleKeys.contains(key) {
            protectedVisibleBoxes[key] = box
        }
        protectedCacheLock.unlock()
    }

    private func removeInFlightLoad(forKey key: String, id: UUID) {
        inFlightLock.lock()
        if inFlightLoads[key]?.id == id {
            inFlightLoads.removeValue(forKey: key)
        }
        inFlightLock.unlock()
    }

    func cachedThumbnail(physicalIndex: Int) -> UIImage? {
        let key = "\(bookId.uuidString)_thumb_\(physicalIndex)" as NSString
        return thumbCache.object(forKey: key)
    }

    func loadThumbnail(physicalIndex: Int) async -> UIImage? {
        let key = "\(bookId.uuidString)_thumb_\(physicalIndex)" as NSString
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }
        return await Task.detached(priority: .utility) { [weak self] () -> UIImage? in
            guard let self, !Task.isCancelled else { return nil }
            guard let img = self.decodePhysicalImage(at: physicalIndex, maxDimension: 560, landscapeMaxDimension: 640) else {
                return nil
            }
            self.thumbCache.setObject(img, forKey: key)
            return img
        }.value
    }

    func updateReadingFocus(
        virtualIndex: Int,
        in pages: [VirtualComicPage],
        visiblePages: [VirtualComicPage],
        autoCrop: Bool,
        targetWidthPixels: CGFloat = 1290
    ) {
        guard !pages.isEmpty, pages.indices.contains(virtualIndex) else { return }

        let visibleKeys = Set(visiblePages.map { imageCacheKeyString(for: $0, autoCrop: autoCrop) })
        protectedCacheLock.lock()
        protectedVisibleKeys = visibleKeys
        protectedVisibleBoxes = protectedVisibleBoxes.filter { visibleKeys.contains($0.key) }
        for vPage in visiblePages {
            let key = imageCacheKeyString(for: vPage, autoCrop: autoCrop)
            if let box = segmentCache.object(forKey: key as NSString) {
                protectedVisibleBoxes[key] = box
            }
        }
        protectedCacheLock.unlock()

        let stepDirection: Int
        if let previous = lastFocusIndex, previous != virtualIndex {
            stepDirection = virtualIndex > previous ? 1 : -1
        } else {
            stepDirection = 1
        }
        lastFocusIndex = virtualIndex

        // Prioritize forward pages along current turn direction, then short reverse buffer.
        let orderedOffsets: [Int] = (stepDirection >= 0)
            ? [1, 2, 3, 4, -1, -2]
            : [-1, -2, -3, -4, 1, 2]

        var desiredTargets: [(key: String, page: VirtualComicPage)] = []
        var activeKeys = visibleKeys
        for offset in orderedOffsets {
            let target = virtualIndex + offset
            guard pages.indices.contains(target) else { continue }
            let vPage = pages[target]
            let key = imageCacheKeyString(for: vPage, autoCrop: autoCrop)
            activeKeys.insert(key)
            if cachedSegments(for: vPage, autoCrop: autoCrop) == nil {
                desiredTargets.append((key: key, page: vPage))
            }
        }

        // Cancel stale prefetch tasks outside the active window (e.g. after rapid reverse flipping).
        var tasksToCancel: [Task<Void, Never>] = []
        prefetchLock.lock()
        for (key, entry) in prefetchTasks where !activeKeys.contains(key) {
            tasksToCancel.append(entry.task)
            prefetchTasks.removeValue(forKey: key)
        }
        prefetchLock.unlock()
        tasksToCancel.forEach { $0.cancel() }

        for (priorityIdx, target) in desiredTargets.enumerated() {
            prefetchLock.lock()
            if prefetchTasks[target.key] != nil {
                prefetchLock.unlock()
                continue
            }
            let taskId = UUID()
            let priority: TaskPriority = priorityIdx < 2 ? .medium : .utility
            let task = Task.detached(priority: priority) { [weak self] in
                defer {
                    self?.removePrefetchTask(forKey: target.key, id: taskId)
                }
                guard !Task.isCancelled else { return }
                _ = await self?.loadPageSegments(
                    for: target.page,
                    autoCrop: autoCrop,
                    targetWidthPixels: targetWidthPixels
                )
            }
            prefetchTasks[target.key] = (id: taskId, task: task)
            prefetchLock.unlock()
        }
    }

    func requestPrefetch(
        for virtualPages: [VirtualComicPage],
        autoCrop: Bool,
        targetWidthPixels: CGFloat = 1290
    ) {
        for vPage in virtualPages {
            if cachedSegments(for: vPage, autoCrop: autoCrop) != nil { continue }
            let key = imageCacheKeyString(for: vPage, autoCrop: autoCrop)
            prefetchLock.lock()
            if prefetchTasks[key] != nil {
                prefetchLock.unlock()
                continue
            }
            let taskId = UUID()
            let task = Task.detached(priority: .utility) { [weak self] in
                defer {
                    self?.removePrefetchTask(forKey: key, id: taskId)
                }
                guard !Task.isCancelled else { return }
                _ = await self?.loadPageSegments(
                    for: vPage,
                    autoCrop: autoCrop,
                    targetWidthPixels: targetWidthPixels
                )
            }
            prefetchTasks[key] = (id: taskId, task: task)
            prefetchLock.unlock()
        }
    }

    func cancelPrefetch(for virtualPages: [VirtualComicPage], autoCrop: Bool) {
        protectedCacheLock.lock()
        let protected = protectedVisibleKeys
        protectedCacheLock.unlock()

        var toCancel: [Task<Void, Never>] = []
        prefetchLock.lock()
        for vPage in virtualPages {
            let key = imageCacheKeyString(for: vPage, autoCrop: autoCrop)
            guard !protected.contains(key) else { continue }
            if let entry = prefetchTasks.removeValue(forKey: key) {
                toCancel.append(entry.task)
            }
        }
        prefetchLock.unlock()
        toCancel.forEach { $0.cancel() }
    }

    func prefetchAround(
        virtualIndex: Int,
        in pages: [VirtualComicPage],
        autoCrop: Bool
    ) {
        let visible = pages.indices.contains(virtualIndex) ? [pages[virtualIndex]] : []
        updateReadingFocus(
            virtualIndex: virtualIndex,
            in: pages,
            visiblePages: visible,
            autoCrop: autoCrop
        )
    }

    private func removePrefetchTask(forKey key: String, id: UUID) {
        prefetchLock.lock()
        if prefetchTasks[key]?.id == id {
            prefetchTasks.removeValue(forKey: key)
        }
        prefetchLock.unlock()
    }

    private func cancelAndClearPrefetchTasks() {
        prefetchLock.lock()
        let tasksToCancel = prefetchTasks.values.map(\.task)
        prefetchTasks.removeAll()
        prefetchLock.unlock()
        tasksToCancel.forEach { $0.cancel() }

        inFlightLock.lock()
        let inFlightToCancel = inFlightLoads.values.map(\.task)
        inFlightLoads.removeAll()
        inFlightLock.unlock()
        inFlightToCancel.forEach { $0.cancel() }
    }

    func handleMemoryWarning() {
        prefetchLock.lock()
        let prefetchToCancel = prefetchTasks.values.map(\.task)
        prefetchTasks.removeAll()
        prefetchLock.unlock()
        prefetchToCancel.forEach { $0.cancel() }

        thumbCache.removeAllObjects()
        cache.removeAllObjects()
        segmentCache.removeAllObjects()

        // Re-populate only currently visible pages so off-screen memory is freed without blanking the viewport.
        protectedCacheLock.lock()
        let keep = protectedVisibleBoxes
        protectedCacheLock.unlock()
        for (key, box) in keep {
            segmentCache.setObject(box, forKey: key as NSString, cost: box.pixelCost)
            if let rep = box.segments.first {
                let repCost = Int(rep.size.width * rep.size.height * rep.scale * rep.scale * 4)
                cache.setObject(rep, forKey: key as NSString, cost: max(1, repCost))
            }
        }
    }

    func clearCaches() {
        backgroundIndexTask?.cancel()
        backgroundIndexTask = nil
        protectedCacheLock.lock()
        protectedVisibleKeys.removeAll()
        protectedVisibleBoxes.removeAll()
        protectedCacheLock.unlock()
        cache.removeAllObjects()
        segmentCache.removeAllObjects()
        thumbCache.removeAllObjects()
        cancelAndClearPrefetchTasks()
    }

    // MARK: - Physical Decoding

    private func readZipEntryData(archive: ZipArchive, entry: ZipEntry) -> Data? {
        zipReadLock.lock()
        defer { zipReadLock.unlock() }
        if zipFileHandle == nil {
            zipFileHandle = try? FileHandle(forReadingFrom: archive.url)
        }
        if let handle = zipFileHandle {
            if let data = try? archive.readData(for: entry, using: handle) {
                return data
            }
            try? handle.close()
            zipFileHandle = nil
        }
        return try? archive.readData(for: entry)
    }

    private static func orientedSize(from props: [CFString: Any]) -> CGSize? {
        guard let rawW = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let rawH = props[kCGImagePropertyPixelHeight] as? CGFloat else {
            return nil
        }
        let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let isRotated = (5...8).contains(orientation)
        return isRotated ? CGSize(width: rawH, height: rawW) : CGSize(width: rawW, height: rawH)
    }

    private func physicalImageSize(at index: Int) -> CGSize? {
        sizeCacheLock.lock()
        if let existing = physicalSizes[index] {
            sizeCacheLock.unlock()
            return existing
        }
        sizeCacheLock.unlock()

        var size: CGSize?
        switch source {
        case .zip(let archive, let entries):
            guard index >= 0 && index < entries.count else { return nil }
            if let data = readZipEntryData(archive: archive, entry: entries[index]),
               let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
                size = Self.orientedSize(from: props)
            }
        case .folder(let files):
            guard index >= 0 && index < files.count else { return nil }
            if let imageSource = CGImageSourceCreateWithURL(files[index] as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] {
                size = Self.orientedSize(from: props)
            }
        }

        if let size {
            sizeCacheLock.lock()
            physicalSizes[index] = size
            sizeCacheLock.unlock()
        }
        return size
    }

    private func decodePhysicalImage(
        at index: Int,
        maxDimension: CGFloat,
        landscapeMaxDimension: CGFloat? = nil
    ) -> UIImage? {
        switch source {
        case .zip(let archive, let entries):
            guard index >= 0 && index < entries.count else { return nil }
            guard let data = readZipEntryData(archive: archive, entry: entries[index]) else { return nil }
            return Self.downsample(data: data, maxDimension: maxDimension, landscapeMaxDimension: landscapeMaxDimension)

        case .folder(let files):
            guard index >= 0 && index < files.count else { return nil }
            return Self.downsample(url: files[index], maxDimension: maxDimension, landscapeMaxDimension: landscapeMaxDimension)
        }
    }

    // MARK: - Long-Strip Clarity & Segmentation

    static func isLongStrip(width: CGFloat, height: CGFloat) -> Bool {
        width > 0 && height > 0 && (height / width) >= 2.5 && height > 2600
    }

    static func resolvedDecodeMaxDimension(
        pixelWidth: CGFloat,
        pixelHeight: CGFloat,
        half: ComicPageHalf,
        targetScreenWidthPixels: CGFloat = 1290
    ) -> CGFloat {
        guard pixelWidth > 0, pixelHeight > 0 else {
            return (half != .full) ? 3600 : 2600
        }
        if half == .full && isLongStrip(width: pixelWidth, height: pixelHeight) {
            let targetWidth = min(pixelWidth, max(1200, min(1600, targetScreenWidthPixels)))
            let scale = targetWidth / pixelWidth
            var targetHeight = pixelHeight * scale
            let maxPixels: CGFloat = 28_000_000
            if targetWidth * targetHeight > maxPixels {
                let ratio = sqrt(maxPixels / (targetWidth * targetHeight))
                targetHeight *= ratio
            }
            return max(2600, ceil(targetHeight))
        }
        if half != .full {
            return min(max(pixelWidth, pixelHeight), 3600)
        }
        return 2600
    }

    static func sliceIntoVerticalSegments(_ image: UIImage, maxSegmentHeight: Int = 2048) -> [UIImage] {
        guard maxSegmentHeight > 0, let cg = image.cgImage, cg.height > maxSegmentHeight else {
            return [image]
        }
        var segments: [UIImage] = []
        var y = 0
        while y < cg.height {
            let h = min(maxSegmentHeight, cg.height - y)
            let rect = CGRect(x: 0, y: y, width: cg.width, height: h)
            if let slice = cg.cropping(to: rect) {
                segments.append(UIImage(cgImage: slice, scale: image.scale, orientation: image.imageOrientation))
            }
            y += h
        }
        return segments.isEmpty ? [image] : segments
    }

    // MARK: - Image Processing Helpers

    static func collectImageURLs(in folderURL: URL) -> [URL] {
        let exts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "avif"]
        var urls: [URL] = []
        if let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let ext = fileURL.pathExtension.lowercased()
                if exts.contains(ext) && !fileURL.lastPathComponent.hasPrefix("._") {
                    urls.append(fileURL)
                }
            }
        }
        return urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func downsample(
        data: Data,
        maxDimension: CGFloat,
        landscapeMaxDimension: CGFloat? = nil
    ) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return downsample(
            source: source,
            maxDimension: maxDimension,
            landscapeMaxDimension: landscapeMaxDimension
        ) ?? UIImage(data: data)
    }

    static func downsample(
        url: URL,
        maxDimension: CGFloat,
        landscapeMaxDimension: CGFloat? = nil
    ) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return UIImage(contentsOfFile: url.path)
        }
        return downsample(
            source: source,
            maxDimension: maxDimension,
            landscapeMaxDimension: landscapeMaxDimension
        ) ?? UIImage(contentsOfFile: url.path)
    }

    private static func downsample(
        source: CGImageSource,
        maxDimension: CGFloat,
        landscapeMaxDimension: CGFloat? = nil
    ) -> UIImage? {
        var resolvedMaxDimension = maxDimension
        if let landscapeMaxDimension,
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = props[kCGImagePropertyPixelHeight] as? CGFloat {
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            let isRotated90Or270 = (5...8).contains(orientation)
            let orientedWidth = isRotated90Or270 ? height : width
            let orientedHeight = isRotated90Or270 ? width : height
            if orientedWidth > orientedHeight {
                resolvedMaxDimension = landscapeMaxDimension
            }
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: resolvedMaxDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    static func cropHalf(image: UIImage, half: ComicPageHalf) -> UIImage {
        guard half != .full, let cg = image.cgImage else { return image }
        let w = cg.width
        let h = cg.height
        let rect: CGRect
        if half == .left {
            rect = CGRect(x: 0, y: 0, width: w / 2, height: h)
        } else {
            rect = CGRect(x: w / 2, y: 0, width: w - (w / 2), height: h)
        }
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    /// Detects and trims uniform white or black borders conservatively (max 18% per edge).
    static func smartCropMargins(image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let origW = cg.width
        let origH = cg.height
        guard origW >= 80, origH >= 80 else { return image }

        let sampleW = 160
        let sampleH = max(80, Int(Double(sampleW) * Double(origH) / Double(origW)))
        let bytesPerRow = sampleW * 4
        var pixels = [UInt8](repeating: 0, count: sampleH * bytesPerRow)

        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        func isUniformRow(_ y: Int) -> Bool {
            var whiteCount = 0
            var blackCount = 0
            let rowOffset = y * bytesPerRow
            for x in 0..<sampleW {
                let i = rowOffset + x * 4
                let luma = (Int(pixels[i]) * 299 + Int(pixels[i + 1]) * 587 + Int(pixels[i + 2]) * 114) / 1000
                if luma >= 242 { whiteCount += 1 }
                else if luma <= 14 { blackCount += 1 }
            }
            let threshold = Int(Double(sampleW) * 0.96)
            return whiteCount >= threshold || blackCount >= threshold
        }

        func isUniformCol(_ x: Int, top: Int, bottom: Int) -> Bool {
            let span = max(1, bottom - top + 1)
            var whiteCount = 0
            var blackCount = 0
            for y in top...bottom {
                let i = y * bytesPerRow + x * 4
                let luma = (Int(pixels[i]) * 299 + Int(pixels[i + 1]) * 587 + Int(pixels[i + 2]) * 114) / 1000
                if luma >= 242 { whiteCount += 1 }
                else if luma <= 14 { blackCount += 1 }
            }
            let threshold = Int(Double(span) * 0.96)
            return whiteCount >= threshold || blackCount >= threshold
        }

        let maxCropY = Int(Double(sampleH) * 0.18)
        let maxCropX = Int(Double(sampleW) * 0.18)

        var top = 0
        while top < maxCropY && isUniformRow(top) { top += 1 }

        var bottom = sampleH - 1
        while bottom > (sampleH - 1 - maxCropY) && bottom > top + 20 && isUniformRow(bottom) { bottom -= 1 }

        var left = 0
        while left < maxCropX && isUniformCol(left, top: top, bottom: bottom) { left += 1 }

        var right = sampleW - 1
        while right > (sampleW - 1 - maxCropX) && right > left + 20 && isUniformCol(right, top: top, bottom: bottom) { right -= 1 }

        guard top > 1 || left > 1 || right < sampleW - 2 || bottom < sampleH - 2 else {
            return image
        }

        let normX = CGFloat(left) / CGFloat(sampleW)
        let normY = CGFloat(top) / CGFloat(sampleH)
        let normW = CGFloat(right - left + 1) / CGFloat(sampleW)
        let normH = CGFloat(bottom - top + 1) / CGFloat(sampleH)

        let cropRect = CGRect(
            x: floor(normX * CGFloat(origW)),
            y: floor(normY * CGFloat(origH)),
            width: ceil(normW * CGFloat(origW)),
            height: ceil(normH * CGFloat(origH))
        ).intersection(CGRect(x: 0, y: 0, width: origW, height: origH))

        guard cropRect.width > 40, cropRect.height > 40, let cropped = cg.cropping(to: cropRect) else {
            return image
        }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
}
