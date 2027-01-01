import Foundation

/// Only the active chapter needs an offset table. Never persist layout-dependent page numbers as anchors.
struct NovelTextProjection: Equatable {
    private let id = UUID()
    let display: String
    private let offsets: [Int]
    private let start: Int
    private let hasApproximateOffsets: Bool

    static func == (lhs: NovelTextProjection, rhs: NovelTextProjection) -> Bool {
        lhs.id == rhs.id
    }

    init(source: NSString, chapter: ChapterItem, preferences: ReaderPreferences) {
        let base = min(source.length, max(0, chapter.startOffset))
        let end = min(source.length, max(base, chapter.endOffset))
        start = base
        let raw = source.substring(with: NSRange(location: base, length: end - base))
        let formatted = TxtParserService.shared.formatChapterText(raw, chapterTitle: chapter.title)
        var map = Self.reflowOffsets(from: raw, to: formatted, positions: nil)
        var text = formatted
        var approximate = false
        if preferences.novelEnableTextCleanup {
            text = TxtTextProcessor.applyCleanupRules(formatted, rules: preferences.novelCleanupRules) { input, regex, template in
                let length = input.utf16.count
                guard length == map.count else { return }
                let regexMatches = regex.matches(in: input, range: NSRange(location: 0, length: length))
                if !regexMatches.isEmpty {
                    approximate = true
                }
                var next: [Int] = []
                var cursor = 0
                for match in regexMatches {
                    let range = match.range
                    next.append(contentsOf: map[cursor..<range.location])
                    let replacement = regex.replacementString(for: match, in: input, offset: 0, template: template)
                    let size = replacement.utf16.count
                    for i in 0..<size {
                        let index = range.location + i * range.length / size
                        next.append(index < map.count ? map[index] : end - base)
                    }
                    cursor = NSMaxRange(range)
                }
                next.append(contentsOf: map[cursor...])
                map = next
            }
        }
        if preferences.novelSmartReflow {
            let reflowed = TxtTextProcessor.smartReflow(text, chapterTitle: chapter.title)
            map = Self.reflowOffsets(from: text, to: reflowed, positions: map)
            text = reflowed
        }
        display = TxtTextProcessor.convertScript(text, mode: preferences.novelScriptConversion)
        let size = display.utf16.count
        if size == map.count {
            offsets = map
        } else {
            approximate = true
            // Some script transformations expand a phrase. Align by line before interpolating.
            let old = (text as NSString).components(separatedBy: "\n")
            let new = (display as NSString).components(separatedBy: "\n")
            var result: [Int] = []
            var cursor = 0
            for (index, line) in new.enumerated() {
                let original = old.indices.contains(index) ? old[index].utf16.count : 0
                let count = line.utf16.count
                for i in 0..<count {
                    let position = cursor + i * original / count
                    result.append(position < map.count ? map[position] : end - base)
                }
                cursor += original
                if index + 1 < new.count {
                    result.append(cursor < map.count ? map[cursor] : end - base)
                    cursor += 1
                }
            }
            offsets = result
        }
        hasApproximateOffsets = approximate
    }

    private static func reflowOffsets(from input: String, to output: String, positions: [Int]?) -> [Int] {
        let units = Array(input.utf16)
        var cursor = 0
        var result: [Int] = []
        result.reserveCapacity(output.utf16.count)
        for unit in output.utf16 {
            if unit != 32 && unit != 10 && unit != 9 {
                while cursor < units.count && units[cursor] != unit { cursor += 1 }
            }
            if let positions {
                result.append(cursor < positions.count ? positions[cursor] : positions.last ?? 0)
            } else {
                result.append(cursor)
            }
            if cursor < units.count && units[cursor] == unit { cursor += 1 }
        }
        return result
    }

    func sourceOffset(for visible: Int) -> Int {
        guard !offsets.isEmpty else { return start }
        return start + offsets[min(max(0, visible), offsets.count - 1)]
    }

    func displayOffset(for absolute: Int) -> Int {
        var lo = 0, hi = offsets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if start + offsets[mid] < absolute { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, max(0, offsets.count - 1))
    }

    static func chapterIndex(at offset: Int, in chapters: [ChapterItem]) -> Int {
        var lo = 0, hi = chapters.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if chapters[mid].startOffset <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }

    func relocate(_ annotation: AnnotationItem, at absolute: Int, chapter: ChapterItem,
                  source: NSString, preferences: ReaderPreferences) -> AnnotationItem {
        var copy = annotation
        let location = displayOffset(for: absolute)
        copy.chapterIndex = chapter.index
        copy.chapterTitle = chapter.title
        copy.pageIndex = nil
        copy.rangeLocation = location
        copy.needsRelocation = nil
        if copy.kind.isNovelExcerpt {
            let visible = display as NSString
            let quote = TxtTextProcessor.process(copy.quoteText, preferences: preferences)
            let candidates = [quote, copy.quoteText,
                              TxtTextProcessor.convertScript(copy.quoteText, mode: .toSimplified),
                              TxtTextProcessor.convertScript(copy.quoteText, mode: .toTraditional)]
            let matches = Set(candidates).compactMap { NovelAnchor.nearest($0, in: visible, to: location) }
            guard let best = matches.min(by: { abs($0.location - location) < abs($1.location - location) }) else {
                copy.rangeLocation = nil
                copy.rangeLength = nil
                copy.needsRelocation = true
                return copy
            }
            let mapped = sourceOffset(for: best.location)
            let isValidMatch = mapped == absolute
                || isWhitespaceGap(between: mapped, and: absolute, in: source)
                || (hasApproximateOffsets && abs(mapped - absolute) <= 16)
                || (annotation.novelAnchor == nil && abs(best.location - location) <= 64)
            guard isValidMatch else {
                copy.rangeLocation = nil
                copy.rangeLength = nil
                copy.needsRelocation = true
                return copy
            }
            copy.rangeLocation = best.location
            copy.rangeLength = best.length
            copy.novelAnchor = NovelAnchor(source: source, offset: mapped)
        } else {
            copy.novelAnchor = NovelAnchor(source: source, offset: absolute)
        }
        return copy
    }

    private func isWhitespaceGap(between a: Int, and b: Int, in source: NSString) -> Bool {
        let lower = max(0, min(a, b))
        let upper = min(source.length, max(a, b))
        guard upper > lower else { return true }
        let gap = source.substring(with: NSRange(location: lower, length: upper - lower))
        return gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
