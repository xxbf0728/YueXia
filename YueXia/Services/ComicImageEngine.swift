import Foundation
import UIKit
import PDFKit
import CoreGraphics
import ImageIO

enum ComicPageHalf: String, Hashable {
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

    var id: String {
        "\(physicalPageIndex)_\(half.suffix)"
    }
}

enum ComicSourceKind {
    case zip(archive: ZipArchive, entries: [ZipEntry])
    case folder(files: [URL])
    case pdf(document: PDFDocument)
}

final class ComicImageEngine {
    private let bookId: UUID
    private let source: ComicSourceKind
    private let cache = NSCache<NSString, UIImage>()
    private let thumbCache = NSCache<NSString, UIImage>()
    private let sizeCacheLock = NSLock()
    private let zipReadLock = NSLock()
    private let pdfReadLock = NSLock()
    private let prefetchLock = NSLock()
    private let inFlightLock = NSLock()
    private var physicalSizes: [Int: CGSize] = [:]
    private var prefetchTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var inFlightLoads: [String: (id: UUID, task: Task<UIImage?, Never>)] = [:]
    private var memoryWarningObserver: NSObjectProtocol?

    let physicalPageCount: Int

    init(book: BookItem, fileURL: URL) throws {
        self.bookId = book.id
        cache.totalCostLimit = 180 * 1024 * 1024 // ~180 MB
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
        case .pdf:
            guard let doc = PDFDocument(url: fileURL) else {
                throw NSError(domain: "YueXia.Comic", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法打开 PDF 文件"])
            }
            self.source = .pdf(document: doc)
            self.physicalPageCount = doc.pageCount
        default:
            throw NSError(domain: "YueXia.Comic", code: -2, userInfo: [NSLocalizedDescriptionKey: "不支持作为漫画打开的格式"])
        }

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearCaches()
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        cancelAndClearPrefetchTasks()
    }

    func buildVirtualPages(
        splitDoublePages: Bool,
        direction: ComicReadingDirection,
        isPortrait: Bool
    ) async -> [VirtualComicPage] {
        guard physicalPageCount > 0 else { return [] }
        let shouldSplit = splitDoublePages && isPortrait && direction != .verticalWebtoon
        if !shouldSplit {
            return (0..<physicalPageCount).map {
                VirtualComicPage(index: $0, physicalPageIndex: $0, half: .full)
            }
        }

        // Probe dimensions on background actor/queue
        let sizes = await Task.detached(priority: .userInitiated) { [weak self] () -> [Int: CGSize] in
            guard let self else { return [:] }
            var map: [Int: CGSize] = [:]
            for idx in 0..<self.physicalPageCount {
                if let size = self.physicalImageSize(at: idx) {
                    map[idx] = size
                }
            }
            return map
        }.value

        var result: [VirtualComicPage] = []
        for idx in 0..<physicalPageCount {
            if let size = sizes[idx], size.height > 0, (size.width / size.height) > 1.18 {
                let firstHalf: ComicPageHalf = (direction == .rightToLeft) ? .right : .left
                let secondHalf: ComicPageHalf = (direction == .rightToLeft) ? .left : .right
                result.append(VirtualComicPage(index: result.count, physicalPageIndex: idx, half: firstHalf))
                result.append(VirtualComicPage(index: result.count, physicalPageIndex: idx, half: secondHalf))
            } else {
                result.append(VirtualComicPage(index: result.count, physicalPageIndex: idx, half: .full))
            }
        }
        return result
    }

    private func imageCacheKeyString(for virtualPage: VirtualComicPage, autoCrop: Bool) -> String {
        "\(bookId.uuidString)_\(virtualPage.physicalPageIndex)_\(virtualPage.half.suffix)_\(autoCrop ? 1 : 0)"
    }

    private func imageCacheKey(for virtualPage: VirtualComicPage, autoCrop: Bool) -> NSString {
        imageCacheKeyString(for: virtualPage, autoCrop: autoCrop) as NSString
    }

