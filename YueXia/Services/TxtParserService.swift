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
        TxtEncodingOption(rawValue: String.Encoding.utf16LittleEndian.rawValue, title: "UTF-16 LE"),
        TxtEncodingOption(rawValue: String.Encoding.utf16BigEndian.rawValue, title: "UTF-16 BE"),
        TxtEncodingOption(rawValue: big5Raw, title: "Big5 (繁体中文)")
    ]
}

final class TxtParserService: @unchecked Sendable {
    static let shared = TxtParserService()

    private init() {}

    // MARK: - Async APIs

    func loadTextAsync(from url: URL, preferredEncodingRaw: UInt? = nil) async throws -> (text: String, encodingRaw: UInt, isLossy: Bool) {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try self.loadText(from: url, preferredEncodingRaw: preferredEncodingRaw)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func segmentChaptersAsync(in text: String, config: TxtChapterRuleConfig) async -> [ChapterItem] {
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [ChapterItem]() }
            return self.segmentChapters(in: text, config: config)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func segmentChaptersWithStatusAsync(in text: String, config: TxtChapterRuleConfig) async -> (chapters: [ChapterItem], usedFallback: Bool) {
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return ([ChapterItem](), false) }
            return self.segmentChaptersWithStatus(in: text, config: config)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func detectSmartPlansAsync(in text: String, fallbackChunkSize: Int = 5000) async -> [SmartChapterPlan] {
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [SmartChapterPlan]() }
            return self.detectSmartPlans(in: text, fallbackChunkSize: fallbackChunkSize)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func splitByWordCountAsync(in text: String, targetSize: Int = 5000) async -> SmartChapterPlan {
        let task = Task.detached(priority: .userInitiated) {
            self.splitByWordCount(in: text, targetSize: targetSize)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func segmentByCustomRegexAsync(
        in text: String,
        pattern: String,
        fallbackChunkSize: Int = 5000
    ) async -> (chapters: [ChapterItem], matchedCount: Int, usedFallback: Bool) {
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return ([ChapterItem](), 0, false) }
            return self.segmentByCustomRegex(in: text, pattern: pattern, fallbackChunkSize: fallbackChunkSize)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func searchAsync(query: String, in fullText: String, chapters: [ChapterItem], maxResults: Int = 120, preferences: ReaderPreferences? = nil) async -> [ChapterSearchHit] {
        let task = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return [ChapterSearchHit]() }
            return self.search(query: query, in: fullText, chapters: chapters, maxResults: maxResults, preferences: preferences)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Text Loading & Decoding (UTF-8 -> GB18030 -> UTF-16 -> Big5)

    func loadText(from url: URL, preferredEncodingRaw: UInt? = nil) throws -> (text: String, encodingRaw: UInt, isLossy: Bool) {
        let data = try Data(contentsOf: url)
        return decodeText(from: data, preferredEncodingRaw: preferredEncodingRaw)
    }

    func decodeText(from data: Data, preferredEncodingRaw: UInt? = nil) -> (text: String, encodingRaw: UInt, isLossy: Bool) {
        if let preferredEncodingRaw {
            let enc = String.Encoding(rawValue: preferredEncodingRaw)
            if let decoded = String(data: data, encoding: enc) {
                return (normalizeLineEndings(decoded), preferredEncodingRaw, false)
            }
        }

        // BOM Detection
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let str = String(data: data.dropFirst(3), encoding: .utf8) {
            return (normalizeLineEndings(str), String.Encoding.utf8.rawValue, false)
        }
        if data.starts(with: [0xFF, 0xFE]),
           let str = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
            return (normalizeLineEndings(str), String.Encoding.utf16LittleEndian.rawValue, false)
        }
        if data.starts(with: [0xFE, 0xFF]),
           let str = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
            return (normalizeLineEndings(str), String.Encoding.utf16BigEndian.rawValue, false)
        }

        // Catch BOM-less UTF-16 early so NUL bytes are not misdecoded as UTF-8 or GB18030
        let bomlessUTF16 = detectBOMlessUTF16(in: data)
        if bomlessUTF16 == nil {
            // 1. UTF-8
            if let utf8 = String(data: data, encoding: .utf8) {
                return (normalizeLineEndings(utf8), String.Encoding.utf8.rawValue, false)
            }

            // 2. GB18030 / GBK
            let gbEncoding = String.Encoding(rawValue: TxtEncodingOption.gb18030Raw)
            if let gb = String(data: data, encoding: gbEncoding) {
                return (normalizeLineEndings(gb), TxtEncodingOption.gb18030Raw, false)
            }
        }

        // 3. UTF-16 (BOM-less heuristic)
        if let utf16Detected = bomlessUTF16 {
            return (normalizeLineEndings(utf16Detected.0), utf16Detected.1, false)
        }

        // 4. Big5
        let big5Encoding = String.Encoding(rawValue: TxtEncodingOption.big5Raw)
        if let big5 = String(data: data, encoding: big5Encoding) {
            return (normalizeLineEndings(big5), TxtEncodingOption.big5Raw, false)
        }

        // Final UTF-16 fallback for pure-CJK BOM-less UTF-16
        if data.count.isMultiple(of: 2), let utf16 = String(data: data, encoding: .utf16) {
            return (normalizeLineEndings(utf16), String.Encoding.utf16.rawValue, false)
        }

        // Lossy UTF-8 fallback
        return (normalizeLineEndings(String(decoding: data, as: UTF8.self)), String.Encoding.utf8.rawValue, true)
    }

    private func detectBOMlessUTF16(in data: Data) -> (String, UInt)? {
        guard data.count >= 4, data.count % 2 == 0 else { return nil }
        let sampleCount = min(data.count, 4096)
        var evenNuls = 0
        var oddNuls = 0
        var i = 0
        while i + 1 < sampleCount {
            if data[data.startIndex + i] == 0x00 { evenNuls += 1 }
            if data[data.startIndex + i + 1] == 0x00 { oddNuls += 1 }
            i += 2
        }
        guard evenNuls + oddNuls > 0 else { return nil }

        if oddNuls >= 2 && oddNuls > evenNuls * 2,
           let str = String(data: data, encoding: .utf16LittleEndian) {
            return (str, String.Encoding.utf16LittleEndian.rawValue)
        }
        if evenNuls >= 2 && evenNuls > oddNuls * 2,
           let str = String(data: data, encoding: .utf16BigEndian) {
            return (str, String.Encoding.utf16BigEndian.rawValue)
        }
        return nil
    }

    // MARK: - SmartChapterSplitter Integration

    func mapSmartItemsToChapters(_ items: [SmartChapterItem]) -> [ChapterItem] {
        guard !items.isEmpty else {
            return [ChapterItem(index: 0, title: "正文", startOffset: 0, endOffset: 0)]
        }
        return items.enumerated().map { idx, item in
            ChapterItem(
                index: idx,
                title: item.title,
                startOffset: item.range.location,
                endOffset: NSMaxRange(item.range),
                isVolume: item.isVolume,
                isSpecial: item.isSpecial
            )
        }
    }

    func detectSmartPlans(in text: String, fallbackChunkSize: Int = 5000) -> [SmartChapterPlan] {
        SmartChapterSplitter.detect(text: text, fallbackChunkSize: fallbackChunkSize)
    }

    func splitByWordCount(in text: String, targetSize: Int = 5000) -> SmartChapterPlan {
        SmartChapterSplitter.splitByWordCount(nsText: text as NSString, targetSize: targetSize)
    }

    func segmentByCustomRegex(
        in text: String,
        pattern: String,
        fallbackChunkSize: Int = 5000
    ) -> (chapters: [ChapterItem], matchedCount: Int, usedFallback: Bool) {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else {
            return ([ChapterItem(index: 0, title: "正文", startOffset: 0, endOffset: 0)], 0, false)
        }

        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let regex = try? NSRegularExpression(pattern: trimmed, options: [.anchorsMatchLines]) else {
            let fallback = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: fallbackChunkSize)
            return (mapSmartItemsToChapters(fallback.chapters), 0, true)
        }

        let fullRange = NSRange(location: 0, length: totalLength)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else {
            let fallback = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: fallbackChunkSize)
            return (mapSmartItemsToChapters(fallback.chapters), 0, true)
        }

