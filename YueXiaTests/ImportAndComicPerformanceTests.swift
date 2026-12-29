import XCTest
import UIKit
@testable import YueXia

final class ImportAndComicPerformanceTests: XCTestCase {
    private func sandbox() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makeSolidPNG(width: Int, height: Int, color: UIColor = .white) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    @MainActor
    func testEqualByteCountEditUpdatesDuplicateDetectionAfterReopen() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        let source = root.appendingPathComponent("同名小说.txt")
        let original = Data("第一章 清晨\n我在成都看日出。".utf8)
        let edited = Data("第一章 清晨\n我在成都看日落。".utf8)
        XCTAssertEqual(original.count, edited.count)
        try original.write(to: source)
        let imported = await store.importURL(source)
        var book = try XCTUnwrap(imported)
        let stored = store.fileURL(for: book)
        try edited.write(to: stored, options: .atomic)
        EditedTextMetadata(data: edited, encodingRaw: String.Encoding.utf8.rawValue).apply(to: &book)
        XCTAssertNotEqual(book.contentHash, imported?.contentHash)
        XCTAssertEqual(book.contentHash, LibraryStore.computeContentHash(for: stored, isDirectory: false))
        store.books[0] = book
        XCTAssertTrue(store.commitDatabase())

        let reopened = LibraryStore(storageRoot: root)
        let oldMatch = await reopened.findDuplicateAsync(for: source)
        XCTAssertEqual(oldMatch?.reason, .sameNameDifferentContent)
        try edited.write(to: source)
        let newMatch = await reopened.findDuplicateAsync(for: source)
        XCTAssertEqual(newMatch?.reason, .identicalContent)
    }

    @MainActor
    func testContentHashDeduplicationDistinguishesSameNameSameSizeDifferentContent() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)

        let firstURL = root.appendingPathComponent("测试小说.txt")
        let firstData = Data("第一章 开端\n内容版本AAAAA。".utf8)
        try firstData.write(to: firstURL)

        let imported = await store.importURL(firstURL)
        let book = try XCTUnwrap(imported)
        XCTAssertNotNil(book.contentHash)

        // Different file name, identical content -> identicalContent (auto-skip)
        let renamedCopyURL = root.appendingPathComponent("完全一样副本.txt")
        try firstData.write(to: renamedCopyURL)
        let identicalMatch = await store.findDuplicateAsync(for: renamedCopyURL)
        XCTAssertEqual(identicalMatch?.reason, .identicalContent)
        XCTAssertEqual(identicalMatch?.existingBook.id, book.id)

        // Same file name AND exact same byte size, but different content -> sameNameDifferentContent (must NOT auto-skip)
        let sameNameDiffContentURL = root.appendingPathComponent("测试小说.txt")
        let secondData = Data("第一章 开端\n内容版本BBBBB。".utf8)
        XCTAssertEqual(firstData.count, secondData.count)
        try secondData.write(to: sameNameDiffContentURL)
        let diffMatch = await store.findDuplicateAsync(for: sameNameDiffContentURL)
        XCTAssertEqual(diffMatch?.reason, .sameNameDifferentContent)
        XCTAssertEqual(diffMatch?.existingBook.id, book.id)

        // Legacy book without stored contentHash lazily computes & backfills hash
        if let idx = store.books.firstIndex(where: { $0.id == book.id }) {
            store.books[idx].contentHash = nil
        }
        let legacyMatch = await store.findDuplicateAsync(for: renamedCopyURL)
        XCTAssertEqual(legacyMatch?.reason, .identicalContent)
        XCTAssertEqual(store.books.first(where: { $0.id == book.id })?.contentHash, book.contentHash)
    }

    @MainActor
    func testFolderContentHashDetectsChangedPage() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        store.preferences.comicCompressionMode = .off

        let folderA = root.appendingPathComponent("示例图集", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try makeSolidPNG(width: 12, height: 16, color: .white).write(to: folderA.appendingPathComponent("01.png"))
        try makeSolidPNG(width: 12, height: 16, color: .black).write(to: folderA.appendingPathComponent("02.png"))

        let imported = await store.importURL(folderA)
        let book = try XCTUnwrap(imported)
        XCTAssertEqual(book.format, .folder)
        XCTAssertNotNil(book.contentHash)

        // Identical folder contents -> identicalContent
        let matchSame = await store.findDuplicateAsync(for: folderA)
        XCTAssertEqual(matchSame?.reason, .identicalContent)

        // Modify page 2 -> sameNameDifferentContent
        try makeSolidPNG(width: 12, height: 16, color: .red).write(to: folderA.appendingPathComponent("02.png"))
        let matchChanged = await store.findDuplicateAsync(for: folderA)
        XCTAssertEqual(matchChanged?.reason, .sameNameDifferentContent)
    }

    func testZipArchiveReadDataEnforcesCRC32Integrity() throws {
        let root = try sandbox()
        let zipURL = root.appendingPathComponent("crc_check.cbz")
        let payload = makeSolidPNG(width: 16, height: 16, color: .blue)
        let writer = try StoreZipWriter(destinationURL: zipURL)
        try writer.addEntry(name: "01.png", data: payload)
        try writer.finish()

        let validArchive = try ZipArchive(url: zipURL)
        let entry = try XCTUnwrap(validArchive.sortedImageEntries().first)
        XCTAssertEqual(try validArchive.readData(for: entry), payload)

        // Corrupt a byte inside the stored payload without changing central directory CRC32.
        var raw = try Data(contentsOf: zipURL)
        let payloadOffset = Int(entry.localHeaderOffset) + 30 + entry.name.utf8.count
        XCTAssertTrue(payloadOffset < raw.count)
        raw[payloadOffset] ^= 0xFF
        try raw.write(to: zipURL)

        let corruptedArchive = try ZipArchive(url: zipURL)
        let corruptedEntry = try XCTUnwrap(corruptedArchive.sortedImageEntries().first)
        XCTAssertThrowsError(try corruptedArchive.readData(for: corruptedEntry))
    }

    func testLongStripDecodeMaxDimensionAndSegmentation() throws {
        XCTAssertTrue(ComicImageEngine.isLongStrip(width: 1200, height: 12000))
        XCTAssertFalse(ComicImageEngine.isLongStrip(width: 1200, height: 1800))

        // 1200 x 12000 long strip must retain full width instead of shrinking to 260 x 2600.
        XCTAssertEqual(
            ComicImageEngine.resolvedDecodeMaxDimension(
                pixelWidth: 1200,
                pixelHeight: 12000,
                half: .full,
                targetScreenWidthPixels: 1290
            ),
            12000
        )
        // Normal portrait page caps at 2600.
        XCTAssertEqual(
            ComicImageEngine.resolvedDecodeMaxDimension(pixelWidth: 2000, pixelHeight: 3000, half: .full),
            2600
        )
        // Split half of wide spread allows up to 3600 so each half stays crisp.
        XCTAssertEqual(
            ComicImageEngine.resolvedDecodeMaxDimension(pixelWidth: 3200, pixelHeight: 2200, half: .left),
            3200
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let tallImage = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 4500), format: format).image { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 4500))
        }
        let segments = ComicImageEngine.sliceIntoVerticalSegments(tallImage, maxSegmentHeight: 2048)
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments.map { $0.cgImage?.height ?? 0 }, [2048, 2048, 404])
        XCTAssertTrue(segments.allSatisfy { ($0.cgImage?.width ?? 0) == 120 })
    }

    func testComicSizeIndexColdOpenFirstScreenAndReopenCacheAndInvalidation() async throws {
        let root = try sandbox()
        let cacheDir = root.appendingPathComponent("SizeIndexCache", isDirectory: true)
        let cbzURL = root.appendingPathComponent("long_comic.cbz")

        let portraitPNG = makeSolidPNG(width: 16, height: 24, color: .white)
        let widePNG = makeSolidPNG(width: 32, height: 16, color: .gray)

        let writer = try StoreZipWriter(destinationURL: cbzURL)
        for i in 0..<30 {
            let name = String(format: "%03d.png", i)
            try writer.addEntry(name: name, data: (i == 25) ? widePNG : portraitPNG)
        }
        try writer.finish()

        let book = BookItem(
            title: "长漫性能测试",
            format: .cbz,
            relativePath: "漫画/Files/long_comic.cbz",
            totalUnits: 30
        )

        let engine = try ComicImageEngine(book: book, fileURL: cbzURL, sizeIndexCacheDirectory: cacheDir)
        XCTAssertFalse(engine.isSizeIndexComplete)

        // Cold open with priority anchor 0 must NOT scan all 30 pages before rendering first screen.
        let initialPages = await engine.buildVirtualPages(
            splitDoublePages: true,
            direction: .rightToLeft,
            isPortrait: true,
            detectWideSpreads: false,
            priorityAnchorPage: 0
        )
        XCTAssertEqual(initialPages.count, 30)
        XCTAssertLessThan(engine.cachedSizeCount, 30)

        // Background index completes all 30 pages, discovers wide page 25, and persists cache.
        let discoveredWide = await engine.completeSizeIndex(priorityAnchorPage: 0)
        XCTAssertTrue(discoveredWide)
        XCTAssertTrue(engine.isSizeIndexComplete)
        XCTAssertEqual(engine.cachedSizeCount, 30)

        // Reopen hits persisted size index immediately without rescanning any image headers.
        let reopened = try ComicImageEngine(book: book, fileURL: cbzURL, sizeIndexCacheDirectory: cacheDir)
        XCTAssertTrue(reopened.isSizeIndexComplete)
        XCTAssertEqual(reopened.cachedSizeCount, 30)
        let reopenedPages = await reopened.buildVirtualPages(
            splitDoublePages: true,
            direction: .rightToLeft,
            isPortrait: true,
            detectWideSpreads: false,
            priorityAnchorPage: 0
        )
        XCTAssertEqual(reopenedPages.count, 31) // page 25 split into 2 halves

        let ratio25 = reopened.cachedAspectRatio(for: VirtualComicPage(index: 0, physicalPageIndex: 25, half: .full))
        XCTAssertEqual(ratio25 ?? 0, 0.5, accuracy: 0.01)

        // Modifying the source archive invalidates the persisted size index via fingerprint mismatch.
        let writer2 = try StoreZipWriter(destinationURL: cbzURL)
        for i in 0..<28 {
            try writer2.addEntry(name: String(format: "%03d.png", i), data: portraitPNG)
        }
        try writer2.finish()

        let reopenedAfterChange = try ComicImageEngine(book: book, fileURL: cbzURL, sizeIndexCacheDirectory: cacheDir)
        XCTAssertFalse(reopenedAfterChange.isSizeIndexComplete)
        XCTAssertEqual(reopenedAfterChange.cachedSizeCount, 0)
    }

    func testLongStripCacheAlwaysReturnsAWholePageOrAMiss() async throws {
        let root = try sandbox()
        let folder = root.appendingPathComponent("strip", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeSolidPNG(width: 120, height: 4500).write(to: folder.appendingPathComponent("1.png"))
        let book = BookItem(title: "条漫", format: .folder, relativePath: "strip", totalUnits: 1)
        let engine = try ComicImageEngine(book: book, fileURL: folder, sizeIndexCacheDirectory: root)
        let page = VirtualComicPage(index: 0, physicalPageIndex: 0, half: .full)
        let expected = [2048, 2048, 404]
        let initial = await engine.loadPageSegments(for: page, autoCrop: false)
        XCTAssertEqual(initial?.compactMap { $0.cgImage?.height }, expected)
        let preview = try XCTUnwrap(engine.cachedImage(for: page))
        XCTAssertEqual(preview.cgImage?.height, 2048)

        engine.updateReadingFocus(virtualIndex: 0, in: [page], visiblePages: [page], autoCrop: false)
        engine.handleMemoryWarning()
        XCTAssertEqual(engine.cachedSegments(for: page)?.compactMap { $0.cgImage?.height }, expected)

        engine.updateReadingFocus(virtualIndex: 0, in: [page], visiblePages: [], autoCrop: false)
        engine.handleMemoryWarning()
        XCTAssertNil(engine.cachedSegments(for: page))
        XCTAssertNil(engine.cachedImage(for: page))
        let reloaded = await engine.loadPageSegments(for: page, autoCrop: false)
        XCTAssertEqual(reloaded?.compactMap { $0.cgImage?.height }, expected)
    }

    func testMemoryWarningKeepsVisiblePageAndReleasesOffscreenPages() async throws {
        let root = try sandbox()
        let cacheDir = root.appendingPathComponent("MemCache", isDirectory: true)
        let cbzURL = root.appendingPathComponent("mem_comic.cbz")
        let png = makeSolidPNG(width: 24, height: 32, color: .cyan)

        let writer = try StoreZipWriter(destinationURL: cbzURL)
        for i in 0..<6 {
            try writer.addEntry(name: String(format: "%02d.png", i), data: png)
        }
        try writer.finish()

        let book = BookItem(
            title: "内存测试",
            format: .cbz,
            relativePath: "漫画/Files/mem_comic.cbz",
            totalUnits: 6
        )

        let engine = try ComicImageEngine(book: book, fileURL: cbzURL, sizeIndexCacheDirectory: cacheDir)
        let pages = (0..<6).map { VirtualComicPage(index: $0, physicalPageIndex: $0, half: .full) }

        let loaded0 = await engine.loadPageSegments(for: pages[0], autoCrop: false)
        let loaded4 = await engine.loadPageSegments(for: pages[4], autoCrop: false)
        XCTAssertNotNil(loaded0)
        XCTAssertNotNil(loaded4)

        engine.updateReadingFocus(
            virtualIndex: 0,
            in: pages,
            visiblePages: [pages[0]],
            autoCrop: false
        )
        engine.handleMemoryWarning()

        XCTAssertNotNil(engine.cachedSegments(for: pages[0], autoCrop: false))
        XCTAssertNil(engine.cachedSegments(for: pages[4], autoCrop: false))
    }
}
