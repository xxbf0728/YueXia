import Foundation

struct ParsedBookMetadata {
    let title: String
    let author: String?
    let originalTitle: String?
}

enum FilenameMetadataParser {
    private static let knownExts: Set<String> = ["txt", "cbz", "zip"]
    private static let comicPatternRegex = try? NSRegularExpression(
        pattern: #"^\s*([^\[【《》]*)\s*(?:[\[【]([^\]】]+)[\]】])?\s*([^\[【《》]*)《([^》]+)》\s*(?:[\[【]([^\]】]+)[\]】])?(.*)$"#
    )
    private static let novelBracketPatternRegex = try? NSRegularExpression(
        pattern: #"^\s*([^\[【《》]*?)\s*[\[【]([^\]】]+)[\]】]\s*([^《》]*?)《([^》]+)》(.*)$"#
    )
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

    private static func parseComic(_ name: String) -> ParsedBookMetadata {
        // 匹配 [作者]《漫画名》[原名]（兼容中文方括号【】、前导 Emoji 及末尾附带 Emoji）
        if let regex = comicPatternRegex,
           let m = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let titleRange = Range(m.range(at: 4), in: name) {
            let preBracket = Range(m.range(at: 1), in: name).map { String(name[$0]) } ?? ""
            let postBracket = Range(m.range(at: 3), in: name).map { String(name[$0]) } ?? ""
            let nonBracketPrefix = preBracket + postBracket
            let trailing = Range(m.range(at: 6), in: name).map { String(name[$0]) } ?? ""
            if !nonBracketPrefix.contains(where: { !$0.isWhitespace && !isEmojiCharacter($0) }),
               !trailing.contains(where: { !$0.isWhitespace && !isEmojiCharacter($0) }) {
                let rawTitle = String(name[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let title = prependLeadingEmojis(from: nonBracketPrefix, to: rawTitle)
                let author = Range(m.range(at: 2), in: name)
                    .map { String(name[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .flatMap { $0.isEmpty ? nil : $0 }
                let orig = Range(m.range(at: 5), in: name)
                    .map { String(name[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .flatMap { $0.isEmpty ? nil : $0 }
                return ParsedBookMetadata(title: title.isEmpty ? name : title, author: author, originalTitle: orig)
            }
        }
        return ParsedBookMetadata(title: name, author: nil, originalTitle: nil)
    }

    private static func parseNovel(_ name: String) -> ParsedBookMetadata {
        // 优先匹配 [作者]《小说名》（兼容中英文方括号、空格及前后 Emoji）
        if let regex = novelBracketPatternRegex,
           let m = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
           let titleRange = Range(m.range(at: 4), in: name) {
            let preBracket = Range(m.range(at: 1), in: name).map { String(name[$0]) } ?? ""
            let postBracket = Range(m.range(at: 3), in: name).map { String(name[$0]) } ?? ""
            let nonBracketPrefix = preBracket + postBracket
            let trailing = Range(m.range(at: 5), in: name).map { String(name[$0]) } ?? ""
            if !nonBracketPrefix.contains(where: { !$0.isWhitespace && !isEmojiCharacter($0) }),
               !trailing.contains(where: { !$0.isWhitespace && !isEmojiCharacter($0) }) {
                let rawTitle = String(name[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let title = prependLeadingEmojis(from: nonBracketPrefix, to: rawTitle)
                let author = Range(m.range(at: 2), in: name)
                    .map { String(name[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .flatMap { $0.isEmpty ? nil : $0 }
                return ParsedBookMetadata(title: title.isEmpty ? name : title, author: author, originalTitle: nil)
            }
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
