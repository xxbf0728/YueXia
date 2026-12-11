import Foundation

struct TxtBuiltInChapterRule: Identifiable, Hashable, Sendable {
    enum RuleID: String, CaseIterable, Hashable, Sendable {
        case standardChinese
        case prologueAndExtra
        case arabicNumeric
        case chineseNumeric
        case englishLightNovel
        case decoratedExport
    }

    let id: RuleID
    let title: String
    let example: String
    let pattern: String
    let defaultEnabled: Bool

    static let allRules: [TxtBuiltInChapterRule] = [
        TxtBuiltInChapterRule(
            id: .standardChinese,
            title: "标准中文章节",
            example: "第1章 / 第十二回 / 卷 / 节 / 话 / 集 / 篇",
            pattern: #"^[ \t\u3000]*第[0-9０-９零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟]+[章回卷节话集篇部幕](?:[ \t\u3000：:、.\-—·（(【\[].{0,50}|[^，。！？；”"’'\r\n]{0,30})?[ \t\u3000]*$"#,
            defaultEnabled: true
        ),
        TxtBuiltInChapterRule(
            id: .prologueAndExtra,
            title: "序章与番外",
            example: "楔子 / 引子 / 序 / 序章 / 前言 / 番外 / 外传 / 尾声 / 后记 / 终章 / 完结感言",
            pattern: #"^[ \t\u3000]*(?:楔子|引子|序章|序言|序幕|序|前言|番外(?:篇)?|外传|尾声|后记|终章|终幕|大结局|完结感言|结语)(?:[ \t\u3000：:、.\-—·0-9一二三四五六七八九十（(【\[].{0,45})?[ \t\u3000]*$"#,
            defaultEnabled: true
        ),
        TxtBuiltInChapterRule(
            id: .arabicNumeric,
            title: "纯数字编号",
            example: "1. / 001、 / （1） / (1) / 【1】 / [1] / 12 标题",
            pattern: #"^[ \t\u3000]*(?:\d{1,4}[\.．、:：\-—][ \t\u3000]*[^\r\n]{0,45}|[（(\[【]\d{1,4}[）)\]】][ \t\u3000]*[^\r\n]{0,45}|\d{1,4}[ \t\u3000]+[^，。！？；\r\n]{1,40})[ \t\u3000]*$"#,
            defaultEnabled: false
        ),
        TxtBuiltInChapterRule(
            id: .chineseNumeric,
            title: "中文数字编号",
            example: "一、 / 十二、 / （一） / 【三】",
            pattern: #"^[ \t\u3000]*(?:[零〇一二三四五六七八九十百千两]{1,6}[、\.．:：][ \t\u3000]*[^\r\n]{0,45}|[（(\[【][零〇一二三四五六七八九十百千两]{1,6}[）)\]】][ \t\u3000]*[^\r\n]{0,45})[ \t\u3000]*$"#,
            defaultEnabled: false
        ),
        TxtBuiltInChapterRule(
            id: .englishLightNovel,
            title: "英文与轻小说（忽略大小写）",
            example: "Chapter 1 / Ch.12 / Volume 1 / Part 2 / Prologue / Epilogue / Act 1",
            pattern: #"^[ \t\u3000]*(?i:(?:(?:chapter|chap\.?|ch\.?|volume|vol\.?|part|pt\.?|section|sec\.?|act|episode|ep\.?|book)[ \t\u3000.\-_]*(?:\d+|[ivxlcdm]+)\b|(?:prologue|epilogue|interlude|afterword|preface|foreword)\b))(?:[ \t\u3000:：\-—·\.].{0,55})?[ \t\u3000]*$"#,
            defaultEnabled: true
        ),
        TxtBuiltInChapterRule(
            id: .decoratedExport,
            title: "晋江 / 起点装饰符导出",
            example: "☆、第1章 / ★ 第一章 / ◆ 第一章 / === 第一章 === / --- 01 ---",
            pattern: #"^[ \t\u3000]*(?:[☆★◆◇●○◎■□▲△▼▽※✦✧❖❀✿➤➢→]+[ \t\u3000、\.．:：\-—]*[^\s☆★◆◇●○◎■□▲△▼▽※✦✧❖❀✿➤➢→=\-—~*#\r\n][^\r\n]{0,49}|(?:={2,}|-{2,}|—{2,}|~{2,}|\*{2,}|#{2,})[ \t\u3000]*[^\s=\-—~*#\r\n][^\r\n=\-—~*#]{0,44}[ \t\u3000]*(?:={2,}|-{2,}|—{2,}|~{2,}|\*{2,}|#{2,})?)[ \t\u3000]*$"#,
            defaultEnabled: true
        )
    ]

