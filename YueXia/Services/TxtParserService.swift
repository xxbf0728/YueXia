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

    enum AtomicPatternID: String, CaseIterable, Hashable, Sendable {
        case chineseChapter
        case englishLightNovel
        case arabicStandalone
        case arabicDelimited
        case arabicCompact
        case arabicBracketed
        case chineseNumeric
        case chineseBracketed
        case decoratedHeading
    }

    private struct AtomicChapterPattern: Sendable {
        let id: AtomicPatternID
        let name: String
        let pattern: String
        let specificityBonus: Double
    }

    private struct ScoredPatternMatch {
        let id: String
        let atomicID: AtomicPatternID?
        let name: String
        let primaryPattern: String
        let primaryRegex: NSRegularExpression
        let score: Double
        let firstMatchTitle: String
        let isSkeletonFallback: Bool
    }

    private static let sampleUTF16Limit = 400_000
    private static let sampleWindowUTF16Size = 150_000
    private static let clusterMinGap = 80
    private static let skeletonScoreTrigger = 40.0

    static let prologueAndExtraPattern = #"^[ \t\u3000]*(?:序章|序言|序幕|楔子|引子|前言|序|番外(?:篇)?|外传|尾声|后记|终章|终幕|大结局|完结感言|结语|(?i:prologue|epilogue|interlude|afterword|preface|foreword))(?:[ \t\u3000：:、.\-—·0-9０-９一二三四五六七八九十（(【\[].{0,45})?[ \t\u3000]*$"#

    private static let atomicPatterns: [AtomicChapterPattern] = [
        AtomicChapterPattern(
            id: .chineseChapter,
            name: "中文章回",
            pattern: #"^[ \t\u3000]*第[0-9０-９零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟]{1,12}[章回卷节话集篇部幕](?:[ \t\u3000：:、.．\-—·（(【\[].{0,50}|[^，。！？；”"’'\r\n]{0,30})?[ \t\u3000]*$"#,
            specificityBonus: 2.5
        ),
        AtomicChapterPattern(
            id: .englishLightNovel,
            name: "英文 / 轻小说",
            pattern: #"^[ \t\u3000]*(?i:(?:chapter|chap\.?|ch\.?|volume|vol\.?|part|pt\.?|episode|ep\.?|section|sec\.?|act|book)(?:[ \t\u3000.\-_]*\d{1,5}|[ \t\u3000.\-_]+[ivxlcdm]{1,8}))(?:[ \t\u3000:：\-—·\.].{0,55})?[ \t\u3000]*$"#,
            specificityBonus: 2.0
        ),
        AtomicChapterPattern(
            id: .arabicStandalone,
            name: "纯数字独占行",
            pattern: #"^[ \t\u3000]*[0-9０-９]{1,4}[ \t\u3000]*$"#,
            specificityBonus: 0.0
        ),
        AtomicChapterPattern(
            id: .arabicDelimited,
            name: "数字序号标题",
            pattern: #"^[ \t\u3000]*[0-9０-９]{1,4}(?:[\.．、:：\-—][ \t\u3000]*[^\r\n]{0,45}|[ \t\u3000]+[^，。！？；\r\n]{1,40})[ \t\u3000]*$"#,
            specificityBonus: 0.4
        ),
        AtomicChapterPattern(
            id: .arabicCompact,
            name: "数字紧跟标题",
            pattern: #"^[ \t\u3000]*[0-9０-９]{1,4}(?![0-9０-９年月日时分秒点号楼层米克斤元块万亿千百十倍次步岁级届度%％\.．、:：\-—\s])[^\s，。！？；：、”"’'（(\[【\r\n][^\r\n，。！？；]{0,30}[ \t\u3000]*$"#,
            specificityBonus: 0.3
        ),
        AtomicChapterPattern(
            id: .arabicBracketed,
            name: "括号数字序号",
            pattern: #"^[ \t\u3000]*(?:\([0-9０-９]{1,4}\)|（[0-9０-９]{1,4}）|【[0-9０-９]{1,4}】|\[[0-9０-９]{1,4}\])(?:[ \t\u3000：:、.\-—·]*[^\r\n]{0,45})?[ \t\u3000]*$"#,
            specificityBonus: 0.8
        ),
        AtomicChapterPattern(
            id: .chineseNumeric,
            name: "中文数字序号",
            pattern: #"^[ \t\u3000]*[零〇一二三四五六七八九十百千两]{1,6}(?:[ \t\u3000]*$|[、\.．:：\-—][ \t\u3000]*[^\r\n]{0,45}[ \t\u3000]*$|[ \t\u3000]+[^，。！？；\r\n]{1,40}[ \t\u3000]*$)"#,
            specificityBonus: 0.4
        ),
        AtomicChapterPattern(
            id: .chineseBracketed,
            name: "括号中文数字",
            pattern: #"^[ \t\u3000]*(?:\([零〇一二三四五六七八九十百千两]{1,6}\)|（[零〇一二三四五六七八九十百千两]{1,6}）|【[零〇一二三四五六七八九十百千万两]{1,6}】|\[[零〇一二三四五六七八九十百千两]{1,6}\])(?:[ \t\u3000：:、.\-—·]*[^\r\n]{0,45})?[ \t\u3000]*$"#,
            specificityBonus: 0.8
        ),
        AtomicChapterPattern(
            id: .decoratedHeading,
            name: "装饰符标题",
            pattern: #"^[ \t\u3000]*(?:[☆★◆◇●○◎■□▲△▼▽※✦✧❖❀✿➤➢→]+[ \t\u3000、\.．:：\-—]*[^\s☆★◆◇●○◎■□▲△▼▽※✦✧❖❀✿➤➢→=\-—~*#\r\n][^\r\n]{0,49}|(?:={2,}|-{2,}|—{2,}|~{2,}|\*{2,}|#{2,})[ \t\u3000]*[^\s=\-—~*#\r\n][^\r\n=\-—~*#]{0,44}[ \t\u3000]*(?:={2,}|-{2,}|—{2,}|~{2,}|\*{2,}|#{2,})?)[ \t\u3000]*$"#,
            specificityBonus: 1.0
        )
    ]

    private static let compiledAtomicRegexes: [AtomicPatternID: NSRegularExpression] = {
        var map: [AtomicPatternID: NSRegularExpression] = [:]
        for item in atomicPatterns {
            if let regex = try? NSRegularExpression(pattern: item.pattern, options: [.anchorsMatchLines]) {
                map[item.id] = regex
            }
        }
        return map
    }()

    private static let prologueRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: prologueAndExtraPattern, options: [.anchorsMatchLines])
    }()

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

    func detectChapterCandidatesAsync(in text: String, includePrologueAndExtra: Bool = true) async -> [TxtChapterCandidate] {
        await Task.detached(priority: .userInitiated) {
            self.detectChapterCandidates(in: text, includePrologueAndExtra: includePrologueAndExtra)
        }.value
    }

    func isKnownAtomicPattern(_ pattern: String) -> Bool {
        matchKnownAtomicPattern(pattern) != nil
    }

    func normalizedPrimaryPattern(from pattern: String) -> String {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if let customSkeleton = matchSkeletonWithPrologueSuffix(trimmed) {
            return customSkeleton.primaryPattern
        }
        return trimmed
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

        switch config.preset {
        case .smartAuto:
            let selectedPatterns = config.selectedSmartPatterns
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            let matched: [NSTextCheckingResult]
            if !selectedPatterns.isEmpty {
                var compiledPatterns: [(regex: NSRegularExpression, patternID: AtomicPatternID?)] = []
                for pattern in selectedPatterns {
                    if let known = matchKnownAtomicPattern(pattern),
                       let regex = Self.compiledAtomicRegexes[known.patternID] {
                        compiledPatterns.append((regex: regex, patternID: known.patternID))
                    } else if let customSkeleton = matchSkeletonWithPrologueSuffix(pattern),
                              let regex = try? NSRegularExpression(pattern: customSkeleton.primaryPattern, options: [.anchorsMatchLines]) {
                        compiledPatterns.append((regex: regex, patternID: nil))
                    } else if let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) {
                        compiledPatterns.append((regex: regex, patternID: nil))
                    }
                }
                guard !compiledPatterns.isEmpty else {
                    return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                }
                matched = matchMultiplePatterns(
                    patterns: compiledPatterns,
                    includePrologueAndExtra: config.includePrologueAndExtra,
                    in: text,
                    nsText: nsText
                )
            } else {
                let ranked = rankPrimaryPatterns(in: text, nsText: nsText, limit: 8)
                let chosen = selectComplementaryPatterns(from: ranked, in: text, nsText: nsText)
                guard !chosen.isEmpty else {
                    return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                }
                let patterns = chosen.map { (regex: $0.primaryRegex, patternID: $0.atomicID) }
                matched = matchMultiplePatterns(
                    patterns: patterns,
                    includePrologueAndExtra: config.includePrologueAndExtra,
                    in: text,
                    nsText: nsText
                )
            }

            guard !matched.isEmpty else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
            return chapters.isEmpty
                ? (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                : (chapters, false)

        case .chineseTraditional:
            guard let atomic = Self.atomicPatterns.first(where: { $0.id == .chineseChapter }),
                  let regex = Self.compiledAtomicRegexes[.chineseChapter] else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let matched = matchWithOptionalPrologue(
                primaryRegex: regex,
                patternID: atomic.id,
                includePrologueAndExtra: config.includePrologueAndExtra,
                in: text,
                nsText: nsText
            )
            guard !matched.isEmpty else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
            return chapters.isEmpty
                ? (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                : (chapters, false)

        case .englishChapter:
            guard let atomic = Self.atomicPatterns.first(where: { $0.id == .englishLightNovel }),
                  let regex = Self.compiledAtomicRegexes[.englishLightNovel] else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let matched = matchWithOptionalPrologue(
                primaryRegex: regex,
                patternID: atomic.id,
                includePrologueAndExtra: config.includePrologueAndExtra,
                in: text,
                nsText: nsText
            )
            guard !matched.isEmpty else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
            return chapters.isEmpty
                ? (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                : (chapters, false)

        case .numericHeading:
            let numericIDs: Set<AtomicPatternID> = [
                .arabicStandalone, .arabicDelimited, .arabicCompact, .arabicBracketed, .chineseNumeric, .chineseBracketed
            ]
            let numericScored = rankAtomicPatterns(in: text, nsText: nsText, allowedIDs: numericIDs)
            if let bestNumeric = numericScored.first {
                let matched = matchWithOptionalPrologue(
                    primaryRegex: bestNumeric.primaryRegex,
                    patternID: bestNumeric.atomicID,
                    includePrologueAndExtra: false,
                    in: text,
                    nsText: nsText
                )
                if !matched.isEmpty {
                    let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
                    if !chapters.isEmpty {
                        return (chapters, false)
                    }
                }
            }
            return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)

        case .fixedLength:
            return (fixedChunkChapters(totalLength: totalLength, chunkSize: max(1500, config.chunkSize)), false)

        case .custom:
            let trimmed = config.customPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }

            if let known = matchKnownAtomicPattern(trimmed),
               let regex = Self.compiledAtomicRegexes[known.patternID] {
                let matched = matchWithOptionalPrologue(
                    primaryRegex: regex,
                    patternID: known.patternID,
                    includePrologueAndExtra: known.includePrologue,
                    in: text,
                    nsText: nsText
                )
                guard !matched.isEmpty else {
                    return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                }
                let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
                return chapters.isEmpty
                    ? (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                    : (chapters, false)
            }

            if let customSkeleton = matchSkeletonWithPrologueSuffix(trimmed),
               let skeletonRegex = try? NSRegularExpression(pattern: customSkeleton.primaryPattern, options: [.anchorsMatchLines]) {
                let matched = matchWithOptionalPrologue(
                    primaryRegex: skeletonRegex,
                    patternID: nil,
                    includePrologueAndExtra: customSkeleton.includePrologue,
                    in: text,
                    nsText: nsText
                )
                guard !matched.isEmpty else {
                    return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                }
                let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
                return chapters.isEmpty
                    ? (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                    : (chapters, false)
            }

            guard let regex = try? NSRegularExpression(pattern: trimmed, options: [.anchorsMatchLines]) else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let fullRange = NSRange(location: 0, length: totalLength)
            let matchedResults = regex.matches(in: text, options: [], range: fullRange)
            guard !matchedResults.isEmpty else {
                return (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
            }
            let chapters = buildChapters(from: matchedResults, nsText: nsText, totalLength: totalLength)
            return chapters.isEmpty
                ? (fixedChunkChapters(totalLength: totalLength, chunkSize: fallbackChunkSize), true)
                : (chapters, false)
        }
    }

    func detectChapterCandidates(in text: String, includePrologueAndExtra: Bool = true) -> [TxtChapterCandidate] {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else { return [] }

        let ranked = rankPrimaryPatterns(in: text, nsText: nsText, limit: 8)
        let recommended = selectComplementaryPatterns(from: ranked, in: text, nsText: nsText)
        let recommendedIDs = Set(recommended.map(\.id))

        var results: [TxtChapterCandidate] = []
        results.reserveCapacity(ranked.count)

        for item in ranked {
            let matched = matchWithOptionalPrologue(
                primaryRegex: item.primaryRegex,
                patternID: item.atomicID,
                includePrologueAndExtra: includePrologueAndExtra,
                in: text,
                nsText: nsText
            )
            guard !matched.isEmpty else { continue }
            let chapters = buildChapters(from: matched, nsText: nsText, totalLength: totalLength)
            guard !chapters.isEmpty else { continue }

            let firstMatchedHeading = nsText.substring(with: matched[0].range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let sampleTitle: String
            if !item.firstMatchTitle.isEmpty {
                sampleTitle = item.firstMatchTitle
            } else if !firstMatchedHeading.isEmpty {
                sampleTitle = String(firstMatchedHeading.prefix(60))
            } else {
                sampleTitle = chapters[0].title
            }

            results.append(
                TxtChapterCandidate(
                    id: item.id,
                    name: item.name,
                    pattern: item.primaryPattern,
                    sampleTitle: sampleTitle,
                    matchCount: chapters.count,
                    score: item.score,
                    isSkeletonFallback: item.isSkeletonFallback,
                    isRecommendedByAuto: recommendedIDs.contains(item.id)
                )
            )
        }

        return results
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
        let pattern = (atomicPatterns.map(\.pattern) + [prologueAndExtraPattern]).joined(separator: "|")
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

    // MARK: - Smart Chapter Detection Engine

    private func effectivePattern(primaryPattern: String, includePrologueAndExtra: Bool) -> String {
        includePrologueAndExtra ? "\(primaryPattern)|\(Self.prologueAndExtraPattern)" : primaryPattern
    }

    private func matchKnownAtomicPattern(_ pattern: String) -> (patternID: AtomicPatternID, includePrologue: Bool)? {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for item in Self.atomicPatterns {
            if trimmed == item.pattern {
                return (item.id, false)
            }
            if trimmed == effectivePattern(primaryPattern: item.pattern, includePrologueAndExtra: true) {
                return (item.id, true)
            }
        }
        return nil
    }

    private func matchSkeletonWithPrologueSuffix(_ pattern: String) -> (primaryPattern: String, includePrologue: Bool)? {
        let suffix = "|\(Self.prologueAndExtraPattern)"
        if pattern.hasSuffix(suffix) {
            let base = String(pattern.dropLast(suffix.count))
            return base.isEmpty ? nil : (base, true)
        }
        return nil
    }

    private func buildChapters(from matchedResults: [NSTextCheckingResult], nsText: NSString, totalLength: Int) -> [ChapterItem] {
        var chapters: [ChapterItem] = []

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

        return chapters.enumerated().map { idx, item in
            var copy = item
            copy.index = idx
            return copy
        }
    }

    private func sampleRanges(for nsText: NSString) -> (ranges: [NSRange], isSampled: Bool) {
        let total = nsText.length
        guard total > Self.sampleUTF16Limit else {
            return ([NSRange(location: 0, length: total)], false)
        }

        let windowSize = Self.sampleWindowUTF16Size
        let startOffsets = [
            0,
            max(0, (total - windowSize) / 2),
            max(0, total - windowSize)
        ]

        var windows: [NSRange] = []
        var prevEnd = 0

        for rawStart in startOffsets {
            var startLoc = max(rawStart, prevEnd)
            if startLoc >= total { continue }

            if startLoc > 0 && nsText.character(at: startLoc - 1) != 0x0A {
                let searchLen = min(2000, total - startLoc)
                if searchLen > 0 {
                    let newline = nsText.range(of: "\n", options: [], range: NSRange(location: startLoc, length: searchLen))
                    if newline.location != NSNotFound {
                        startLoc = newline.location + 1
                    }
                }
            }
            if startLoc >= total { continue }

            var endLoc = min(total, rawStart + windowSize)
            if endLoc <= startLoc {
                endLoc = min(total, startLoc + windowSize)
            }
            if endLoc < total {
                let searchLen = min(2000, total - endLoc)
                if searchLen > 0 {
                    let newline = nsText.range(of: "\n", options: [], range: NSRange(location: endLoc, length: searchLen))
                    if newline.location != NSNotFound {
                        endLoc = newline.location
                    }
                }
            }

            if endLoc > startLoc {
                windows.append(NSRange(location: startLoc, length: endLoc - startLoc))
                prevEnd = endLoc
            }
        }

        if windows.isEmpty {
            return ([NSRange(location: 0, length: min(total, windowSize))], true)
        }
        return (windows, true)
    }

    private func rankPrimaryPatterns(in text: String, nsText: NSString, limit: Int) -> [ScoredPatternMatch] {
        var candidates = rankAtomicPatterns(in: text, nsText: nsText, allowedIDs: nil)
        let bestAtomicScore = candidates.first?.score ?? 0

        if bestAtomicScore < Self.skeletonScoreTrigger,
           let skeleton = detectSkeletonCandidate(in: text, nsText: nsText) {
            candidates.append(skeleton)
            candidates.sort { $0.score > $1.score }
        }

        let viable = candidates.filter { candidate in
            candidate.score >= 20.0 || (nsText.length <= 25_000 && candidate.score > 0)
        }
        return Array(viable.prefix(limit))
    }

    private func rankAtomicPatterns(
        in text: String,
        nsText: NSString,
        allowedIDs: Set<AtomicPatternID>?
    ) -> [ScoredPatternMatch] {
        let (windows, isSampled) = sampleRanges(for: nsText)
        var scored: [ScoredPatternMatch] = []

        for item in Self.atomicPatterns {
            if let allowedIDs, !allowedIDs.contains(item.id) { continue }
            guard let regex = Self.compiledAtomicRegexes[item.id] else { continue }

            var windowedMatches: [(window: NSRange, matches: [NSTextCheckingResult])] = []
            var firstMatch: NSTextCheckingResult?

            for window in windows {
                let rawMatches = regex.matches(in: text, options: [], range: window)
                guard !rawMatches.isEmpty else { continue }

                let filtered = filterShortListClusters(
                    matches: rawMatches,
                    nsText: nsText,
                    totalLength: window.location + window.length,
                    patternID: item.id,
                    minGap: Self.clusterMinGap
                )
                guard !filtered.isEmpty else { continue }
                if firstMatch == nil {
                    firstMatch = filtered[0]
                }
                windowedMatches.append((window: window, matches: filtered))
            }

            guard let first = firstMatch, !windowedMatches.isEmpty else { continue }

            let score = scoreMatches(
                windowedMatches,
                nsText: nsText,
                totalTextLength: nsText.length,
                isSampled: isSampled,
                patternID: item.id,
                specificityBonus: item.specificityBonus
            )
            guard score > 0 else { continue }

            let firstTitle = nsText.substring(with: first.range)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            scored.append(
                ScoredPatternMatch(
                    id: item.id.rawValue,
                    atomicID: item.id,
                    name: item.name,
                    primaryPattern: item.pattern,
                    primaryRegex: regex,
                    score: score,
                    firstMatchTitle: String(firstTitle.prefix(60)),
                    isSkeletonFallback: false
                )
            )
        }

        return scored.sorted { $0.score > $1.score }
    }

    private func selectComplementaryPatterns(
        from ranked: [ScoredPatternMatch],
        in text: String,
        nsText: NSString
    ) -> [ScoredPatternMatch] {
        guard let primary = ranked.first else { return [] }

        let totalLength = nsText.length
        let fullRange = NSRange(location: 0, length: totalLength)

        func filteredFullMatches(for item: ScoredPatternMatch) -> [NSTextCheckingResult] {
            let raw = item.primaryRegex.matches(in: text, options: [], range: fullRange)
            return filterShortListClusters(
                matches: raw,
                nsText: nsText,
                totalLength: totalLength,
                patternID: item.atomicID,
                minGap: Self.clusterMinGap
            )
        }

        func lineStarts(for matches: [NSTextCheckingResult]) -> Set<Int> {
            Set(matches.map {
                nsText.lineRange(for: NSRange(location: $0.range.location, length: 0)).location
            })
        }

        func medianValue(of values: [Int]) -> Int {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            let mid = sorted.count / 2
            if sorted.count % 2 == 0 {
                return (sorted[mid - 1] + sorted[mid]) / 2
            }
            return sorted[mid]
        }

        var selected: [ScoredPatternMatch] = [primary]
        var selectedMatches = filteredFullMatches(for: primary)
        guard !selectedMatches.isEmpty else { return selected }

        var selectedLineStarts = lineStarts(for: selectedMatches)

        for candidate in ranked.dropFirst() {
            let candidateMatches = filteredFullMatches(for: candidate)
            guard candidateMatches.count >= 2 else { continue }

            let newMatches = candidateMatches.filter { cand in
                let loc = cand.range.location
                let end = loc + cand.range.length
                let candLineStart = nsText.lineRange(for: NSRange(location: loc, length: 0)).location
                if selectedLineStarts.contains(candLineStart) { return false }
                let overlaps = selectedMatches.contains { existing in
                    let exLoc = existing.range.location
                    let exEnd = exLoc + existing.range.length
                    return loc < exEnd && end > exLoc
                }
                return !overlaps
            }
            guard newMatches.count >= 2 else { continue }

            var selectedLengths: [Int] = []
            if selectedMatches.count >= 2 {
                selectedLengths.reserveCapacity(selectedMatches.count - 1)
                for idx in 0..<(selectedMatches.count - 1) {
                    selectedLengths.append(selectedMatches[idx + 1].range.location - selectedMatches[idx].range.location)
                }
            }
            let primaryMedian = medianValue(of: selectedLengths)

            let firstSelectedLoc = selectedMatches.first!.range.location
            let lastSelectedLoc = selectedMatches.last!.range.location
            let headOutsideCount = newMatches.filter { $0.range.location < firstSelectedLoc }.count
            let tailOutsideCount = newMatches.filter { $0.range.location > lastSelectedLoc }.count

            var usefulCount = 0
            for cand in newMatches {
                let loc = cand.range.location
                if loc < firstSelectedLoc {
                    if firstSelectedLoc >= 4000 || headOutsideCount >= 2 {
                        usefulCount += 1
                    }
                } else if loc > lastSelectedLoc {
                    let tailLen = totalLength - lastSelectedLoc
                    let minTailThreshold = max(4000, Int(Double(primaryMedian) * 1.4))
                    let multiTailThreshold = max(1000, Int(Double(primaryMedian) * 1.4))
                    if tailLen >= minTailThreshold || (tailOutsideCount >= 2 && tailLen >= multiTailThreshold) {
                        usefulCount += 1
                    }
                } else {
                    var low = 0
                    var high = selectedMatches.count - 1
                    while low + 1 < high {
                        let mid = (low + high) / 2
                        if selectedMatches[mid].range.location <= loc {
                            low = mid
                        } else {
                            high = mid
                        }
                    }
                    let gapLen = selectedMatches[high].range.location - selectedMatches[low].range.location
                    let minGapThreshold = max(4000, Int(Double(primaryMedian) * 1.5))
                    if gapLen >= minGapThreshold {
                        usefulCount += 1
                    }
                }
            }

            guard usefulCount >= 2, Double(usefulCount) / Double(newMatches.count) >= 0.5 else {
                continue
            }

            let newLocations = Set(newMatches.map(\.range.location))
            let combined = (selectedMatches + newMatches).sorted { $0.range.location < $1.range.location }
            var addedLengths: [Int] = []
            addedLengths.reserveCapacity(newMatches.count)
            for idx in 0..<combined.count {
                let loc = combined[idx].range.location
                if newLocations.contains(loc) {
                    let nextLoc = (idx + 1 < combined.count) ? combined[idx + 1].range.location : totalLength
                    addedLengths.append(max(0, nextLoc - loc))
                }
            }
            guard medianValue(of: addedLengths) >= 300 else { continue }

            selected.append(candidate)
            selectedMatches = combined
            selectedLineStarts.formUnion(lineStarts(for: newMatches))
        }

        return selected
    }

    private func matchWithOptionalPrologue(
        primaryRegex: NSRegularExpression,
        patternID: AtomicPatternID?,
        includePrologueAndExtra: Bool,
        in text: String,
        nsText: NSString
    ) -> [NSTextCheckingResult] {
        matchMultiplePatterns(
            patterns: [(regex: primaryRegex, patternID: patternID)],
            includePrologueAndExtra: includePrologueAndExtra,
            in: text,
            nsText: nsText
        )
    }

    private func matchMultiplePatterns(
        patterns: [(regex: NSRegularExpression, patternID: AtomicPatternID?)],
        includePrologueAndExtra: Bool,
        in text: String,
        nsText: NSString
    ) -> [NSTextCheckingResult] {
        let totalLength = nsText.length
        let fullRange = NSRange(location: 0, length: totalLength)

        var specificityMap: [AtomicPatternID: Double] = [:]
        for item in Self.atomicPatterns {
            specificityMap[item.id] = item.specificityBonus
        }

        struct CandidateHit {
            let match: NSTextCheckingResult
            let lineStart: Int
            let specificity: Double
            let order: Int
        }

        var collected: [CandidateHit] = []
        for (order, entry) in patterns.enumerated() {
            let raw = entry.regex.matches(in: text, options: [], range: fullRange)
            let filtered = filterShortListClusters(
                matches: raw,
                nsText: nsText,
                totalLength: totalLength,
                patternID: entry.patternID,
                minGap: Self.clusterMinGap
            )
            let specificity = entry.patternID.flatMap { specificityMap[$0] } ?? 0.0
            for match in filtered {
                let lineStart = nsText.lineRange(for: NSRange(location: match.range.location, length: 0)).location
                collected.append(
                    CandidateHit(
                        match: match,
                        lineStart: lineStart,
                        specificity: specificity,
                        order: order
                    )
                )
            }
        }

        collected.sort { lhs, rhs in
            if lhs.lineStart != rhs.lineStart { return lhs.lineStart < rhs.lineStart }
            if lhs.match.range.location != rhs.match.range.location {
                return lhs.match.range.location < rhs.match.range.location
            }
            if lhs.specificity != rhs.specificity { return lhs.specificity > rhs.specificity }
            return lhs.order < rhs.order
        }

        var primaryFiltered: [NSTextCheckingResult] = []
        primaryFiltered.reserveCapacity(collected.count)
        var lastLineStart = -1
        var lastEnd = -1

        for hit in collected {
            let loc = hit.match.range.location
            let end = loc + hit.match.range.length
            if hit.lineStart == lastLineStart || loc < lastEnd {
                continue
            }
            primaryFiltered.append(hit.match)
            lastLineStart = hit.lineStart
            lastEnd = end
        }

        guard includePrologueAndExtra, let prologueRegex = Self.prologueRegex else {
            return primaryFiltered
        }

        let rawPrologue = prologueRegex.matches(in: text, options: [], range: fullRange)
        guard !rawPrologue.isEmpty else {
            return primaryFiltered
        }

        let primaryLineStarts = Set(primaryFiltered.map {
            nsText.lineRange(for: NSRange(location: $0.range.location, length: 0)).location
        })

        // Keep prologue/extra matches that don't overlap primary matches and aren't crammed inside a TOC list
        var merged = primaryFiltered
        for candidate in rawPrologue {
            let loc = candidate.range.location
            let end = loc + candidate.range.length
            let candLineStart = nsText.lineRange(for: NSRange(location: loc, length: 0)).location
            if primaryLineStarts.contains(candLineStart) { continue }

            let overlapsPrimary = primaryFiltered.contains { existing in
                let exLoc = existing.range.location
                let exEnd = exLoc + existing.range.length
                return loc < exEnd && end > exLoc
            }
            if overlapsPrimary { continue }

            let nearNextPrimary = primaryFiltered.contains { existing in
                let gap = existing.range.location - loc
                return gap >= 0 && gap < Self.clusterMinGap
            }
            if nearNextPrimary { continue }

            merged.append(candidate)
        }

        merged.sort { $0.range.location < $1.range.location }
        return merged
    }

    // MARK: - Short List Cluster Filter

    private func filterShortListClusters(
        matches: [NSTextCheckingResult],
        nsText: NSString,
        totalLength: Int,
        patternID: AtomicPatternID?,
        minGap: Int
    ) -> [NSTextCheckingResult] {
        let count = matches.count
        guard count > 1 else { return matches }

        var ordinals: [Int?] = Array(repeating: nil, count: count)
        var headings: [String] = Array(repeating: "", count: count)
        for idx in 0..<count {
            let h = nsText.substring(with: matches[idx].range).trimmingCharacters(in: .whitespacesAndNewlines)
            headings[idx] = h
            ordinals[idx] = extractOrdinal(from: h, patternID: patternID)
        }

        var result: [NSTextCheckingResult] = []
        result.reserveCapacity(count)

        var i = 0
        while i < count {
            var j = i
            while j + 1 < count, matches[j + 1].range.location - matches[j].range.location < minGap {
                j += 1
            }

            if i == j {
                result.append(matches[i])
                i += 1
                continue
            }

            let clusterLen = j - i + 1
            let nextLoc = (j + 1 < count) ? matches[j + 1].range.location : totalLength
            let bodyAfterLast = nextLoc - matches[j].range.location

            let ordI = ordinals[i]
            let ordJ = ordinals[j]
            let prevOrd = i > 0 ? ordinals[i - 1] : nil
            let nextOrd = (j + 1 < count) ? ordinals[j + 1] : nil

            let iConnectsFromPrev = (prevOrd != nil && ordI != nil && ordI == prevOrd! + 1)
            let jConnectsToNext = (nextOrd != nil && ordJ != nil && nextOrd == ordJ! + 1)
            let adjacentSequential = (ordI != nil && ordJ != nil && ordJ == ordI! + 1)

            if clusterLen == 2 && iConnectsFromPrev && jConnectsToNext && adjacentSequential {
                result.append(matches[i])
                result.append(matches[j])
            } else if bodyAfterLast >= 120 {
                let resetToOne = (ordJ == 1 && (ordinals[j - 1] ?? 0) > 1)
                let volThenChapter = isVolumeHeading(headings[j - 1]) && isChapterUnitHeading(headings[j])
                let pairConnected = (clusterLen == 2 && (jConnectsToNext || iConnectsFromPrev))
                if resetToOne || volThenChapter || pairConnected {
                    result.append(matches[j])
                }
            }

            i = j + 1
        }

        return result
    }

    private func isVolumeHeading(_ heading: String) -> Bool {
        let trimmed = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^第[0-9０-９零〇一二三四五六七八九十百千万两]+[卷部]"#, options: .regularExpression) != nil {
            return true
        }
        if trimmed.range(of: #"^(?i:vol\.?|volume|book|part)\s*(?:\d+|[ivxlcdm]+)\b"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private func isChapterUnitHeading(_ heading: String) -> Bool {
        let trimmed = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^第[0-9０-９零〇一二三四五六七八九十百千万两]+[章回节话集篇幕]"#, options: .regularExpression) != nil {
            return true
        }
        if trimmed.range(of: #"^(?i:chapter|chap\.?|ch\.?|episode|ep\.?)\s*(?:\d+|[ivxlcdm]+)\b"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    // MARK: - 4-Part Composite Scoring

    private func scoreMatches(
        _ windowedMatches: [(window: NSRange, matches: [NSTextCheckingResult])],
        nsText: NSString,
        totalTextLength: Int,
        isSampled: Bool,
        patternID: AtomicPatternID?,
        specificityBonus: Double
    ) -> Double {
        let allMatches = windowedMatches.flatMap(\.matches)
        let count = allMatches.count
        let sampledLength = windowedMatches.reduce(0) { $0 + $1.window.length }
        guard count > 0, sampledLength > 0, totalTextLength > 0 else { return 0 }

        if count == 1 {
            if totalTextLength <= 25_000 && (patternID == .chineseChapter || patternID == .englishLightNovel) {
                return 35.0 + specificityBonus
            }
            return 0
        }

        // 1. Ordinal continuity (max 42.0 pts, highest weight)
        var allHeadings: [String] = []
        allHeadings.reserveCapacity(count)
        var allParsedOrdinals: [Int] = []
        var windowOrdinalGroups: [[Int]] = []

        for entry in windowedMatches {
            var group: [Int] = []
            for match in entry.matches {
                let heading = nsText.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
                allHeadings.append(heading)
                if let ord = extractOrdinal(from: heading, patternID: patternID) {
                    allParsedOrdinals.append(ord)
                    group.append(ord)
                }
            }
            if group.count >= 2 {
                windowOrdinalGroups.append(group)
            }
        }

        func transitionScore(_ prev: Int, _ curr: Int) -> Double {
            let diff = curr - prev
            if diff == 1 { return 1.0 }
            if curr == 1 && prev >= 2 { return 0.85 }
            if diff > 1 && diff <= 5 { return 0.70 }
            if diff > 5 && diff <= 20 { return 0.35 }
            if diff == 0 { return 0.25 }
            return 0.0
        }

        let continuityScore: Double
        if !windowOrdinalGroups.isEmpty {
            var transitionSum = 0.0
            var transitionCount = 0
            for group in windowOrdinalGroups {
                for idx in 1..<group.count {
                    transitionSum += transitionScore(group[idx - 1], group[idx])
                    transitionCount += 1
                }
            }
            let rawContinuity = transitionCount > 0 ? transitionSum / Double(transitionCount) : 0.0
            let coverage = Double(allParsedOrdinals.count) / Double(count)
            let firstOrd = windowOrdinalGroups.first?.first ?? allParsedOrdinals.first
            let startBonus = (firstOrd == 0 || firstOrd == 1) ? 0.05 : 0.0
            continuityScore = min(1.0, rawContinuity * (0.4 + 0.6 * coverage) + startBonus) * 42.0
        } else if allParsedOrdinals.count >= 2 {
            var transitionSum = 0.0
            for idx in 1..<allParsedOrdinals.count {
                transitionSum += transitionScore(allParsedOrdinals[idx - 1], allParsedOrdinals[idx])
            }
            let rawContinuity = transitionSum / Double(allParsedOrdinals.count - 1)
            let coverage = Double(allParsedOrdinals.count) / Double(count)
            let startBonus = (allParsedOrdinals[0] == 0 || allParsedOrdinals[0] == 1) ? 0.05 : 0.0
            continuityScore = min(1.0, rawContinuity * (0.4 + 0.6 * coverage) + startBonus) * 42.0
        } else if patternID == .decoratedHeading || patternID == nil {
            continuityScore = 0.45 * 42.0
        } else {
            continuityScore = 0.0
        }

        // 2. Chapter length reasonableness (max 25.0 pts)
        var intervals: [Int] = []
        intervals.reserveCapacity(count)
        for entry in windowedMatches {
            let winMatches = entry.matches
            let winEnd = entry.window.location + entry.window.length
            var winIntervals: [Int] = []
            winIntervals.reserveCapacity(winMatches.count)
            for idx in 0..<winMatches.count {
                let start = winMatches[idx].range.location
                let end = (idx + 1 < winMatches.count) ? winMatches[idx + 1].range.location : winEnd
                winIntervals.append(max(0, end - start))
            }
            let isTruncatedTail = isSampled && winEnd < totalTextLength
            if isTruncatedTail && winIntervals.count > 1 {
                winIntervals.removeLast()
            }
            intervals.append(contentsOf: winIntervals)
        }

        var intervalScoreSum = 0.0
        for len in intervals {
            if len >= 400 && len <= 20_000 {
                intervalScoreSum += 1.0
            } else if (len >= 200 && len < 400) || (len > 20_000 && len <= 35_000) {
                intervalScoreSum += 0.5
            }
        }
        let lengthScore = intervals.isEmpty ? 0.0 : (intervalScoreSum / Double(intervals.count)) * 25.0

        // 3. Full-sample coverage uniformity (max 18.0 pts)
        let bucketCount = max(2, min(10, sampledLength / 20_000))
        var hitBuckets = Set<Int>()
        var virtualOffsetBase = 0
        var firstVirtualLoc: Int?
        for entry in windowedMatches {
            for match in entry.matches {
                let localOffset = max(0, match.range.location - entry.window.location)
                let virtualLoc = virtualOffsetBase + localOffset
                if firstVirtualLoc == nil {
                    firstVirtualLoc = virtualLoc
                }
                let bucket = min(bucketCount - 1, (virtualLoc * bucketCount) / max(1, sampledLength))
                hitBuckets.insert(bucket)
            }
            virtualOffsetBase += entry.window.length
        }
        let bucketHitRatio = Double(hitBuckets.count) / Double(bucketCount)
        let firstLoc = firstVirtualLoc ?? 0
        let leadingCoverage = firstLoc < 15_000 ? 1.0 : max(0.0, 1.0 - Double(firstLoc - 15_000) / Double(max(1, sampledLength)))

        let gapUniformity: Double
        if intervals.count >= 2 {
            let mean = Double(intervals.reduce(0, +)) / Double(intervals.count)
            if mean > 0 {
                let variance = intervals.reduce(0.0) { acc, val in
                    let d = Double(val) - mean
                    return acc + d * d
                } / Double(intervals.count)
                let cv = sqrt(variance) / mean
                gapUniformity = max(0.0, min(1.0, 1.0 - max(0.0, cv - 0.5) / 1.5))
            } else {
                gapUniformity = 0.0
            }
        } else {
            gapUniformity = 0.5
        }
        let coverageScore = (0.45 * bucketHitRatio + 0.25 * leadingCoverage + 0.30 * gapUniformity) * 18.0

        // 4. Heading line quality (max 15.0 pts)
        let sentenceEndChars: Set<Character> = ["。", "！", "？", "；", "，"]
        let asciiSentenceEndChars: Set<Character> = [".", "!", "?"]
        var qualitySum = 0.0
        for (idx, heading) in allHeadings.enumerated() {
            var lineQuality = 0.0
            if heading.count <= 40 {
                lineQuality += 0.35
            }
            let lastChar = heading.last
            let endsWithSentencePunct = (lastChar.map { sentenceEndChars.contains($0) } ?? false)
                || (heading.count > 12 && (lastChar.map { asciiSentenceEndChars.contains($0) } ?? false))
            if !endsWithSentencePunct {
                lineQuality += 0.35
            }
            if hasBlankLineAbove(offset: allMatches[idx].range.location, in: nsText) {
                lineQuality += 0.30
            }
            qualitySum += lineQuality
        }
        let headingQualityScore = (qualitySum / Double(count)) * 15.0

        let total = continuityScore + lengthScore + coverageScore + headingQualityScore + specificityBonus
        return total
    }

    private func hasBlankLineAbove(offset: Int, in nsText: NSString) -> Bool {
        if offset == 0 { return true }
        var pos = offset - 1
        // Skip current line's leading horizontal spaces if match starts before spaces (it usually starts at line start)
        if pos >= 0 && nsText.character(at: pos) == 0x0A { // '\n'
            pos -= 1
        } else {
            return false
        }
        if pos < 0 { return true }
        while pos >= 0 {
            let ch = nsText.character(at: pos)
            if ch == 0x0A {
                return true
            }
            if ch != 0x20 && ch != 0x09 && ch != 0x3000 && ch != 0x0D {
                return false
            }
            pos -= 1
        }
        return true
    }

    // MARK: - Skeleton Clustering Fallback

    private func detectSkeletonCandidate(in text: String, nsText: NSString) -> ScoredPatternMatch? {
        let totalLength = nsText.length
        guard totalLength >= 2000 else { return nil }

        struct LineOccurrence {
            let offset: Int
            let trimmed: String
        }

        let forbiddenEndings: Set<Character> = ["。", "！", "？", "；"]
        var cursor = 0
        var prevWasBlank = true
        var pendingCandidate: LineOccurrence?
        var clusters: [String: (count: Int, firstOffset: Int, lastOffset: Int)] = [:]

        func recordCandidate(_ item: LineOccurrence) {
            for skeleton in extractSkeletons(from: item.trimmed) {
                if var existing = clusters[skeleton] {
                    existing.count += 1
                    existing.lastOffset = item.offset
                    clusters[skeleton] = existing
                } else {
                    clusters[skeleton] = (1, item.offset, item.offset)
                }
            }
        }

        while cursor < totalLength {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            nsText.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: cursor, length: 0))

            var trimStart = lineStart
            while trimStart < contentsEnd {
                let c = nsText.character(at: trimStart)
                if c == 0x20 || c == 0x09 || c == 0x3000 {
                    trimStart += 1
                } else {
                    break
                }
            }
            var trimEnd = contentsEnd
            while trimEnd > trimStart {
                let c = nsText.character(at: trimEnd - 1)
                if c == 0x20 || c == 0x09 || c == 0x3000 {
                    trimEnd -= 1
                } else {
                    break
                }
            }

            let currentIsBlank = (trimStart >= trimEnd)
            if currentIsBlank {
                if let pending = pendingCandidate {
                    recordCandidate(pending)
                    pendingCandidate = nil
                }
            } else {
                pendingCandidate = nil
                let trimmedUTF16Len = trimEnd - trimStart
                if prevWasBlank && trimmedUTF16Len > 0 && trimmedUTF16Len <= 60 {
                    let trimmed = nsText.substring(with: NSRange(location: trimStart, length: trimmedUTF16Len))
                    if trimmed.count <= 30, let last = trimmed.last, !forbiddenEndings.contains(last) {
                        pendingCandidate = LineOccurrence(offset: lineStart, trimmed: trimmed)
                    }
                }
            }

            prevWasBlank = currentIsBlank
            cursor = max(cursor + 1, lineEnd)
        }

        if let pending = pendingCandidate {
            recordCandidate(pending)
        }

        let eligible = clusters.compactMap { skeleton, info -> (skeleton: String, count: Int, avgInterval: Int)? in
            guard info.count >= 5 else { return nil }
            let avgInterval = (info.lastOffset - info.firstOffset) / max(1, info.count - 1)
            guard avgInterval > 400 else { return nil }
            return (skeleton, info.count, avgInterval)
        }
        .sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.avgInterval > rhs.avgInterval
        }
        .prefix(8)

        guard !eligible.isEmpty else { return nil }

        let (windows, isSampled) = sampleRanges(for: nsText)
        let fullRange = NSRange(location: 0, length: totalLength)
        var bestMatch: ScoredPatternMatch?

        for entry in eligible {
            let pattern = regexPattern(fromSkeleton: entry.skeleton)
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
                continue
            }

            var windowedMatches: [(window: NSRange, matches: [NSTextCheckingResult])] = []
            for window in windows {
                let raw = regex.matches(in: text, options: [], range: window)
                guard !raw.isEmpty else { continue }
                let filtered = filterShortListClusters(
                    matches: raw,
                    nsText: nsText,
                    totalLength: window.location + window.length,
                    patternID: nil,
                    minGap: Self.clusterMinGap
                )
                if !filtered.isEmpty {
                    windowedMatches.append((window: window, matches: filtered))
                }
            }
            guard !windowedMatches.isEmpty else { continue }

            let score = scoreMatches(
                windowedMatches,
                nsText: nsText,
                totalTextLength: totalLength,
                isSampled: isSampled,
                patternID: nil,
                specificityBonus: 0.0
            )
            guard score >= 30.0 else { continue }

            let fullMatches = filterShortListClusters(
                matches: regex.matches(in: text, options: [], range: fullRange),
                nsText: nsText,
                totalLength: totalLength,
                patternID: nil,
                minGap: Self.clusterMinGap
            )
            guard fullMatches.count >= 5 else { continue }
            let fullSpan = fullMatches.last!.range.location - fullMatches.first!.range.location
            guard fullSpan / max(1, fullMatches.count - 1) > 400 else { continue }

            let firstTitle = nsText.substring(with: fullMatches[0].range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = ScoredPatternMatch(
                id: "skeleton:\(entry.skeleton)",
                atomicID: nil,
                name: "自动骨架聚类",
                primaryPattern: pattern,
                primaryRegex: regex,
                score: score,
                firstMatchTitle: String(firstTitle.prefix(60)),
                isSkeletonFallback: true
            )

            if bestMatch == nil || candidate.score > bestMatch!.score {
                bestMatch = candidate
            }
        }

        return bestMatch
    }

    private func extractSkeletons(from line: String) -> [String] {
        let chineseNumChars: Set<Character> = Set("零〇一二三四五六七八九十百千万两")
        let fullWidthDigits: Set<Character> = Set("０１２３４５６７８９")

        enum TokenKind { case digit, chinese, space, literal }

        var tokens: [(kind: TokenKind, text: String)] = []
        for ch in line {
            let kind: TokenKind
            if (ch >= "0" && ch <= "9") || fullWidthDigits.contains(ch) {
                kind = .digit
            } else if chineseNumChars.contains(ch) {
                kind = .chinese
            } else if ch == " " || ch == "\t" || ch == "\u{3000}" {
                kind = .space
            } else {
                kind = .literal
            }

            switch kind {
            case .digit:
                if tokens.last?.kind != .digit {
                    tokens.append((.digit, "<D>"))
                }
            case .chinese:
                if tokens.last?.kind != .chinese {
                    tokens.append((.chinese, "<C>"))
                }
            case .space:
                if tokens.last?.kind != .space {
                    tokens.append((.space, "<S>"))
                }
            case .literal:
                tokens.append((.literal, String(ch)))
            }
        }

        let hasNumeral = tokens.contains { $0.kind == .digit || $0.kind == .chinese }
        guard hasNumeral else { return [] }

        let fullSkeleton = tokens.map(\.text).joined()
        var results = [fullSkeleton]

        // Also capture prefix + trailing-title skeleton if a delimiter or space follows the first numeral
        if let firstNumIdx = tokens.firstIndex(where: { $0.kind == .digit || $0.kind == .chinese }),
           firstNumIdx + 1 < tokens.count {
            let nextToken = tokens[firstNumIdx + 1]
            let isDelimiter = nextToken.kind == .space || Set(":：.．、-—·】）)]").contains(nextToken.text)
            if isDelimiter && firstNumIdx + 2 < tokens.count {
                let prefix = tokens[...(firstNumIdx + 1)].map(\.text).joined() + "<TAIL>"
                if prefix != fullSkeleton {
                    results.append(prefix)
                }
            }
        }

        return results
    }

    private func regexPattern(fromSkeleton skeleton: String) -> String {
        let placeholders: [(token: String, regex: String)] = [
            ("<TAIL>", #"[^\r\n]{0,45}"#),
            ("<D>", #"[0-9０-９]+"#),
            ("<C>", #"[零〇一二三四五六七八九十百千万两]+"#),
            ("<S>", #"[ \t\u3000]+"#)
        ]

        var body = ""
        var index = skeleton.startIndex
        var literalBuffer = ""

        func flushLiteral() {
            if !literalBuffer.isEmpty {
                body += NSRegularExpression.escapedPattern(for: literalBuffer)
                literalBuffer = ""
            }
        }

        while index < skeleton.endIndex {
            var matchedPlaceholder: (token: String, regex: String)?
            for item in placeholders {
                if skeleton[index...].hasPrefix(item.token) {
                    matchedPlaceholder = item
                    break
                }
            }
            if let matched = matchedPlaceholder {
                flushLiteral()
                body += matched.regex
                index = skeleton.index(index, offsetBy: matched.token.count)
            } else {
                literalBuffer.append(skeleton[index])
                index = skeleton.index(after: index)
            }
        }
        flushLiteral()

        return #"^[ \t\u3000]*"# + body + #"[ \t\u3000]*$"#
    }

    // MARK: - Numeral Extraction & Parsing

    private func extractOrdinal(from heading: String, patternID: AtomicPatternID?) -> Int? {
        let trimmed = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch patternID {
        case .chineseChapter:
            if let token = firstRegexCapture(
                in: trimmed,
                pattern: #"^第([0-9０-９零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟]{1,12})[章回卷节话集篇部幕]"#
            ) {
                return parseFlexibleNumber(token)
            }
            return nil

        case .englishLightNovel:
            if let token = firstRegexCapture(
                in: trimmed,
                pattern: #"(?i)^(?:chapter|chap\.?|ch\.?|volume|vol\.?|part|pt\.?|episode|ep\.?|section|sec\.?|act|book)[ \t\u3000.\-_]*(\d{1,5}|[ivxlcdm]{1,8})\b"#
            ) {
                let normalized = normalizeDigits(token)
                return Int(normalized) ?? parseRomanNumber(token)
            }
            return nil

        case .arabicStandalone, .arabicDelimited, .arabicCompact, .arabicBracketed:
            if let token = firstRegexCapture(in: trimmed, pattern: #"^[（(\[【]?([0-9０-９]{1,4})"#) {
                return Int(normalizeDigits(token))
            }
            return nil

        case .chineseNumeric, .chineseBracketed:
            if let token = firstRegexCapture(in: trimmed, pattern: #"^[（(\[【]?([零〇一二三四五六七八九十百千万两]{1,6})"#) {
                return parseChineseNumber(token)
            }
            return nil

        case .decoratedHeading, .none:
            if let token = firstRegexCapture(
                in: trimmed,
                pattern: #"第([0-9０-９零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟]{1,12})[章回卷节话集篇部幕]"#
            ) {
                return parseFlexibleNumber(token)
            }
            if let token = firstRegexCapture(in: trimmed, pattern: #"([0-9０-９]{1,5})"#) {
                return Int(normalizeDigits(token))
            }
            if let token = firstRegexCapture(in: trimmed, pattern: #"([零〇一二三四五六七八九十百千万两]{1,6})"#) {
                return parseChineseNumber(token)
            }
            return nil
        }
    }

    private func firstRegexCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1 else {
            return nil
        }
        let captureRange = match.range(at: 1)
        guard captureRange.location != NSNotFound else { return nil }
        return nsText.substring(with: captureRange)
    }

    private func parseFlexibleNumber(_ token: String) -> Int? {
        let normalized = normalizeDigits(token)
        if let arabic = Int(normalized) {
            return arabic
        }
        return parseChineseNumber(token)
    }

    private func normalizeDigits(_ s: String) -> String {
        let map: [Character: Character] = [
            "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
            "５": "5", "６": "6", "７": "7", "８": "8", "９": "9"
        ]
        var out = String()
        out.reserveCapacity(s.count)
        for ch in s {
            out.append(map[ch] ?? ch)
        }
        return out
    }

    private func parseChineseNumber(_ s: String) -> Int? {
        guard !s.isEmpty else { return nil }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0,
            "一": 1, "壹": 1,
            "二": 2, "贰": 2, "两": 2,
            "三": 3, "叁": 3,
            "四": 4, "肆": 4,
            "五": 5, "伍": 5,
            "六": 6, "陆": 6,
            "七": 7, "柒": 7,
            "八": 8, "捌": 8,
            "九": 9, "玖": 9
        ]
        let units: [Character: Int] = [
            "十": 10, "拾": 10,
            "百": 100, "佰": 100,
            "千": 1000, "仟": 1000,
            "万": 10_000
        ]

        let hasUnit = s.contains { units[$0] != nil }
        if !hasUnit {
            var value = 0
            for ch in s {
                guard let d = digits[ch] else { return nil }
                value = value * 10 + d
            }
            return value
        }

        var total = 0
        var section = 0
        var currentDigit: Int?
        var lastUnit = 0
        var sawZero = false

        for ch in s {
            if let d = digits[ch] {
                if d == 0 {
                    currentDigit = 0
                    sawZero = true
                } else {
                    currentDigit = d
                }
            } else if let u = units[ch] {
                if u == 10_000 {
                    section += currentDigit ?? 0
                    if section == 0 { section = 1 }
                    total += section * u
                    section = 0
                    currentDigit = nil
                    lastUnit = u
                    sawZero = false
                } else {
                    let factor = currentDigit ?? (u == 10 ? 1 : 0)
                    section += factor * u
                    currentDigit = nil
                    lastUnit = u
                    sawZero = false
                }
            } else {
                return nil
            }
        }

        if let trailing = currentDigit {
            if !sawZero && lastUnit >= 100 && trailing > 0 {
                section += trailing * (lastUnit / 10)
            } else {
                section += trailing
            }
        }

        return total + section
    }

    private func parseRomanNumber(_ s: String) -> Int? {
        let upper = s.uppercased()
        guard !upper.isEmpty else { return nil }
        let values: [Character: Int] = [
            "I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000
        ]
        let chars = Array(upper)
        var total = 0
        for i in 0..<chars.count {
            guard let curr = values[chars[i]] else { return nil }
            if i + 1 < chars.count, let next = values[chars[i + 1]], curr < next {
                total -= curr
            } else {
                total += curr
            }
        }
        return total > 0 ? total : nil
    }
}
