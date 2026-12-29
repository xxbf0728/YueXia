import Compression
import XCTest
import UIKit
@testable import YueXia

final class LibrarySafetyTests: XCTestCase {
    private func sandbox() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor
    func testUnreadableIndexesNeverBecomeAnEmptyLibrary() async throws {
        let root = try sandbox()
        let index = root.appendingPathComponent("database.json")
        let backup = index.appendingPathExtension("bak")
        try Data("bad".utf8).write(to: index)
        try Data("bad2".utf8).write(to: backup)
        let store = LibraryStore(storageRoot: root)
        XCTAssertTrue(store.libraryUnavailable)
        store.saveDatabase()
        store.flushPendingSave()
        XCTAssertEqual(try Data(contentsOf: index), Data("bad".utf8))
        XCTAssertEqual(try Data(contentsOf: backup), Data("bad2".utf8))
        try store.encoder.encode(LibraryDatabase()).write(to: backup)
        store.openLibrary()
        XCTAssertFalse(store.libraryUnavailable)
        XCTAssertEqual(try Data(contentsOf: index), try Data(contentsOf: backup))
    }

    @MainActor
    func testLegacyIndexIsNotRemovedWhenDestinationIsUnwritable() async throws {
        let root = try sandbox()
        let legacy = root.appendingPathComponent("Library/database.json")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(LibraryDatabase()).write(to: legacy)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("database.json"), withIntermediateDirectories: true)
        let store = LibraryStore(storageRoot: root)
        XCTAssertTrue(store.libraryUnavailable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
    }

    @MainActor
    func testFailedReplacementAndDeletionKeepTheOriginal() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        XCTAssertFalse(store.libraryUnavailable)
        let source = root.appendingPathComponent("测试.txt")
        let original = Data("第一章 开始\n这是正文。\n第二章 后续\n更多正文。".utf8)
        try original.write(to: source)
        let imported = await store.importURL(source)
        let book = try XCTUnwrap(imported)
        let file = store.fileURL(for: book)
        store.updateProgress(bookId: book.id, progress: 0.5, charOffset: 3)
        store.flushPendingSave()

        let zip = root.appendingPathComponent("无图.zip")
        let writer = try StoreZipWriter(destinationURL: zip)
        try writer.addEntry(name: "readme.txt", data: original)
        try writer.finish()
        let rejected = await store.replaceBook(book, with: zip, preserveProgress: true, updateMetadata: false)
        XCTAssertNil(rejected)
        let emptyImport = await store.importURL(zip)
        XCTAssertNil(emptyImport)
        XCTAssertEqual(store.books.first?.currentCharOffset, 3)
        XCTAssertEqual(try Data(contentsOf: file), original)

