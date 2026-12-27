import Foundation
import CoreGraphics

/// Absolute UTF-16 offsets match the chapter ranges used by NSString and TextKit.
struct NovelAnchor: Codable, Hashable {
    let length: Int
    let offset: Int
    let context: String
    let inset: Int

    init(source: NSString, offset: Int) {
        length = source.length
        let point = min(max(0, offset), source.length)
        let start = max(0, point - 20)
        let range = source.length == 0 ? NSRange(location: 0, length: 0) : source.rangeOfComposedCharacterSequences(
            for: NSRange(location: start, length: min(source.length, point + 24) - start)
        )
        self.offset = point
        context = source.substring(with: range)
        inset = point - range.location
    }

    func resolved(in source: NSString) -> Int {
        let estimate = min(max(0, offset), source.length)
        let length = context.utf16.count
        guard length > 0, (0...length).contains(inset) else { return estimate }
        let start = max(0, estimate - inset)
        if start + length <= source.length,
           source.substring(with: NSRange(location: start, length: length)) == context { return estimate }
        return Self.nearest(context, in: source, to: start).map { $0.location + inset } ?? estimate
    }

    static func nearest(_ text: String, in source: NSString, to offset: Int) -> NSRange? {
        guard !text.isEmpty else { return nil }
        let pivot = min(source.length, max(0, offset))
        let before = source.range(of: text, options: .backwards,
                                  range: NSRange(location: 0, length: min(source.length, pivot + text.utf16.count)))
        let after = source.range(of: text, options: [], range: NSRange(location: pivot, length: source.length - pivot))
        if before.location == NSNotFound { return after.location == NSNotFound ? nil : after }
        if after.location == NSNotFound { return before }
        return pivot - before.location <= after.location - pivot ? before : after
    }

    static func progress(offset: Int, length: Int) -> Double {
        min(1, max(0, Double(offset) / Double(max(1, length))))
    }
}

struct ComicAnchor: Codable, Hashable {
    let page: Int
    let half: ComicPageHalf
    let center: Double?

    func index(in pages: [VirtualComicPage]) -> Int? {
        pages.firstIndex { $0.physicalPageIndex == page && $0.half == half }
            ?? pages.firstIndex { $0.physicalPageIndex == page }
    }

    static func progress(index: Int, spread: [VirtualComicPage], count: Int) -> Double {
        let last = max(index, spread.map(\.index).max() ?? index)
        return min(1, Double(last + 1) / Double(max(1, count)))
    }

    static func scrollOffset(center: Double, frame: CGRect, viewport: CGFloat, content: CGFloat) -> CGFloat {
        let y = frame.minY + frame.height * CGFloat(min(1, max(0, center))) - viewport / 2
        return min(max(0, content - viewport), max(0, y))
    }
}

/// Match unchanged prefix and suffix before considering quote text, including repeated sentences.
struct NovelEdit {
    private let start: Int
    private let end: Int
    private let delta: Int

    init(start: Int, before: String, after: String) {
        let old = Array(before.utf16)
        let new = Array(after.utf16)
        let limit = min(old.count, new.count)
        var prefix = 0, suffix = 0
        while prefix < limit && old[prefix] == new[prefix] { prefix += 1 }
        while suffix < limit - prefix && old[old.count - suffix - 1] == new[new.count - suffix - 1] {
            suffix += 1
        }
        self.start = start + prefix
        end = start + old.count - suffix
        delta = new.count - old.count
    }

    func removed(_ offset: Int) -> Bool {
        start == end + delta && offset >= start && offset < end
    }

    func map(_ offset: Int) -> Int {
        if offset < start { return offset }
        if offset >= end { return offset + delta }
        return min(offset, end + delta)
    }
}