        var chapters: [ChapterItem] = []
        let firstLocation = matches[0].range.location
        if firstLocation > 80 {
            chapters.append(
                ChapterItem(
                    index: 0,
                    title: "前言",
                    startOffset: 0,
                    endOffset: firstLocation,
                    isSpecial: true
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

        if chapters.isEmpty {
            let fallback = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: fallbackChunkSize)
            return (mapSmartItemsToChapters(fallback.chapters), 0, true)
        }
        return (chapters, matches.count, false)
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

        switch config.preset {
        case .fixedLength:
            let plan = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: config.chunkSize)
            return (mapSmartItemsToChapters(plan.chapters), false)

        case .custom:
            let result = segmentByCustomRegex(
                in: text,
                pattern: config.customPattern,
                fallbackChunkSize: config.chunkSize
            )
            return (result.chapters, result.usedFallback)

        case .smartAuto:
            if config.selectedSmartPlanID == "word_count" {
                let plan = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: config.chunkSize)
                return (mapSmartItemsToChapters(plan.chapters), true)
            }
            let plans = SmartChapterSplitter.detect(text: text, fallbackChunkSize: config.chunkSize)
            if let chosen = plans.first(where: { $0.id == config.selectedSmartPlanID }) {
                return (mapSmartItemsToChapters(chosen.chapters), chosen.id == "word_count")
            }
            if let savedPattern = config.inferredPattern?.trimmingCharacters(in: .whitespacesAndNewlines),
               !savedPattern.isEmpty {
                let regexResult = segmentByCustomRegex(
                    in: text,
                    pattern: savedPattern,
                    fallbackChunkSize: config.chunkSize
                )
                if !regexResult.usedFallback {
                    return (regexResult.chapters, false)
                }
            }
            if let best = plans.first {
                return (mapSmartItemsToChapters(best.chapters), best.id == "word_count")
            }
            let fallback = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: config.chunkSize)
            return (mapSmartItemsToChapters(fallback.chapters), true)