    static let defaultEnabledIDs: Set<RuleID> = Set(
        allRules.filter(\.defaultEnabled).map(\.id)
    )
}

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

    func segmentChaptersWithStatusAsync(in text: String, config: TxtChapterRuleConfig) async -> (chapters: [ChapterItem], usedFallback: Bool) {
        await Task.detached(priority: .userInitiated) {
            self.segmentChaptersWithStatus(in: text, config: config)
        }.value
    }

    func combinedPattern(for ruleIDs: Set<TxtBuiltInChapterRule.RuleID>) -> String {
        TxtBuiltInChapterRule.allRules
            .filter { ruleIDs.contains($0.id) }
            .map(\.pattern)
            .joined(separator: "|")
    }

    func matchedBuiltInRuleIDs(for config: TxtChapterRuleConfig) -> Set<TxtBuiltInChapterRule.RuleID>? {
        switch config.preset {
        case .smartAuto:
            return TxtBuiltInChapterRule.defaultEnabledIDs
        case .chineseTraditional:
            return [.standardChinese, .prologueAndExtra]
        case .englishChapter:
            return [.englishLightNovel]
        case .numericHeading:
            return [.arabicNumeric, .chineseNumeric]
        case .fixedLength:
            return nil
        case .custom:
            let trimmed = config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return []
            }
            let all = TxtBuiltInChapterRule.allRules
            let totalMasks = 1 << all.count
            for mask in 1..<totalMasks {
                var candidate: Set<TxtBuiltInChapterRule.RuleID> = []
                for (bit, rule) in all.enumerated() where (mask & (1 << bit)) != 0 {
                    candidate.insert(rule.id)
                }
                if combinedPattern(for: candidate) == trimmed {
                    return candidate
                }
            }
            return nil
        }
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
        segmentChaptersWithStatus(in: text, config: config).chapters
    }

    func segmentChaptersWithStatus(in text: String, config: TxtChapterRuleConfig) -> (chapters: [ChapterItem], usedFallback: Bool) {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else {
            return ([ChapterItem(index: 0, title: "正文", startOffset: 0, endOffset: 0)], false)
        }

        if config.preset == .fixedLength {
            return (fixedChunkChapters(totalLength: totalLength, chunkSize: max(1500, config.chunkSize)), false)
        }

        let fallbackChunkSize = max(2000, config.chunkSize)
        let resolvedPattern: String = {
            switch config.preset {
            case .smartAuto:
                return combinedPattern(for: TxtBuiltInChapterRule.defaultEnabledIDs)
            case .chineseTraditional:
                return combinedPattern(for: [.standardChinese, .prologueAndExtra])
            case .englishChapter:
                return combinedPattern(for: [.englishLightNovel])
            case .numericHeading:
                return combinedPattern(for: [.arabicNumeric, .chineseNumeric])
            case .fixedLength:
                return ""
            case .custom:
                return config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }()

        let fullRange = NSRange(location: 0, length: totalLength)
        var matchedResults: [NSTextCheckingResult] = []
        if !resolvedPattern.isEmpty,
           let regex = try? NSRegularExpression(pattern: resolvedPattern, options: [.anchorsMatchLines]) {
            matchedResults = regex.matches(in: text, options: [], range: fullRange)
        }

        if matchedResults.isEmpty && config.preset == .smartAuto {
            let numericFallbackPattern = combinedPattern(for: [.arabicNumeric, .chineseNumeric])
            if let numericRegex = try? NSRegularExpression(pattern: numericFallbackPattern, options: [.anchorsMatchLines]) {
                matchedResults = numericRegex.matches(in: text, options: [], range: fullRange)
            }
        }

        guard !matchedResults.isEmpty else {
            return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
        }

        var chapters: [ChapterItem] = []

        // Preface / prologue content before the first chapter heading
        let firstLocation = matchedResults[0].range.location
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

        for (i, match) in matchedResults.enumerated() {
            let start = (chapters.isEmpty && i == 0) ? 0 : match.range.location
            let end = (i + 1 < matchedResults.count) ? matchedResults[i + 1].range.location : totalLength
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

        guard !chapters.isEmpty else {
            return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
        }

        // Re-index cleanly
        let indexed = chapters.enumerated().map { idx, item in
            var copy = item
            copy.index = idx
            return copy
        }
        return (indexed, false)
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

    private static let allBuiltInHeadingRegex: NSRegularExpression? = {
        let pattern = TxtBuiltInChapterRule.allRules.map(\.pattern).joined(separator: "|")
        return try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }()

    func isChapterHeadingLine(_ line: String, chapterTitle: String? = nil) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else { return false }
        if let chapterTitle {
            let trimmedTitle = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty,
               trimmedTitle != "卷首 / 序言",
               trimmedTitle != "正文",
               trimmed == trimmedTitle {
                return true
            }
        }
        guard let regex = Self.allBuiltInHeadingRegex else { return false }
        let nsRange = NSRange(location: 0, length: (trimmed as NSString).length)
        return regex.firstMatch(in: trimmed, options: [], range: nsRange) != nil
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