    func cachedImage(for virtualPage: VirtualComicPage, autoCrop: Bool = false) -> UIImage? {
        cache.object(forKey: imageCacheKey(for: virtualPage, autoCrop: autoCrop))
    }

    func loadImage(
        for virtualPage: VirtualComicPage,
        autoCrop: Bool
    ) async -> UIImage? {
        let keyString = imageCacheKeyString(for: virtualPage, autoCrop: autoCrop)
        let key = keyString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        inFlightLock.lock()
        if let cached = cache.object(forKey: key) {
            inFlightLock.unlock()
            return cached
        }
        if let existing = inFlightLoads[keyString] {
            inFlightLock.unlock()
            return await existing.task.value
        }

        let taskId = UUID()
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
            guard let self else { return nil }
            defer {
                self.removeInFlightLoad(forKey: keyString, id: taskId)
            }
            guard !Task.isCancelled else { return nil }
            guard var image = self.decodePhysicalImage(at: virtualPage.physicalPageIndex, maxDimension: 2600) else {
                return nil
            }

            if virtualPage.half != .full {
                image = Self.cropHalf(image: image, half: virtualPage.half)
            }
            if autoCrop {
                image = Self.smartCropMargins(image: image)
            }

            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            self.cache.setObject(image, forKey: keyString as NSString, cost: max(1, cost))
            return image
        }
        inFlightLoads[keyString] = (id: taskId, task: task)
        inFlightLock.unlock()

        return await task.value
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

    func prefetchAround(
        virtualIndex: Int,
        in pages: [VirtualComicPage],
        autoCrop: Bool
    ) {
        let offsets = [-2, -1, 1, 2, 3, 4]
        for offset in offsets {
            let target = virtualIndex + offset
            guard target >= 0 && target < pages.count else { continue }
            let vPage = pages[target]
            if cachedImage(for: vPage, autoCrop: autoCrop) != nil { continue }
            let taskKey = "\(vPage.id)_\(autoCrop)"

            prefetchLock.lock()
            if prefetchTasks[taskKey] != nil {
                prefetchLock.unlock()
                continue
            }
            let taskId = UUID()
            let task = Task.detached(priority: .utility) { [weak self] in
                defer {
                    self?.removePrefetchTask(forKey: taskKey, id: taskId)
                }
                guard !Task.isCancelled else { return }
                _ = await self?.loadImage(for: vPage, autoCrop: autoCrop)
            }
            prefetchTasks[taskKey] = (id: taskId, task: task)
            prefetchLock.unlock()
        }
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

    func clearCaches() {
        cache.removeAllObjects()
        thumbCache.removeAllObjects()
        cancelAndClearPrefetchTasks()
    }

    // MARK: - Physical Decoding

    private func readZipEntryData(archive: ZipArchive, entry: ZipEntry) -> Data? {
        zipReadLock.lock()
        defer { zipReadLock.unlock() }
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
        case .pdf(let doc):
            pdfReadLock.lock()
            if let page = doc.page(at: index) {
                let bounds = page.bounds(for: .mediaBox)
                size = bounds.size
            }
            pdfReadLock.unlock()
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

        case .pdf(let doc):
            pdfReadLock.lock()
            defer { pdfReadLock.unlock() }
            guard let page = doc.page(at: index) else { return nil }
            let box = page.bounds(for: .mediaBox)
            let effectiveMaxDimension = (landscapeMaxDimension != nil && box.width > box.height)
                ? (landscapeMaxDimension ?? maxDimension)
                : maxDimension
            let maxSide = max(box.width, box.height, 1)
            let scale = min(2.4, effectiveMaxDimension / maxSide)
            let targetSize = CGSize(width: max(1, box.width * scale), height: max(1, box.height * scale))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            return renderer.image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: targetSize))
                ctx.cgContext.translateBy(x: 0, y: targetSize.height)
                ctx.cgContext.scaleBy(x: scale, y: -scale)
                page.draw(with: .mediaBox, to: ctx.cgContext)
            }
        }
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
