import Foundation

struct ChapterItem: Identifiable, Codable, Hashable {
    let id: UUID
    var index: Int
    var title: String
    var startOffset: Int // UTF-16 offset in full TXT or spine index in EPUB
    var endOffset: Int
    var href: String? // Relative path inside extracted EPUB
    var wordCount: Int? = nil
    var isVolume: Bool = false
    var isSpecial: Bool = false

    enum CodingKeys: String, CodingKey {
        case id
        case index
        case title
        case startOffset
        case endOffset
        case href
        case wordCount
        case isVolume
        case isSpecial
    }

    init(
        id: UUID = UUID(),
        index: Int,
        title: String,
        startOffset: Int = 0,
        endOffset: Int = 0,
        href: String? = nil,
        wordCount: Int? = nil,
        isVolume: Bool = false,
        isSpecial: Bool = false
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.href = href
        self.wordCount = wordCount
        self.isVolume = isVolume
        self.isSpecial = isSpecial
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.index = try container.decode(Int.self, forKey: .index)
        self.title = try container.decode(String.self, forKey: .title)
        self.startOffset = try container.decodeIfPresent(Int.self, forKey: .startOffset) ?? 0
        self.endOffset = try container.decodeIfPresent(Int.self, forKey: .endOffset) ?? 0
        self.href = try container.decodeIfPresent(String.self, forKey: .href)
        self.wordCount = try container.decodeIfPresent(Int.self, forKey: .wordCount)
        self.isVolume = try container.decodeIfPresent(Bool.self, forKey: .isVolume) ?? false
        self.isSpecial = try container.decodeIfPresent(Bool.self, forKey: .isSpecial) ?? false
    }

    var charLength: Int {
        max(0, endOffset - startOffset)
    }

    var displayWordCount: Int {
        if let wordCount, wordCount > 0 { return wordCount }
        return href == nil ? charLength : 0
    }
}

enum TxtChapterRulePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case smartAuto
    case chineseTraditional
    case englishChapter
    case numericHeading
    case fixedLength
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartAuto: return "智能综合 (中英文常见章回)"
        case .chineseTraditional: return "标准中文章节 (第X章/节/回/卷)"
        case .englishChapter: return "英文格式 (Chapter / Part / Section)"
        case .numericHeading: return "纯数字/序号标题 (1. / 001 / 【1】)"
        case .fixedLength: return "按字数均匀分段 (兜底)"
        case .custom: return "自定义正则表达式"
        }
    }

    var defaultPattern: String {
        switch self {
        case .smartAuto:
            return #"^\s*(?:第[零一二三四五六七八九十百千万两\d]+[章节回卷集部篇话](?:[：\s].*)?|(?:序章|楔子|前言|引子|尾声|后记|番外.*)|(?:Chapter|CHAPTER|Part|PART)\s+\d+.*)$"#
        case .chineseTraditional:
            return #"^\s*第[零一二三四五六七八九十百千万两\d]+[章节回卷集部篇话].*$"#
        case .englishChapter:
            return #"^\s*(?:Chapter|CHAPTER|Part|PART|Section|SECTION|Prologue|Epilogue)\b.*$"#
        case .numericHeading:
            return #"^\s*(?:\d{1,4}[\.、\s]+.{1,40}|【\d{1,4}】.*|\[\d{1,4}\].*)$"#
        case .fixedLength:
            return ""
        case .custom:
            return #"^\s*第\d+章.*$"#
        }
    }
}

struct TxtChapterRuleConfig: Codable, Hashable, Sendable {
    static let wordCountTiers: [Int] = [3000, 5000, 8000, 10000]

    var preset: TxtChapterRulePreset
    var customPattern: String
    var chunkSize: Int
    var includePrologueAndExtra: Bool
    var selectedSmartPatterns: [String]
    var selectedSmartPlanID: String?
    var inferredPattern: String?

    enum CodingKeys: String, CodingKey {
        case preset
        case customPattern
        case chunkSize
        case includePrologueAndExtra
        case selectedSmartPatterns
        case selectedSmartPlanID
        case inferredPattern
    }

    init(
        preset: TxtChapterRulePreset = .smartAuto,
        customPattern: String = TxtChapterRulePreset.custom.defaultPattern,
        chunkSize: Int = 5000,
        includePrologueAndExtra: Bool = true,
        selectedSmartPatterns: [String] = [],
        selectedSmartPlanID: String? = nil,
        inferredPattern: String? = nil
    ) {
        self.preset = preset
        self.customPattern = customPattern
        self.chunkSize = chunkSize
        self.includePrologueAndExtra = includePrologueAndExtra
        self.selectedSmartPatterns = selectedSmartPatterns
        self.selectedSmartPlanID = selectedSmartPlanID
        self.inferredPattern = inferredPattern
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.preset = try container.decodeIfPresent(TxtChapterRulePreset.self, forKey: .preset) ?? .smartAuto
        self.customPattern = try container.decodeIfPresent(String.self, forKey: .customPattern) ?? TxtChapterRulePreset.custom.defaultPattern
        self.chunkSize = try container.decodeIfPresent(Int.self, forKey: .chunkSize) ?? 5000
        self.includePrologueAndExtra = try container.decodeIfPresent(Bool.self, forKey: .includePrologueAndExtra) ?? true
        self.selectedSmartPatterns = try container.decodeIfPresent([String].self, forKey: .selectedSmartPatterns) ?? []
        self.selectedSmartPlanID = try container.decodeIfPresent(String.self, forKey: .selectedSmartPlanID)
        self.inferredPattern = try container.decodeIfPresent(String.self, forKey: .inferredPattern)
    }

    var activePattern: String {
        if preset == .custom {
            return customPattern
        }
        if preset == .smartAuto {
            if !selectedSmartPatterns.isEmpty {
                return selectedSmartPatterns.joined(separator: "|")
            }
            if let inferredPattern, !inferredPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return inferredPattern
            }
        }
        return preset.defaultPattern
    }
}

struct TxtChapterCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let pattern: String
    let sampleTitle: String
    let matchCount: Int
    let score: Double
    let isSkeletonFallback: Bool
    let isRecommendedByAuto: Bool

    init(
        id: String,
        name: String,
        pattern: String,
        sampleTitle: String,
        matchCount: Int,
        score: Double,
        isSkeletonFallback: Bool = false,
        isRecommendedByAuto: Bool = false
    ) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.sampleTitle = sampleTitle
        self.matchCount = matchCount
        self.score = score
        self.isSkeletonFallback = isSkeletonFallback
        self.isRecommendedByAuto = isRecommendedByAuto
    }
}

struct ChapterSearchHit: Identifiable, Hashable {
    let id: UUID
    let chapterIndex: Int
    let chapterTitle: String
    let offsetInChapter: Int
    let matchLength: Int
    let snippet: String

    init(
        id: UUID = UUID(),
        chapterIndex: Int,
        chapterTitle: String,
        offsetInChapter: Int,
        matchLength: Int,
        snippet: String
    ) {
        self.id = id
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.offsetInChapter = offsetInChapter
        self.matchLength = matchLength
        self.snippet = snippet
    }
}
