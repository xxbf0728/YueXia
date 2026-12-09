import Foundation

struct TxtEncodingOption: Identifiable, Hashable {
    let rawValue: UInt
    let title: String

    var id: UInt { rawValue }

    var encoding: String.Encoding {
        String.Encoding(rawValue: rawValue)
    }

    static let gb18030Raw = CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    )
    static let big5Raw = CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.big5.rawValue)
    )

    static let allOptions: [TxtEncodingOption] = [
        TxtEncodingOption(rawValue: String.Encoding.utf8.rawValue, title: "UTF-8"),
        TxtEncodingOption(rawValue: gb18030Raw, title: "GB18030 / GBK (中文兼容)"),
        TxtEncodingOption(rawValue: big5Raw, title: "Big5 (繁体中文)"),
        TxtEncodingOption(rawValue: String.Encoding.utf16LittleEndian.rawValue, title: "UTF-16 LE"),
        TxtEncodingOption(rawValue: String.Encoding.utf16BigEndian.rawValue, title: "UTF-16 BE")
    ]
}

final class TxtParserService: @unchecked Sendable {
    static let shared = TxtParserService()

    private init() {}

    func loadTextAsync(from url: URL, preferredEncodingRaw: UInt? = nil) async throws -> (text: String, encodingRaw: UInt) {
        try await Task.detached(priority: .userInitiated) {
            try self.loadText(from: url, preferredEncodingRaw: preferredEncodingRaw)
        }.value
    }

    func segmentChaptersAsync(in text: String, config: TxtChapterRuleConfig) async -> [ChapterItem] {
        await Task.detached(priority: .userInitiated) {
            self.segmentChapters(in: text, config: config)
        }.value
    }

    func searchAsync(query: String, in fullText: String, chapters: [ChapterItem], maxResults: Int = 120) async -> [ChapterSearchHit] {
        await Task.detached(priority: .userInitiated) {
            self.search(query: query, in: fullText, chapters: chapters, maxResults: maxResults)
        }.value
    }

    func loadText(from url: URL, preferredEncodingRaw: UInt? = nil) throws -> (text: String, encodingRaw: UInt) {
        let data = try Data(contentsOf: url)

        if let preferredEncodingRaw {
            let enc = String.Encoding(rawValue: preferredEncodingRaw)
            if let decoded = String(data: data, encoding: enc) {
                return (normalizeLineEndings(decoded), preferredEncodingRaw)
            }
        }

        // BOM Detection
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let str = String(data: data.dropFirst(3), encoding: .utf8) {
            return (normalizeLineEndings(str), String.Encoding.utf8.rawValue)
        }
        if data.starts(with: [0xFF, 0xFE]),
           let str = String(data: data, encoding: .utf16LittleEndian) {
            return (normalizeLineEndings(str), String.Encoding.utf16LittleEndian.rawValue)
        }
        if data.starts(with: [0xFE, 0xFF]),
           let str = String(data: data, encoding: .utf16BigEndian) {
            return (normalizeLineEndings(str), String.Encoding.utf16BigEndian.rawValue)
        }

        // Strict UTF-8
        if let utf8 = String(data: data, encoding: .utf8) {
            return (normalizeLineEndings(utf8), String.Encoding.utf8.rawValue)
        }

        // GB18030 / GBK
        let gbEncoding = String.Encoding(rawValue: TxtEncodingOption.gb18030Raw)
        if let gb = String(data: data, encoding: gbEncoding) {
            return (normalizeLineEndings(gb), TxtEncodingOption.gb18030Raw)
        }

        // Big5
        let big5Encoding = String.Encoding(rawValue: TxtEncodingOption.big5Raw)
        if let big5 = String(data: data, encoding: big5Encoding) {
            return (normalizeLineEndings(big5), TxtEncodingOption.big5Raw)
        }

        // UTF-16 fallback
        if let utf16 = String(data: data, encoding: .utf16) {
            return (normalizeLineEndings(utf16), String.Encoding.utf16.rawValue)
        }

        // Lossy UTF-8 fallback
        return (normalizeLineEndings(String(decoding: data, as: UTF8.self)), String.Encoding.utf8.rawValue)
    }