        // Make the index destination unwritable without filling the device.
        try FileManager.default.removeItem(at: store.databaseURL)
        try FileManager.default.createDirectory(at: store.databaseURL, withIntermediateDirectories: true)
        try Data("第一章 新内容\n测试替换。".utf8).write(to: source)
        let replacement = await store.replaceBook(book, with: source, preserveProgress: false, updateMetadata: true)
        XCTAssertNil(replacement)
        XCTAssertFalse(store.deleteBooks([book]))
        XCTAssertEqual(store.books.first?.progress, 0.5)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertNotNil(store.loadCachedChapters(for: book))
    }

    @MainActor
    func testRenamePreservesOriginalAndCoverWhenIndexWriteFails() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        let source = root.appendingPathComponent("原书.txt")
        let data = Data("第一章 开始\n保留原书。".utf8)
        try data.write(to: source)
        let imported = await store.importURL(source)
        var book = try XCTUnwrap(imported)
        let original = store.fileURL(for: book)
        let directory = original.deletingLastPathComponent()
        let fm = FileManager.default
        let before = try fm.contentsOfDirectory(atPath: directory.path)
        let cover = BookStorageCategory.novel.coversURL(in: root).appendingPathComponent("old.jpg")
        try Data([1, 2, 3]).write(to: cover)
        book.coverImageName = "小说/Covers/old.jpg"
        store.books[0] = book
        XCTAssertTrue(store.commitDatabase())

        // Simulate a failed atomic write without filling the device.
        let savedIndex = try Data(contentsOf: store.databaseURL)
        try fm.removeItem(at: store.databaseURL)
        try fm.createDirectory(at: store.databaseURL, withIntermediateDirectories: true)
        var draft = book
        draft.title = "新书"
        draft.coverImageName = nil
        store.updateBook(draft)
        XCTAssertNotNil(store.storageError)
        XCTAssertEqual(store.books.first, book)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), before)
        XCTAssertEqual(try Data(contentsOf: original), data)
        XCTAssertTrue(fm.fileExists(atPath: cover.path))
        try fm.removeItem(at: store.databaseURL)
        try savedIndex.write(to: store.databaseURL)
        let reopened = LibraryStore(storageRoot: root)
        XCTAssertEqual(reopened.books.first?.relativePath, book.relativePath)
        XCTAssertEqual(reopened.books.first?.coverImageName, book.coverImageName)
    }

    @MainActor
    func testRenameCommitsUniquePathWithoutOverwritingAnotherFile() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        let source = root.appendingPathComponent("旧名.txt")
        let data = Data("第一章 开始\n正文。".utf8)
        try data.write(to: source)
        let imported = await store.importURL(source)
        var draft = try XCTUnwrap(imported)
        let original = store.fileURL(for: draft)
        draft.title = "新名"
        let name = store.expectedFormattedFileName(for: draft, currentURL: original)
        let other = original.deletingLastPathComponent().appendingPathComponent(name)
        let otherData = Data("已有文件".utf8)
        try otherData.write(to: other)
        store.updateBook(draft)
        XCTAssertNil(store.storageError)

        let reopened = LibraryStore(storageRoot: root)
        let renamed = try XCTUnwrap(reopened.books.first)
        XCTAssertEqual(renamed.title, draft.title)
        XCTAssertEqual(renamed.id, draft.id)
        XCTAssertNotEqual(renamed.relativePath, draft.relativePath)
        XCTAssertEqual(try Data(contentsOf: reopened.fileURL(for: renamed)), data)
        XCTAssertEqual(try Data(contentsOf: other), otherData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }

    @MainActor
    func testStagingFolderRenameLeavesBothPathsReadableUntilCommit() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        let folder = BookStorageCategory.comic.filesURL(in: root)
        let original = folder.appendingPathComponent("旧图集", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        let data = Data([1, 2, 3])
        try data.write(to: original.appendingPathComponent("1.png"))
        let staged = try XCTUnwrap(store.stageBookRename(from: original, to: "新图集", in: folder))
        for url in [original, staged] {
            XCTAssertEqual(try Data(contentsOf: url.appendingPathComponent("1.png")), data)
        }
    }

    @MainActor
    func testDeletePromptDoesNotMutateBookOrProgress() async throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        let source = root.appendingPathComponent("取消删除.txt")
        try Data("第一章 测试\n保留书籍。".utf8).write(to: source)
        let imported = await store.importURL(source)
        let book = try XCTUnwrap(imported)
        var pending = [book]
        XCTAssertTrue(BookDeletionSummary.message(for: pending).contains(book.title))
        pending.removeAll()
        XCTAssertFalse(store.deleteBooks(pending))
        XCTAssertEqual(store.books.first?.id, book.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: book).path))
    }

    func testMissingTextAndLossyFallback() throws {
        let root = try sandbox()
        XCTAssertThrowsError(try TxtParserService.shared.loadText(from: root.appendingPathComponent("missing.txt")))
        let decoded = TxtParserService.shared.decodeText(from: Data([0xff]))
        XCTAssertTrue(decoded.isLossy)
        XCTAssertFalse(TxtParserService.shared.decodeText(from: Data("正常文字".utf8)).isLossy)
    }

    func testLongStripKeepsItsWidth() {
        XCTAssertEqual(ComicImageReencoder.targetLongEdge(width: 1200, height: 12000, limit: 2400), 12000)
        XCTAssertEqual(ComicImageReencoder.targetLongEdge(width: 2000, height: 3200, limit: 2400), 2400)
    }

    @MainActor
    func testValidArchiveImportsAndReopensInPageOrder() async throws {
        let root = try sandbox()
        let file = root.appendingPathComponent("有效.cbz")
        let writer = try StoreZipWriter(destinationURL: file)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 16)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 16))
        }
        try writer.addEntry(name: "02.png", data: image)
        try writer.addEntry(name: "01.png", data: image)
        try writer.finish()
        let store = LibraryStore(storageRoot: root)
        store.preferences.comicCompressionMode = .off
        let candidate = await store.importURL(file)
        let book = try XCTUnwrap(candidate)
        let reopened = LibraryStore(storageRoot: root)
        XCTAssertEqual(reopened.books.first?.id, book.id)
        XCTAssertEqual(reopened.books.first?.totalUnits, 2)
        let archive = try ZipArchive(url: reopened.fileURL(for: book))
        XCTAssertEqual(archive.sortedImageEntries().map(\.name), ["01.png", "02.png"])
        XCTAssertNoThrow(try archive.validateImages())
    }

    func testMiddlePageMustAlsoDecode() throws {
        let file = try sandbox().appendingPathComponent("broken.cbz")
        let writer = try StoreZipWriter(destinationURL: file)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try writer.addEntry(name: "01.png", data: image)
        try writer.addEntry(name: "02.png", data: Data("bad".utf8))
        try writer.addEntry(name: "03.png", data: image)
        try writer.finish()
        let archive = try ZipArchive(url: file)
        XCTAssertEqual(archive.sortedImageEntries().count, 3)
        XCTAssertThrowsError(try archive.validateImages())
    }

    // MARK: - Security & Data Hardening Tests

    func testSafeFileNamerSanitizesIllegalCharsAndTruncatesTo240Bytes() throws {
        let root = try sandbox()

        let dirty = "...bad/name\\with:colon\0and\u{0007}ctrl\u{001F}.txt"
        let cleanURL = SafeFileNamer.uniqueDestinationURL(in: root, originalFileName: dirty)
        let cleanName = cleanURL.lastPathComponent
        XCTAssertFalse(cleanName.hasPrefix("."))
        XCTAssertFalse(cleanName.contains("/"))
        XCTAssertFalse(cleanName.contains("\\"))
        XCTAssertFalse(cleanName.contains(":"))
        XCTAssertFalse(cleanName.contains("\0"))
        XCTAssertFalse(cleanName.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
        XCTAssertTrue(cleanName.hasSuffix(".txt"))

        let dotsOnlyURL = SafeFileNamer.uniqueDestinationURL(in: root, originalFileName: "...\0\u{0001}")
        XCTAssertEqual(dotsOnlyURL.lastPathComponent, "未命名")

        let longChineseName = String(repeating: "漫", count: 100) + ".cbz" // 304 UTF-8 bytes
        let firstURL = SafeFileNamer.uniqueDestinationURL(in: root, originalFileName: longChineseName)
        XCTAssertLessThanOrEqual(firstURL.lastPathComponent.utf8.count, 240)
        XCTAssertTrue(firstURL.lastPathComponent.hasSuffix(".cbz"))
        try Data("v1".utf8).write(to: firstURL)

        let secondURL = SafeFileNamer.uniqueDestinationURL(in: root, originalFileName: longChineseName)
        XCTAssertNotEqual(secondURL, firstURL)
        XCTAssertLessThanOrEqual(secondURL.lastPathComponent.utf8.count, 240)
        XCTAssertTrue(secondURL.lastPathComponent.hasSuffix(" (2).cbz"))
    }

    @MainActor
    func testUrlInDocumentsBlocksPathTraversalAndInvalidSegments() throws {
        let root = try sandbox()
        let store = LibraryStore(storageRoot: root)
        let rootPath = root.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        let validURL = store.urlInDocuments(relativePath: "小说/Files/book.txt")
        XCTAssertEqual(validURL.standardizedFileURL.path, root.appendingPathComponent("小说/Files/book.txt").standardizedFileURL.path)

        let maliciousPaths = [
            "../outside.txt",
            "小说/../../outside.txt",
            "./book.txt",
            "小说/./book.txt",
            "/etc/passwd",
            "小说//book.txt",
            "小说/book.txt/",
            "小说/book\0.txt",
            "..\\outside.txt",
            ""
        ]

        for badPath in maliciousPaths {
            let resolved = store.urlInDocuments(relativePath: badPath).standardizedFileURL
            XCTAssertTrue(resolved.path.hasPrefix(rootPrefix), "Escaped root for path: \(badPath)")
            XCTAssertNotEqual(resolved.path, rootPath, "Must not resolve to root directory itself for path: \(badPath)")
            XCTAssertFalse(resolved.path.contains("outside.txt"), "Unexpected target for path: \(badPath)")
            XCTAssertFalse(resolved.path.contains("etc/passwd"), "Unexpected target for path: \(badPath)")
        }
    }

    func testZipArchiveStreamingDeflateDecompressionAndSizeCap() throws {
        let root = try sandbox()

        // Build > 128 KB payload to exercise multi-chunk 64 KB streaming inflation
        var payload = Data()
        for idx in 0..<4000 {
            payload.append(Data("YueXia-Streaming-Deflate-Line-\(idx)-0123456789ABCDEF\n".utf8))
        }
        XCTAssertGreaterThan(payload.count, 128 * 1024)

        let compressed = try rawDeflateCompress(payload)
        let zipURL = root.appendingPathComponent("deflated.zip")
        let zipData = makeMinimalZip(entries: [
            (name: "chapter/content.txt", data: compressed, uncompressedSize: UInt32(payload.count), crc32: CRC32.checksum(of: payload), method: 8, flags: 0)
        ])
        try zipData.write(to: zipURL)

        let archive = try ZipArchive(url: zipURL)
        let entry = try XCTUnwrap(archive.entry(named: "chapter/content.txt"))
        let inflated = try archive.readData(for: entry)
        XCTAssertEqual(inflated, payload)

        let extractDir = root.appendingPathComponent("extracted", isDirectory: true)
        try archive.extractAll(to: extractDir)
        let extractedData = try Data(contentsOf: extractDir.appendingPathComponent("chapter/content.txt"))
        XCTAssertEqual(extractedData, payload)

        // Malicious header lying about smaller expectedSize must fail streaming inflation
        let liedZipURL = root.appendingPathComponent("lied_size.zip")
        let liedZipData = makeMinimalZip(entries: [
            (name: "bomb.txt", data: compressed, uncompressedSize: 128, crc32: CRC32.checksum(of: payload), method: 8, flags: 0)
        ])
        try liedZipData.write(to: liedZipURL)
        let liedArchive = try ZipArchive(url: liedZipURL)
        let liedEntry = try XCTUnwrap(liedArchive.entries.first)
        XCTAssertThrowsError(try liedArchive.readData(for: liedEntry))
    }

    func testZipArchiveRejectsZipSlipAbsoluteNulAndEncryptedEntries() throws {
        let root = try sandbox()
        let content = Data("evil".utf8)
        let crc = CRC32.checksum(of: content)

        for (label, badName) in [
            ("dotdot", "../escaped.txt"),
            ("nested_dotdot", "dir/../../escaped.txt"),
            ("absolute", "/etc/escaped.txt"),
            ("nul", "bad\0name.txt")
        ] {
            let zipURL = root.appendingPathComponent("slip_\(label).zip")
            try makeMinimalZip(entries: [
                (name: badName, data: content, uncompressedSize: UInt32(content.count), crc32: crc, method: 0, flags: 0)
            ]).write(to: zipURL)

            let archive = try ZipArchive(url: zipURL)
            let extractDir = root.appendingPathComponent("out_\(label)", isDirectory: true)
            XCTAssertThrowsError(try archive.extractAll(to: extractDir), "Expected Zip Slip rejection for \(badName)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped.txt").path))
        }

        // Encrypted entry (general purpose bit 0 == 0x0001) must be rejected at parse time
        let encryptedURL = root.appendingPathComponent("encrypted.zip")
        try makeMinimalZip(entries: [
            (name: "secret.txt", data: content, uncompressedSize: UInt32(content.count), crc32: crc, method: 0, flags: 0x0001)
        ]).write(to: encryptedURL)
        XCTAssertThrowsError(try ZipArchive(url: encryptedURL))
    }

    private func rawDeflateCompress(_ input: Data) throws -> Data {
        let dstCapacity = max(input.count + 1024, 4096)
        var output = Data(count: dstCapacity)
        let encodedCount: Int = input.withUnsafeBytes { srcPtr in
            output.withUnsafeMutableBytes { dstPtr in
                guard let srcBase = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstBase = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_encode_buffer(dstBase, dstCapacity, srcBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertGreaterThan(encodedCount, 0)
        output.count = encodedCount
        return output
    }

    private func makeMinimalZip(
        entries: [(name: String, data: Data, uncompressedSize: UInt32, crc32: UInt32, method: UInt16, flags: UInt16)]
    ) -> Data {
        func appendLE16(_ data: inout Data, _ value: UInt16) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
        }
        func appendLE32(_ data: inout Data, _ value: UInt32) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
            data.append(UInt8((value >> 24) & 0xFF))
        }

        var archive = Data()
        var centralDir = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let localOffset = UInt32(archive.count)

            // Local file header
            appendLE32(&archive, 0x04034B50)
            appendLE16(&archive, 20)
            appendLE16(&archive, entry.flags)
            appendLE16(&archive, entry.method)
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE32(&archive, entry.crc32)
            appendLE32(&archive, UInt32(entry.data.count))
            appendLE32(&archive, entry.uncompressedSize)
            appendLE16(&archive, UInt16(nameData.count))
            appendLE16(&archive, 0)
            archive.append(nameData)
            archive.append(entry.data)

            // Central directory header
            appendLE32(&centralDir, 0x02014B50)
            appendLE16(&centralDir, 20)
            appendLE16(&centralDir, 20)
            appendLE16(&centralDir, entry.flags)
            appendLE16(&centralDir, entry.method)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE32(&centralDir, entry.crc32)
            appendLE32(&centralDir, UInt32(entry.data.count))
            appendLE32(&centralDir, entry.uncompressedSize)
            appendLE16(&centralDir, UInt16(nameData.count))
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE16(&centralDir, 0)
            appendLE32(&centralDir, 0)
            appendLE32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        // End of central directory
        appendLE32(&archive, 0x06054B50)
        appendLE16(&archive, 0)
        appendLE16(&archive, 0)
        appendLE16(&archive, UInt16(entries.count))
        appendLE16(&archive, UInt16(entries.count))
        appendLE32(&archive, cdSize)
        appendLE32(&archive, cdOffset)
        appendLE16(&archive, 0)

        return archive
    }
}
