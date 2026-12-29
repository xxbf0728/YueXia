import Foundation

struct ParsedBookMetadata {
    let title: String
    let author: String?
    let originalTitle: String?
}

enum FilenameMetadataParser {
    private static let knownExts: Set<String> = ["txt", "cbz", "zip"]
    private static let novelAuthorLabelRegex = try? NSRegularExpression(pattern: #"作者\s*[:：]\s*"#)
    private static let cleanAuthorPrefixRegex = try? NSRegularExpression(
        pattern: #"^(?:作者\s*[:：]?|by\s*|[-—–_·/]+)\s*"#,
        options: [.caseInsensitive]
    )
    private static let cleanAuthorSuffixRegex = try? NSRegularExpression(
        pattern: #"[\s\[【(（]*(?:完结|全本|精校|校对|无错|未删节|无删减|加番外|含番外|番外|txt|epub)[\]】)）\s]*$"#,
        options: [.caseInsensitive]
    )
    private static let cleanAuthorTrimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "-—–_·/:："))

    static func parse(rawName: String, isComic: Bool) -> ParsedBookMetadata {
        var base = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (base as NSString).pathExtension.lowercased()
        if knownExts.contains(ext) {
            base = (base as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return isComic ? parseComic(base) : parseNovel(base)
    }

    private static func isEmojiCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            $0.properties.isEmojiPresentation
                || ($0.properties.isEmoji && $0.value > 0x238C)
                || $0.value == 0x20E3
        }
    }

    private static func extractEmojis(from text: String) -> String {
        String(text.filter { isEmojiCharacter($0) })
    }

    private static func prependLeadingEmojis(from prefix: String, to title: String) -> String {
        guard !title.isEmpty else { return title }
        let leadingEmojis = extractEmojis(from: prefix)
        guard !leadingEmojis.isEmpty else { return title }
        if title.hasPrefix(leadingEmojis) {
            return title
        }
        return leadingEmojis + title
    }

    private static func parseBracketedBookTitle(
        _ name: String,
        requireAuthorBracket: Bool,
        allowOriginalTitleBracket: Bool
    ) -> ParsedBookMetadata? {
        guard name.contains("《"), name.contains("》") else {
            return nil
        }

        var idx = name.startIndex
        var nonBracketPrefix = ""

        while idx < name.endIndex {
            let ch = name[idx]
            if ch == "[" || ch == "【" || ch == "《" {
                break
            }
            guard ch.isWhitespace || isEmojiCharacter(ch) else {
                return nil
            }
            nonBracketPrefix.append(ch)
            idx = name.index(after: idx)
        }

        var author: String?
        if idx < name.endIndex && (name[idx] == "[" || name[idx] == "【") {
            let contentStart = name.index(after: idx)
            guard let closeIdx = name[contentStart...].firstIndex(where: { $0 == "]" || $0 == "】" }),
                  closeIdx > contentStart else {
                return nil
            }
            let trimmedAuthor = String(name[contentStart..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            author = trimmedAuthor.isEmpty ? nil : trimmedAuthor
            idx = name.index(after: closeIdx)

            while idx < name.endIndex && name[idx] != "《" {
                let ch = name[idx]
                guard ch.isWhitespace || isEmojiCharacter(ch) else {
                    return nil
                }
                nonBracketPrefix.append(ch)
                idx = name.index(after: idx)
            }
        } else if requireAuthorBracket {
            return nil
        }

        guard idx < name.endIndex, name[idx] == "《" else {
            return nil
        }
        let titleStart = name.index(after: idx)
        guard let titleEnd = name[titleStart...].firstIndex(of: "》"),
              titleEnd > titleStart else {
            return nil
        }
        let rawTitle = String(name[titleStart..<titleEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        idx = name.index(after: titleEnd)

        var originalTitle: String?
        if allowOriginalTitleBracket {
            while idx < name.endIndex && name[idx].isWhitespace {
                idx = name.index(after: idx)
            }
            if idx < name.endIndex && (name[idx] == "[" || name[idx] == "【") {
                let contentStart = name.index(after: idx)
                guard let closeIdx = name[contentStart...].firstIndex(where: { $0 == "]" || $0 == "】" }),
                      closeIdx > contentStart else {
                    return nil
                }
                let trimmedOrig = String(name[contentStart..<closeIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                originalTitle = trimmedOrig.isEmpty ? nil : trimmedOrig
                idx = name.index(after: closeIdx)
            }
        }

        let trailing = name[idx...]
        guard !trailing.contains(where: { !$0.isWhitespace && !isEmojiCharacter($0) }) else {
            return nil
        }

        let title = prependLeadingEmojis(from: nonBracketPrefix, to: rawTitle)
        return ParsedBookMetadata(title: title.isEmpty ? name : title, author: author, originalTitle: originalTitle)
    }

    private static func parseComic(_ name: String) -> ParsedBookMetadata {
        guard name.contains("《"), name.contains("》") else {
            return ParsedBookMetadata(title: name, author: nil, originalTitle: nil)
        }
        // 匹配 [作者]《漫画名》[原名]（兼容中文方括号【】、前导 Emoji 及末尾附带 Emoji）
        if let parsed = parseBracketedBookTitle(
            name,
            requireAuthorBracket: false,
            allowOriginalTitleBracket: true
        ) {
            return parsed
        }
        return ParsedBookMetadata(title: name, author: nil, originalTitle: nil)
    }

    private static func parseNovel(_ name: String) -> ParsedBookMetadata {
        // 优先匹配 [作者]《小说名》（兼容中英文方括号、空格及前后 Emoji）
        if let parsed = parseBracketedBookTitle(
            name,
            requireAuthorBracket: true,
            allowOriginalTitleBracket: false
        ) {
            return parsed
        }
        if let start = name.firstIndex(of: "《"),
           let end = name[name.index(after: start)...].firstIndex(of: "》") {
            let prefix = String(name[..<start])
            let rawTitle = String(name[name.index(after: start)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = prependLeadingEmojis(from: prefix, to: rawTitle)
            let tail = String(name[name.index(after: end)...])
            let author = cleanAuthor(tail)
            return ParsedBookMetadata(title: title.isEmpty ? name : title, author: author, originalTitle: nil)
        }
        if let regex = novelAuthorLabelRegex,
           let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let range = Range(match.range, in: name) {
            let title = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let author = cleanAuthor(String(name[range.upperBound...]))
            return ParsedBookMetadata(title: title.isEmpty ? name : title, author: author, originalTitle: nil)
        }
        return ParsedBookMetadata(title: name, author: nil, originalTitle: nil)
    }

    private static func cleanAuthor(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉前缀（作者：/ by / - 等）
        if let prefixRegex = cleanAuthorPrefixRegex {
            s = prefixRegex.stringByReplacingMatches(
                in: s,
                options: [],
                range: NSRange(s.startIndex..., in: s),
                withTemplate: ""
            )
        }
        // 去掉末尾常见杂词（完结/全本/精校/番外/TXT/EPUB 等）
        if let suffixRegex = cleanAuthorSuffixRegex {
            s = suffixRegex.stringByReplacingMatches(
                in: s,
                options: [],
                range: NSRange(s.startIndex..., in: s),
                withTemplate: ""
            )
        }
        s = s.trimmingCharacters(in: cleanAuthorTrimSet)
        guard !s.isEmpty else { return nil }
        let hasMeaningfulChar = s.contains { ch in
            !ch.isWhitespace
                && !isEmojiCharacter(ch)
                && ch.unicodeScalars.contains { scalar in
                    CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                }
        }
        guard hasMeaningfulChar else { return nil }
        return s
    }
}