    func segmentChapters(in text: String, config: TxtChapterRuleConfig) -> [ChapterItem] {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else {
            return [ChapterItem(index: 0, title: "正文", startOffset: 0, endOffset: 0)]
        }

        if config.preset == .fixedLength {
            return fixedChunkChapters(totalLength: totalLength, chunkSize: max(1500, config.chunkSize))
        }

        let pattern = config.activePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return fixedChunkChapters(totalLength: totalLength, chunkSize: max(2000, config.chunkSize))
        }

        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: totalLength))
        if matches.isEmpty {
            return fixedChunkChapters(totalLength: totalLength, chunkSize: max(2000, config.chunkSize))
        }

        var chapters: [ChapterItem] = []

        // Preface / prologue content before the first chapter heading
        let firstLocation = matches[0].range.location
        if firstLocation > 40 {
            chapters.append(
                ChapterItem(
                    index: 0,
                    title: "卷首 / 序言",
                    startOffset: 0,
                    endOffset: firstLocation
                )
            )
        }

        for (i, match) in matches.enumerated() {
            let start = (chapters.isEmpty && i == 0) ? 0 : match.range.location
            let end = (i + 1 < matches.count) ? matches[i + 1].range.location : totalLength
            let rawHeading = nsText.substring(with: match.range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedTitle = rawHeading.isEmpty ? "第 \(chapters.count + 1) 章" : String(rawHeading.prefix(60))

            if end > start {
                chapters.append(
                    ChapterItem(
                        index: chapters.count,
                        title: cleanedTitle,
                        startOffset: start,
                        endOffset: end
                    )
                )
            }
        }

        // Re-index cleanly
        return chapters.enumerated().map { idx, item in
            var copy = item
            copy.index = idx
            return copy
        }
    }

    func chapterText(from fullText: String, chapter: ChapterItem) -> String {
        chapterText(fromNS: fullText as NSString, chapter: chapter)
    }

    func chapterText(fromNS nsText: NSString, chapter: ChapterItem) -> String {
        let total = nsText.length
        let start = max(0, min(chapter.startOffset, total))
        let end = max(start, min(chapter.endOffset, total))
        guard end > start else { return "" }
        let raw = nsText.substring(with: NSRange(location: start, length: end - start))
        return formatChapterText(raw, chapterTitle: chapter.title)
    }

    func formatChapterText(_ raw: String, chapterTitle: String? = nil) -> String {
        let normalized = normalizeLineEndings(raw)
        let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}"))
        var rawLines = normalized.components(separatedBy: "\n")

        while let first = rawLines.first, first.trimmingCharacters(in: trimChars).isEmpty {
            rawLines.removeFirst()
        }
        while let last = rawLines.last, last.trimmingCharacters(in: trimChars).isEmpty {
            rawLines.removeLast()
        }
        guard !rawLines.isEmpty else { return "" }

        let firstTrimmed = rawLines[0].trimmingCharacters(in: trimChars)
        let hasHeading = isChapterHeadingLine(firstTrimmed, chapterTitle: chapterTitle)

        var result: [String] = []
        var pendingBlankLine = false

        for (idx, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: trimChars)
            if trimmed.isEmpty {
                // Skip blank lines immediately following the chapter heading (renderer adds 20pt spacing)
                if hasHeading && result.count <= 1 {
                    continue
                }
                pendingBlankLine = true
            } else {
                if pendingBlankLine && !result.isEmpty {
                    result.append("")
                }
                pendingBlankLine = false
                result.append(idx == 0 ? firstTrimmed : trimmed)
            }
        }

        return result.joined(separator: "\n")
    }

    private func isChapterHeadingLine(_ line: String, chapterTitle: String?) -> Bool {
        guard !line.isEmpty, line.count <= 60 else { return false }
        if let chapterTitle {
            let trimmedTitle = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty,
               trimmedTitle != "卷首 / 序言",
               trimmedTitle != "正文",
               line == trimmedTitle {
                return true
            }
        }
        let pattern = #"^(?:第[0-9一二三四五六七八九十百千万零〇两]+[章回节卷部集篇幕]|(?:Chapter|CHAPTER|Ch\.?)\s*\d+|(?:序章|楔子|引子|前言|尾声|终章|番外|后记|大结局)|[0-9]{1,4}[、\.．]\s*\S)"#
        return line.range(of: pattern, options: .regularExpression) != nil
    }

    func search(query: String, in fullText: String, chapters: [ChapterItem], maxResults: Int = 120) -> [ChapterSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var results: [ChapterSearchHit] = []
        let nsFull = fullText as NSString

        for chapter in chapters {
            if results.count >= maxResults { break }
            let start = max(0, min(chapter.startOffset, nsFull.length))
            let length = max(0, min(chapter.endOffset, nsFull.length) - start)
            guard length > 0 else { continue }

            let rawChapter = nsFull.substring(with: NSRange(location: start, length: length))
            let chapterStr = formatChapterText(rawChapter, chapterTitle: chapter.title) as NSString
            var searchStart = 0
            while searchStart < chapterStr.length && results.count < maxResults {
                let range = chapterStr.range(
                    of: trimmed,
                    options: [.caseInsensitive],
                    range: NSRange(location: searchStart, length: chapterStr.length - searchStart)
                )
                if range.location == NSNotFound { break }

                let snippetStart = max(0, range.location - 24)
                let snippetEnd = min(chapterStr.length, range.location + range.length + 38)
                let snippet = chapterStr.substring(with: NSRange(location: snippetStart, length: snippetEnd - snippetStart))
                    .replacingOccurrences(of: "\n", with: " ")

                results.append(
                    ChapterSearchHit(
                        chapterIndex: chapter.index,
                        chapterTitle: chapter.title,
                        offsetInChapter: range.location,
                        matchLength: range.length,
                        snippet: (snippetStart > 0 ? "..." : "") + snippet + (snippetEnd < chapterStr.length ? "..." : "")
                    )
                )
                searchStart = range.location + max(1, range.length)
            }
        }
        return results
    }

    func mergeChapter(at index: Int, intoPreviousIn chapters: [ChapterItem]) -> [ChapterItem] {
        guard index > 0 && index < chapters.count else { return chapters }
        var updated = chapters
        let removed = updated.remove(at: index)
        updated[index - 1].endOffset = max(updated[index - 1].endOffset, removed.endOffset)
        return updated.enumerated().map { idx, item in
            var copy = item
            copy.index = idx
            return copy
        }
    }

    func isValidRegex(_ pattern: String) -> Bool {
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return (try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])) != nil
    }

    private func fixedChunkChapters(totalLength: Int, chunkSize: Int) -> [ChapterItem] {
        var result: [ChapterItem] = []
        var offset = 0
        var index = 0
        while offset < totalLength {
            let end = min(totalLength, offset + chunkSize)
            result.append(
                ChapterItem(
                    index: index,
                    title: "第 \(index + 1) 节",
                    startOffset: offset,
                    endOffset: end
                )
            )
            offset = end
            index += 1
        }
        return result
    }

    private func normalizeLineEndings(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}
