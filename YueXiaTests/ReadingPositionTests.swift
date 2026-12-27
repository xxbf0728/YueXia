import XCTest
import CoreGraphics
@testable import YueXia

final class ReadingPositionTests: XCTestCase {
    @MainActor
    func testLegacyLibraryAndAlternatingReaders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let txt = BookItem(title: "A", format: .txt, relativePath: "A.txt", currentChapterIndex: 2, currentCharOffset: 3)
        let cbz = BookItem(title: "B", format: .cbz, relativePath: "B.cbz", currentPageIndex: 7)
        let store = LibraryStore(storageRoot: root)
        store.books = [txt, cbz]
        XCTAssertTrue(store.commitDatabase())
        let upgraded = LibraryStore(storageRoot: root)
        let original = try XCTUnwrap(upgraded.books.first { $0.id == txt.id })
        XCTAssertNil(original.novelAnchor)
        XCTAssertEqual(original.currentCharOffset, 3)
        XCTAssertEqual(upgraded.books.first { $0.id == cbz.id }?.currentPageIndex, 7)
        let novel = NovelAnchor(source: "序章\n正文" as NSString, offset: 3)
        let comic = ComicAnchor(page: 7, half: .left, center: 0.67)
        upgraded.updateProgress(bookId: txt.id, progress: 0.6, chapterIndex: 1, charOffset: 0, novelAnchor: novel)
        upgraded.updateProgress(bookId: cbz.id, progress: 0.8, pageIndex: 7, comicAnchor: comic)
        upgraded.flushPendingSave()
        let reopened = LibraryStore(storageRoot: root)
        XCTAssertEqual(reopened.books.first { $0.id == txt.id }?.novelAnchor, novel)
        XCTAssertEqual(reopened.books.first { $0.id == cbz.id }?.comicAnchor, comic)
    }

    func testSearchAfterCleanupAndMerge() throws {
        XCTAssertEqual(NovelAnchor.progress(offset: 100, length: 10000), 0.01, accuracy: 0.00001)
        let raw = "序章\n  廣告123🪶\n  閱讀位置"
        let source = raw as NSString
        let start = source.range(of: "廣").location
        let location = source.range(of: "閱").location
        var prefs = ReaderPreferences()
        prefs.novelSmartReflow = true
        prefs.novelEnableTextCleanup = true
        prefs.novelCleanupRules = [NovelCleanupRule(pattern: "廣告[0-9]+", isRegex: true)]
        prefs.novelScriptConversion = .toSimplified
        let chapters = [ChapterItem(index: 0, title: "序章", endOffset: start),
                        ChapterItem(index: 1, title: "正文", startOffset: start, endOffset: source.length)]
        XCTAssertEqual(NovelTextProjection.chapterIndex(at: start, in: chapters), 1)
        let merged = TxtParserService.shared.mergeChapter(at: 1, intoPreviousIn: chapters)
        XCTAssertEqual(merged.count, 1)
        for group in [chapters, merged] {
            let hit = try XCTUnwrap(TxtParserService.shared.search(query: "阅读", in: raw, chapters: group, preferences: prefs).first)
            let chapter = group[NovelTextProjection.chapterIndex(at: location, in: group)]
            let projection = NovelTextProjection(source: source, chapter: chapter, preferences: prefs)
            XCTAssertEqual(projection.displayOffset(for: location), hit.offsetInChapter)
            XCTAssertEqual(projection.sourceOffset(for: hit.offsetInChapter), location)
        }
    }

    func testRepeatedQuoteAndDeletedText() {
        let raw = "相同句。前文。相同句。后文。"
        let source = raw as NSString
        let second = source.range(of: "相同句", options: .backwards).location
        let anchor = NovelAnchor(source: source, offset: second)
        XCTAssertEqual(anchor.resolved(in: ("新增" + raw) as NSString), second + 2)
        let chapter = ChapterItem(index: 0, title: "正文", endOffset: source.length)
        var note = AnnotationItem(bookId: UUID(), kind: .textHighlight, quoteText: "相同句")
        note.novelAnchor = anchor
        let prefs = ReaderPreferences()
        let projection = NovelTextProjection(source: source, chapter: chapter, preferences: prefs)
        let moved = projection.relocate(note, at: second, chapter: chapter, source: source, preferences: prefs)
        XCTAssertEqual(moved.rangeLocation, second)
        let change = NovelEdit(start: 0, before: raw, after: "相同句。前文。后文。")
        XCTAssertTrue(change.removed(second))
        XCTAssertEqual(change.map(source.length), source.length - 4)
        let changed = "相同句。前文。后文。" as NSString
        let shortened = NovelTextProjection(source: changed, chapter: chapter, preferences: prefs)
        let missing = shortened.relocate(note, at: second, chapter: chapter, source: changed, preferences: prefs)
        XCTAssertEqual(missing.needsRelocation, true)
        XCTAssertNil(missing.rangeLocation)
        XCTAssertEqual(missing.quoteText, "相同句")
    }

    func testComicHalfSpreadAndStrip() {
        let pages = [VirtualComicPage(index: 0, physicalPageIndex: 5, half: .right),
                     VirtualComicPage(index: 1, physicalPageIndex: 5, half: .left)]
        let anchor = ComicAnchor(page: 5, half: .left, center: nil)
        XCTAssertEqual(anchor.index(in: pages), 1)
        XCTAssertEqual(anchor.index(in: Array(pages.reversed())), 0)
        XCTAssertEqual(anchor.index(in: [VirtualComicPage(index: 0, physicalPageIndex: 5, half: .full)]), 0)
        XCTAssertEqual(ComicAnchor.progress(index: 0, spread: pages, count: 2), 1)
        let frame = CGRect(x: 0, y: 1000, width: 400, height: 6000)
        XCTAssertEqual(ComicAnchor.scrollOffset(center: 0.6, frame: frame, viewport: 800, content: 7000), 4200, accuracy: 0.01)
        XCTAssertEqual(ComicAnchor.scrollOffset(center: 1, frame: frame, viewport: 800, content: 7000), 6200)
        XCTAssertEqual(ComicAnchor.scrollOffset(center: 0, frame: CGRect(x: 0, y: 0, width: 400, height: 500), viewport: 800, content: 500), 0)
    }

    func testCleanupToggleRecoversExcerptAnchor() {
        let raw = "第一章\n前文。特殊摘录。后文。"
        let source = raw as NSString
        let target = source.range(of: "特殊摘录").location
        let chapter = ChapterItem(index: 0, title: "第一章", endOffset: source.length)
        let anchor = NovelAnchor(source: source, offset: target)
        var note = AnnotationItem(bookId: UUID(), kind: .textHighlight, quoteText: "特殊摘录")
        note.novelAnchor = anchor

        var hiddenPrefs = ReaderPreferences()
        hiddenPrefs.novelEnableTextCleanup = true
        hiddenPrefs.novelCleanupRules = [NovelCleanupRule(pattern: "特殊摘录", replacement: "", isRegex: false)]
        let hiddenProjection = NovelTextProjection(source: source, chapter: chapter, preferences: hiddenPrefs)
        let hidden = hiddenProjection.relocate(note, at: target, chapter: chapter, source: source, preferences: hiddenPrefs)
        XCTAssertEqual(hidden.needsRelocation, true)
        XCTAssertNil(hidden.rangeLocation)
        XCTAssertEqual(hidden.novelAnchor, anchor)

        let normalPrefs = ReaderPreferences()
        let restoredProjection = NovelTextProjection(source: source, chapter: chapter, preferences: normalPrefs)
        let restored = restoredProjection.relocate(hidden, at: anchor.resolved(in: source), chapter: chapter, source: source, preferences: normalPrefs)
        XCTAssertNil(restored.needsRelocation)
        XCTAssertEqual(restored.rangeLocation, target)
        XCTAssertEqual(restored.rangeLength, 4)
    }

    func testReplacedRepeatedQuoteDoesNotMisattach() {
        let raw = "相同句。前文。相同句。后文。"
        let source = raw as NSString
        let second = source.range(of: "相同句", options: .backwards).location
        var note = AnnotationItem(bookId: UUID(), kind: .textHighlight, quoteText: "相同句")
        note.novelAnchor = NovelAnchor(source: source, offset: second)

        let after = "相同句。前文。已改写。后文。"
        let afterNS = after as NSString
        let edit = NovelEdit(start: 0, before: raw, after: after)
        XCTAssertFalse(edit.removed(second))
        let chapter = ChapterItem(index: 0, title: "正文", endOffset: afterNS.length)
        let prefs = ReaderPreferences()
        let projection = NovelTextProjection(source: afterNS, chapter: chapter, preferences: prefs)
        let relocated = projection.relocate(note, at: edit.map(second), chapter: chapter, source: afterNS, preferences: prefs)
        XCTAssertEqual(relocated.needsRelocation, true)
        XCTAssertNil(relocated.rangeLocation)
        XCTAssertEqual(relocated.locationSummary, "原文已变化 · 待定位")
        XCTAssertNil(relocated.progressText(for: nil))
    }

    func testProgressInvariantAcrossResegmentation() {
        let prologue = String(repeating: "甲", count: 100)
        let body = String(repeating: "乙", count: 9900)
        let raw = prologue + body
        let source = raw as NSString
        let anchor = NovelAnchor(source: source, offset: 100)

        let twoChapters = [
            ChapterItem(index: 0, title: "序言", startOffset: 0, endOffset: 100),
            ChapterItem(index: 1, title: "正文", startOffset: 100, endOffset: source.length)
        ]
        let singleChapter = TxtParserService.shared.mergeChapter(at: 1, intoPreviousIn: twoChapters)
        XCTAssertEqual(singleChapter.count, 1)

        var note = AnnotationItem(bookId: UUID(), kind: .bookmark, quoteText: "乙乙乙")
        note.novelAnchor = anchor
        XCTAssertEqual(note.progressText(for: nil), "1.0%")
        XCTAssertEqual(NovelAnchor.progress(offset: anchor.resolved(in: source), length: source.length), 0.01, accuracy: 0.00001)
    }
}
