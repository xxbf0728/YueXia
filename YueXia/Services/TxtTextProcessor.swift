import Foundation

enum TxtTextProcessor {
    private static let simplifiedTransform = StringTransform("Hant-Hans")
    private static let traditionalTransform = StringTransform("Hans-Hant")

    private static let headingRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:第[零一二三四五六七八九十百千万两〇0-9]+[章节卷回部篇集话]|Chapter\s+\d+|序章|楔子|前言|后记|尾声|番外)"#,
        options: [.caseInsensitive]
    )

    private static let extraBlankLinesRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\n{3,}"#,
        options: []
    )

    private static let sentenceEndingChars: Set<Character> = [
        "。", "！", "？", "…", "”", "」", "』", "’", "）", "】", "》",
        "—", "～", "~", "：", ":", ".", "!", "?", "\"", "'", ")", "]"
    ]

    private static let horizontalWhitespace: Set<Character> = [" ", "\t", "\u{3000}", "\u{00A0}"]

    private static let regexCacheLock = NSLock()
    private static var regexCache: [String: NSRegularExpression] = [:]
    private static var regexCacheOrder: [String] = []
    private static let maxCachedRegexes = 64

    static func process(_ text: String, preferences: ReaderPreferences, chapterTitle: String? = nil) -> String {
        guard !text.isEmpty, preferences.hasActiveNovelTextProcessing else {
            return text
        }

        var result = text
        if preferences.novelEnableTextCleanup {
            result = applyCleanupRules(result, rules: preferences.novelCleanupRules)
        }
        if preferences.novelSmartReflow {
            result = smartReflow(result, chapterTitle: chapterTitle)
        }
        if preferences.novelScriptConversion != .none {
            result = convertScript(result, mode: preferences.novelScriptConversion)
        }
        return result
    }

    static func convertScript(_ text: String, mode: NovelScriptConversion) -> String {
        guard !text.isEmpty else { return text }
        switch mode {
        case .none:
            return text
        case .toSimplified:
            return text.applyingTransform(simplifiedTransform, reverse: false) ?? text
        case .toTraditional:
            return text.applyingTransform(traditionalTransform, reverse: false) ?? text
        }
    }

    static func applyCleanupRules(_ text: String, rules: [NovelCleanupRule],
                                  track: ((String, NSRegularExpression, String) -> Void)? = nil) -> String {
        guard !text.isEmpty else { return text }
        let activeRules = rules.filter { $0.isEnabled && !$0.pattern.isEmpty }
        guard !activeRules.isEmpty else { return text }

        var result = normalizeNewlines(text)
        var didChange = false

        for rule in activeRules {
            if rule.isRegex {
                guard let regex = compiledRegex(for: rule.pattern) else { continue }
                let nsRange = NSRange(location: 0, length: (result as NSString).length)
                let replaced = regex.stringByReplacingMatches(
                    in: result,
                    options: [],
                    range: nsRange,
                    withTemplate: rule.replacement
                )
                if replaced != result {
                    track?(result, regex, rule.replacement)
                    result = replaced
                    didChange = true
                }
            } else {
                let replaced = result.replacingOccurrences(of: rule.pattern, with: rule.replacement)
                if replaced != result {
                    if let track, let literal = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: rule.pattern)) {
                        track(result, literal, NSRegularExpression.escapedTemplate(for: rule.replacement))
                    }
                    result = replaced
                    didChange = true
                }
            }
        }

        if didChange {
            if let collapse = extraBlankLinesRegex {
                let fullRange = NSRange(location: 0, length: (result as NSString).length)
                track?(result, collapse, "\n\n")
                result = collapse.stringByReplacingMatches(in: result, options: [], range: fullRange, withTemplate: "\n\n")
            }
            if let track, result.hasPrefix("\n"), let leading = try? NSRegularExpression(pattern: #"^\n+"#) {
                track(result, leading, "")
            }
            while result.hasPrefix("\n") {
                result.removeFirst()
            }
        }

        return result
    }

    static func smartReflow(_ text: String, chapterTitle: String? = nil) -> String {
        guard !text.isEmpty else { return text }
        let normalized = normalizeNewlines(text)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let normalizedTitle = chapterTitle.map { trimHorizontalWhitespace($0) }

        var output: [String] = []
        var lastParagraphWasHeading = false
        var hasPendingBlankLine = false
        var seenFirstNonEmpty = false

        for rawSub in lines {
            let rawLine = String(rawSub)
            let trimmed = trimHorizontalWhitespace(rawLine)

            if trimmed.isEmpty {
                if seenFirstNonEmpty {
                    hasPendingBlankLine = true
                }
                continue
            }

            let isFirstNonEmpty = !seenFirstNonEmpty
            seenFirstNonEmpty = true
            let currentIsHeading = isLikelyHeading(trimmed, isFirstLine: isFirstNonEmpty, chapterTitle: normalizedTitle)

            if !hasPendingBlankLine,
               !output.isEmpty,
               !lastParagraphWasHeading,
               !currentIsHeading,
               !hasParagraphIndent(rawLine),
               let prev = output.last,
               !prev.isEmpty,
               !endsWithParagraphBoundary(prev) {
                let separator = needsASCIIWordSpace(between: prev, and: trimmed) ? " " : ""
                output[output.count - 1] = prev + separator + trimmed
                lastParagraphWasHeading = false
            } else {
                if hasPendingBlankLine && !output.isEmpty {
                    output.append("")
                }
                output.append(trimmed)
                lastParagraphWasHeading = currentIsHeading
            }

            hasPendingBlankLine = false
        }

        while let last = output.last, last.isEmpty {
            output.removeLast()
        }

        return output.joined(separator: "\n")
    }

    static func validateRegex(_ pattern: String) -> String? {
        guard !pattern.isEmpty else { return nil }
        do {
            _ = try NSRegularExpression(pattern: pattern, options: [])
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Private Helpers

    private static func normalizeNewlines(_ text: String) -> String {
        guard text.contains("\r") else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func compiledRegex(for pattern: String) -> NSRegularExpression? {
        regexCacheLock.lock()
        defer { regexCacheLock.unlock() }

        if let cached = regexCache[pattern] {
            if let idx = regexCacheOrder.firstIndex(of: pattern) {
                regexCacheOrder.remove(at: idx)
            }
            regexCacheOrder.append(pattern)
            return cached
        }

        guard let compiled = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }

        regexCache[pattern] = compiled
        regexCacheOrder.append(pattern)
        while regexCacheOrder.count > maxCachedRegexes {
            let evicted = regexCacheOrder.removeFirst()
            regexCache.removeValue(forKey: evicted)
        }
        return compiled
    }

    private static func trimHorizontalWhitespace(_ line: String) -> String {
        var start = line.startIndex
        var end = line.endIndex

        while start < end && horizontalWhitespace.contains(line[start]) {
            start = line.index(after: start)
        }
        while end > start {
            let prev = line.index(before: end)
            if horizontalWhitespace.contains(line[prev]) {
                end = prev
            } else {
                break
            }
        }
        return String(line[start..<end])
    }

    private static func hasParagraphIndent(_ rawLine: String) -> Bool {
        if rawLine.hasPrefix("\u{3000}") || rawLine.hasPrefix("\t") {
            return true
        }
        var leadingSpaces = 0
        for ch in rawLine {
            if ch == " " {
                leadingSpaces += 1
                if leadingSpaces >= 2 { return true }
            } else {
                break
            }
        }
        return false
    }

    private static func isLikelyHeading(_ trimmed: String, isFirstLine: Bool, chapterTitle: String?) -> Bool {
        if isFirstLine, let title = chapterTitle, !title.isEmpty, trimmed == title {
            return true
        }
        guard trimmed.count <= 45, let regex = headingRegex else { return false }
        let range = NSRange(location: 0, length: (trimmed as NSString).length)
        return regex.firstMatch(in: trimmed, options: [], range: range) != nil
    }

    private static func endsWithParagraphBoundary(_ trimmed: String) -> Bool {
        guard let last = trimmed.last else { return true }
        return sentenceEndingChars.contains(last)
    }

    private static func needsASCIIWordSpace(between previous: String, and next: String) -> Bool {
        guard let prevScalar = previous.unicodeScalars.last,
              let nextScalar = next.unicodeScalars.first else {
            return false
        }
        return isASCIIAlphanumeric(prevScalar) && isASCIIAlphanumeric(nextScalar)
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }
}