        case .chineseTraditional:
            return selectLegacyPreset(
                in: text,
                nsText: nsText,
                preferredIDs: ["zh_std", "zh_vol_chap", "zh_no_di"],
                fallbackChunkSize: config.chunkSize
            )

        case .englishChapter:
            return selectLegacyPreset(
                in: text,
                nsText: nsText,
                preferredIDs: ["en_chap"],
                fallbackChunkSize: config.chunkSize
            )

        case .numericHeading:
            return selectLegacyPreset(
                in: text,
                nsText: nsText,
                preferredIDs: ["bracket", "num_sep", "pure_num"],
                fallbackChunkSize: config.chunkSize
            )
        }
    }

    private func selectLegacyPreset(
        in text: String,
        nsText: NSString,
        preferredIDs: [String],
        fallbackChunkSize: Int
    ) -> (chapters: [ChapterItem], usedFallback: Bool) {
        let plans = SmartChapterSplitter.detect(text: text, fallbackChunkSize: fallbackChunkSize)
        let chosen = plans.first(where: { preferredIDs.contains($0.id) }) ?? plans.first
        if let chosen {
            return (mapSmartItemsToChapters(chosen.chapters), chosen.id == "word_count")
        }
        let fallback = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: fallbackChunkSize)
        return (mapSmartItemsToChapters(fallback.chapters), true)
    }

    // MARK: - Chapter Text Extraction & Formatting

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

    private static let chapterLineTrimChars = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{3000}"))

    func formatChapterText(_ raw: String, chapterTitle: String? = nil) -> String {
        let normalized = normalizeLineEndings(raw)
        let trimChars = Self.chapterLineTrimChars
        let rawLines = normalized.components(separatedBy: "\n")

        var startIdx = 0
        var endIdx = rawLines.count - 1
        while startIdx <= endIdx && rawLines[startIdx].trimmingCharacters(in: trimChars).isEmpty {
            startIdx += 1
        }
        while endIdx >= startIdx && rawLines[endIdx].trimmingCharacters(in: trimChars).isEmpty {
            endIdx -= 1
        }
        guard startIdx <= endIdx else { return "" }

        let firstTrimmed = rawLines[startIdx].trimmingCharacters(in: trimChars)
        let hasHeading = isChapterHeadingLine(firstTrimmed, chapterTitle: chapterTitle)

        var result: [String] = []
        result.reserveCapacity(endIdx - startIdx + 1)
        var pendingBlankLine = false

        for idx in startIdx...endIdx {
            let trimmed = rawLines[idx].trimmingCharacters(in: trimChars)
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
                result.append(idx == startIdx ? firstTrimmed : trimmed)
            }
        }

        return result.joined(separator: "\n")
    }

    private static let allBuiltInHeadingRegex: NSRegularExpression? = {
        let numChars = #"[0-9０-９〇零一二两兩三四五六七八九十百千万壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬]+"#
        let romanChars = #"(?=[MDCLXVI])M{0,3}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,4})"#
        let unicodeRomanChars = #"[Ⅰ-ⅫⅬⅭⅮⅯⅰ-ⅿ]+"#
        let patterns = [
            #"^第\s*\#(numChars)\s*[章回节節集幕话話折](?:[\s:：、.\-—–].*|\S.*)?$"#,
            #"^(?:第\s*\#(numChars)\s*[卷篇部]|卷\s*\#(numChars))\s+.*第\s*\#(numChars)\s*[章回节節集幕话話].*$"#,
            #"^(?i)(?:chapter|chap\.?|ch\.?|episode|ep\.?|section|sec\.?|act)\s+([0-9]+|[ivxlcdm]+)(?![a-z])(?:[\s:：.\-—–].*)?$"#,
            #"^(\#(numChars))\s*[章回节節集幕话話](?:[\s:：、.\-—–].*|\S.*)?$"#,
            #"^[【\[（(〔]\s*(\#(numChars)|(?i:\#(romanChars))|\#(unicodeRomanChars))\s*[】\]）)〕](?:[\s:：、.\-—–].*|\S.*)?$"#,
            #"^(\#(numChars)|(?i:\#(romanChars))|\#(unicodeRomanChars))\s*[.、:：\-—–]\s*\S.*$"#,
            #"^(?:第\s*\#(numChars)\s*[卷篇部辑輯]|卷\s*\#(numChars)|(?i)(?:volume|vol\.?|book|part)\s+[0-9ivxlcdm]+)(?:[\s:：、.\-—–].*)?$"#,
            #"^(?:楔子|序章|序言|序幕|引子|前言|终章|終章|尾声|尾聲|后记|後記|完本感言|番外|特典|后日谈|(?i)(?:prologue|epilogue|interlude|afterword|extra))(?:[\s:：、.\-—–·/【\[（(〔《「『0-9０-９〇零一二两兩三四五六七八九十百千万上中下].*)?$"#
        ]
        return try? NSRegularExpression(pattern: patterns.joined(separator: "|"), options: [.anchorsMatchLines])
    }()

    func isChapterHeadingLine(_ line: String, chapterTitle: String? = nil) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { return false }
        if let chapterTitle {
            let trimmedTitle = chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty,
               trimmedTitle != "卷首 / 序言",
               trimmedTitle != "前言",
               trimmedTitle != "正文",
               trimmed == trimmedTitle {
                return true
            }
        }
        guard let regex = Self.allBuiltInHeadingRegex else { return false }
        let nsRange = NSRange(location: 0, length: (trimmed as NSString).length)
        return regex.firstMatch(in: trimmed, options: [], range: nsRange) != nil
    }

    // MARK: - Search & Utilities

    func search(query: String, in fullText: String, chapters: [ChapterItem], maxResults: Int = 120, preferences: ReaderPreferences? = nil) -> [ChapterSearchHit] {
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
            if Task.isCancelled { break }
            let formatted = formatChapterText(rawChapter, chapterTitle: chapter.title)
            let chapterStr = (preferences.map {
                TxtTextProcessor.process(formatted, preferences: $0, chapterTitle: chapter.title)
            } ?? formatted) as NSString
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

    private func normalizeLineEndings(_ input: String) -> String {
        guard input.utf8.contains(0x0D) else { return input }
        return input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}
