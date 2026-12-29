import Foundation

enum NovelBookmarkSnippetExtractor {
    private static let leadingPunct = CharacterSet(charactersIn: "，。！？；：、”’）】》,.!?;:)")
    private static let sentenceEnd = CharacterSet(charactersIn: "。！？…”’")

    static func extract(
        pageText: String,
        chapterTitle: String?,
        startsMidParagraph: Bool? = nil
    ) -> String {
        let normalized = pageText.replacingOccurrences(of: "\r\n", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        var paragraphs = rawLines.map {
            $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}")))
        }.filter { !$0.isEmpty }
        guard !paragraphs.isEmpty else { return "" }

        // 1. 跳过重复章节头
        var skippedHeading = false
        if let ch = chapterTitle?.replacingOccurrences(of: " ", with: ""), !ch.isEmpty,
           paragraphs[0].replacingOccurrences(of: " ", with: "") == ch, paragraphs.count > 1 {
            paragraphs.removeFirst()
            skippedHeading = true
        }

        // 2. 判断页首是否为跨页残句
        let first = paragraphs[0]
        let isLikelyFragment: Bool
        if let startsMidParagraph {
            isLikelyFragment = !skippedHeading && startsMidParagraph
        } else {
            let startsWithPunct = first.unicodeScalars.first.map { leadingPunct.contains($0) } ?? false
            let rawLeadingTrim = normalized.trimmingCharacters(in: .newlines)
            let hasParagraphIndent = rawLeadingTrim.hasPrefix("\u{3000}") || rawLeadingTrim.hasPrefix("  ")
            isLikelyFragment = startsWithPunct || (!hasParagraphIndent && first.count <= 15)
        }

        var prefix = ""
        if isLikelyFragment {
            if paragraphs.count > 1 {
                paragraphs.removeFirst()
            } else {
                prefix = "……"
            }
        }

        // 3. 拼合短对话并截断到自然句末（约 50-65 字）
        var combined = paragraphs[0]
        var idx = 1
        while combined.count < 16 && idx < paragraphs.count {
            combined += " " + paragraphs[idx]
            idx += 1
        }
        var result = prefix + combined
        if result.count > 65 {
            let endIdx = result.index(result.startIndex, offsetBy: 65)
            let slice = String(result[..<endIdx])
            if let lastPunct = slice.rangeOfCharacter(from: sentenceEnd, options: .backwards),
               slice.distance(from: slice.startIndex, to: lastPunct.lowerBound) >= 30 {
                result = String(slice[...lastPunct.lowerBound])
            } else {
                result = slice + "…"
            }
        }
        return result
    }
}
