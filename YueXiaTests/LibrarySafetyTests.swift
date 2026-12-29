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
}
