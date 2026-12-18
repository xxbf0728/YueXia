import Foundation

struct SmartChapterItem: Codable, Hashable, Sendable {
    let title: String
    let range: NSRange       // 基于 NSString (UTF-16) 的偏移与长度，不修改原文
    let isVolume: Bool       // 卷/篇级节点
    let isSpecial: Bool      // 序章/楔子/番外/后记
}

enum SmartChapterPlanSource: String, Codable, Hashable, Sendable {
    case preset
    case inferred
    case wordCount
}

struct SmartChapterPlan: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let score: Double        // 0...100
    let chapters: [SmartChapterItem]
    let medianWordCount: Int
    let inferredPattern: String?
    let source: SmartChapterPlanSource

    var previewTitles: [String] { Array(chapters.prefix(5).map(\.title)) }

    init(
        id: String,
        name: String,
        score: Double,
        chapters: [SmartChapterItem],
        medianWordCount: Int,
        inferredPattern: String? = nil,
        source: SmartChapterPlanSource = .preset
    ) {
        self.id = id
        self.name = name
        self.score = score
        self.chapters = chapters
        self.medianWordCount = medianWordCount
        self.inferredPattern = inferredPattern
        self.source = source
    }
}

final class SmartChapterSplitter {

    // MARK: - Internal Models

    private enum LeadingIndentKind: Hashable {
        case none
        case spaces
        case fullwidth
        case tab
    }

    private struct CandidateLine {
        let title: String
        let location: Int
        let rawLength: Int
        let indentKind: LeadingIndentKind
        let hasBlankBefore: Bool
        var hasBlankAfter: Bool
        let prevEndsSentence: Bool
        let endsWithPeriod: Bool
    }

    private enum NumberKind: Hashable {
        case arabic
        case chinese
        case romanASCII
        case romanUnicode
        case circled
        case englishWord
        case compound
    }

    private struct ParsedNumber {
        let kind: NumberKind
        let value: Int
        let secondaryValue: Int?
        let raw: String
        let utf16Length: Int
        let width: Int
        let hasLeadingZero: Bool
        let hasFullwidthDigit: Bool
        let hasTraditionalZh: Bool
        let isLowercaseRoman: Bool
        let compoundSeparator: String?
    }

    private struct LineHit {
        let title: String
        let location: Int
        let number: Int?
        let secondaryNumber: Int?
        let isVolume: Bool
        let isSpecial: Bool
        let indentKind: LeadingIndentKind
        let hasBlankBefore: Bool
        let hasBlankAfter: Bool
        let prevEndsSentence: Bool
        let parsedNumber: ParsedNumber?
        let leftPrefix: String
        let rightUnit: String
        let rightTail: String
        let sepKind: SepKind
        let titlePayload: String
        let endsWithPeriod: Bool
    }

    private enum SepKind: Hashable {
        case noneEnd
        case whitespace
        case punct(Character)
        case directText

        var groupKey: String {
            switch self {
            case .noneEnd: return "none"
            case .whitespace: return "ws"
            case .punct(let ch): return "punct:\(ch)"
            case .directText: return "direct"
            }
        }
    }

    private struct PivotObservation {
        let candidateIndex: Int
        let leftPrefix: String
        let normLeftPrefix: String
        let parsedNumber: ParsedNumber
        let afterNumber: String
        let rightUnit: String
        let rightTail: String
        let sepKind: SepKind
        let titlePayload: String
        let passedNoSpaceFilter: Bool
    }

    private struct Rule {
        let id: String
        let name: String
        let prior: Double
        let regex: NSRegularExpression
        let numberGroup: Int
    }

    private struct CandidatePlanEvaluation {
        let id: String
        let name: String
        let prior: Double
        let source: SmartChapterPlanSource
        let hits: [LineHit]
        let softPool: [LineHit]
        let inferredPatternHint: String?
        let isNonNumeric: Bool
    }

    // MARK: - Character Sets & Preset Regexes

    // 阿拉伯 + 全角 + 简体(含两) + 繁体/财务大写
    private static let numChars = #"[0-9０-９〇零一二两兩三四五六七八九十百千万壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬]+"#
    private static let romanBodyPattern = #"(?=[MDCLXVI])M{0,3}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,4})"#
    private static let romanUnicodePattern = #"[Ⅰ-ⅫⅬⅭⅮⅯⅰ-ⅿ]+"#
    private static let enWordNumberPattern = #"(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[-\s]+(?:one|two|three|four|five|six|seven|eight|nine))?|(?:ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|one|two|three|four|five|six|seven|eight|nine)"#

    private static let zhVolChapRule = Rule(
        id: "zh_vol_chap",
        name: "卷章同行格式",
        prior: 9.5,
        regex: try! NSRegularExpression(
            pattern: #"^(?:第\s*\#(numChars)\s*[卷篇部]|卷\s*\#(numChars))\s+.*第\s*(\#(numChars))\s*[章回节節集幕话話].*$"#
        ),
        numberGroup: 1
    )

    private static let mainRules: [Rule] = {
        let specs: [(String, String, Double, String, Int)] = [
            ("zh_std",      "标准中文章节（第X章）",   10.0, #"^第\s*(\#(numChars))\s*[章回节節集幕话話折](?:[\s:：、.\-—–].*|\S.*)?$"#, 1),
            ("zh_vol_chap", "卷章同行格式",           9.5,  #"^(?:第\s*\#(numChars)\s*[卷篇部]|卷\s*\#(numChars))\s+.*第\s*(\#(numChars))\s*[章回节節集幕话話].*$"#, 1),
            ("en_chap",     "英文章节（Chapter X）",  9.0,  #"^(?i)(?:chapter|chap\.?|ch\.?|episode|ep\.?|section|sec\.?|act)\s+([0-9]+|[ivxlcdm]+|\#(enWordNumberPattern))(?![a-z])(?:[\s:：.\-—–].*)?$"#, 1),
            ("zh_no_di",    "无“第”字章节（X章）",    8.0,  #"^(\#(numChars))\s*[章回节節集幕话話](?:[\s:：、.\-—–].*|\S.*)?$"#, 1),
            ("bracket",     "括号编号（【001】）",     7.5,  #"^[【\[（(〔]\s*(\#(numChars)|(?i:\#(romanBodyPattern))|\#(romanUnicodePattern))\s*[】\]）)〕](?:[\s:：、.\-—–].*|\S.*)?$"#, 1),
            ("num_sep",     "数字分隔符（001. 标题）", 6.5,  #"^(\#(numChars)|(?i:\#(romanBodyPattern))|\#(romanUnicodePattern))\s*[.、:：\-—–]\s*\S.*$"#, 1),
            ("pure_num",    "独立纯序号行",           4.0,  #"^(\#(numChars)|(?i:\#(romanBodyPattern))|\#(romanUnicodePattern))$"#, 1),
        ]
        return specs.compactMap { id, name, prior, pattern, group in
            guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
            return Rule(id: id, name: name, prior: prior, regex: rx, numberGroup: group)
        }
    }()

    private static let volumeRegex = try? NSRegularExpression(
        pattern: #"^(?:第\s*\#(numChars)\s*[卷篇部辑輯]|卷\s*\#(numChars)|(?i)(?:volume|vol\.?|book|part)\s+(?:[0-9]+|[ivxlcdm]+|\#(enWordNumberPattern)))(?:[\s:：、.\-—–].*)?$"#
    )

    private static let specialRegex = try? NSRegularExpression(
        pattern: #"^(?:楔子|序章|序言|序幕|引子|前言|终章|終章|尾声|尾聲|后记|後記|完本感言|番外|特典|后日谈|(?i)(?:prologue|epilogue|interlude|afterword|extra))(?:[\s:：、.\-—–0-9一二三四五六七八九十].*)?$"#
    )

    private static let endNoiseRegex = try? NSRegularExpression(
        pattern: #"^(?:正文完|全书完|全書完|本章完|（完）|\(完\)|求月票.*|求推荐.*|作者有话说.*)$"#
    )

    private static let strictASCIIRomanRegex = try? NSRegularExpression(
        pattern: #"^(?=[MDCLXVI])M{0,3}(?:CM|CD|D?C{0,3})(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,4})$"#
    )

    private static let bodyFollowSet: Set<Character> = [
        "的", "了", "里", "中", "就", "是", "都", "才", "也",
        "万", "萬", "亿", "億", "年", "月", "日", "分", "秒", "次", "名", "个", "個", "步"
    ]
    private static let hardBadEndings: Set<Character> = ["，", "；", "、", ",", ";"]
    private static let sentenceEndings: Set<Character> = ["。", "！", "？", "…", "”", "」", "』", ".", "!", "?"]

    private static let arabicNoSpaceRejectUnits: Set<Character> = [
        "个", "個", "名", "位", "件", "条", "條", "次", "遍", "步", "人", "只", "隻",
        "套", "把", "张", "張", "台", "辆", "輛", "层", "層", "楼", "級", "级", "岁", "歲",
        "万", "萬", "亿", "億", "元", "块", "塊", "米", "斤", "克", "吨", "度", "倍", "成", "折",
        "%", "％", "℃", "号", "號", "日", "秒", "时", "時", "天", "月"
    ]

    private static let arabicNoSpaceASCIIRejectTokens: Set<String> = [
        "cm", "mm", "km", "kg", "mg", "ml", "px", "am", "pm", "st", "nd", "rd", "th"
    ]

    private static let chineseNoSpaceRejectChars: Set<Character> = Set(
        "个個名位件条條次遍回趟声聲步天日月年时時分秒刻岁歲代点點下番种種样樣类類股阵陣道片块塊张張本页頁把口句段行排座栋棟家户戶双雙对對群伙帮幫队隊批份套副只隻头頭匹尾棵株朵枝根粒颗顆滴杯碗盘盤瓶箱袋包辆輛架艘台部截寸尺丈里米斤两克吨元角分毛块钱塊錢的了着过過是就也都才还在把被给給向从從与與和跟同为為以因由而但可却卻并並又再更最很太真好极極不没沒无無非未别別莫勿要会會能想愿願说說道问問看听聽走来來去到进進出上中下前后左右内外旁间間边邊半全整满滿会儿會兒瞬刹"
    )

    private static let zhDigitOnlySet: Set<Character> = Set("〇零一二两兩三四五六七八九十百千万壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬")
    private static let zhTraditionalCharsSet: Set<Character> = Set("兩壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬")

    private static let unicodeRomanMap: [Character: Int] = [
        "Ⅰ": 1, "Ⅱ": 2, "Ⅲ": 3, "Ⅳ": 4, "Ⅴ": 5, "Ⅵ": 6,
        "Ⅶ": 7, "Ⅷ": 8, "Ⅸ": 9, "Ⅹ": 10, "Ⅺ": 11, "Ⅻ": 12,
        "Ⅼ": 50, "Ⅽ": 100, "Ⅾ": 500, "Ⅿ": 1000,
        "ⅰ": 1, "ⅱ": 2, "ⅲ": 3, "ⅳ": 4, "ⅴ": 5, "ⅵ": 6,
        "ⅶ": 7, "ⅷ": 8, "ⅸ": 9, "ⅹ": 10, "ⅺ": 11, "ⅻ": 12,
        "ⅼ": 50, "ⅽ": 100, "ⅾ": 500, "ⅿ": 1000
    ]

    private static let englishWordMap: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    private static let lineTrimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{3000}\u{00A0}\u{200B}\u{FEFF}"))

    private static let digitMap: [Character: Int] = [
        "〇": 0, "零": 0, "一": 1, "壹": 1, "二": 2, "两": 2, "兩": 2, "贰": 2, "貳": 2,
        "三": 3, "叁": 3, "參": 3, "四": 4, "肆": 4, "五": 5, "伍": 5,
        "六": 6, "陆": 6, "陸": 6, "七": 7, "柒": 7, "八": 8, "捌": 8, "九": 9, "玖": 9
    ]

    private static let unitMap: [Character: Int] = [
        "十": 10, "拾": 10, "百": 100, "佰": 100, "千": 1000, "仟": 1000, "万": 10000, "萬": 10000
    ]

    private static let romanMap: [Character: Int] = [
        "I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000
    ]

    private static let sepPunctChars: Set<Character> = [".", "、", ":", "：", "-", "—", "–", "·", "/"]
    private static let rightBrackets: Set<Character> = ["】", "]", "）", ")", "〕", "》"]

    // MARK: - Public API

    /// 自动分析全文，返回按置信度排序的 Top 3 候选方案（含无预设推演与兜底按字数分段）
    static func detect(text: String, fallbackChunkSize: Int = 5000) -> [SmartChapterPlan] {
        let nsText = text as NSString
        let totalLen = nsText.length
        guard totalLen > 0 else { return [] }

        // Stage 0: 单遍候选短行采集 + 排版上下文提取
        let candidates = scanCandidates(nsText: nsText, totalLength: totalLen)

        // 分离卷节点与特殊章节，同时保留其余候选用于主规则与无预设发现
        var volumeHits: [LineHit] = []
        var specialHits: [LineHit] = []
        var nonVolumeSpecialIndices: [Int] = []
        nonVolumeSpecialIndices.reserveCapacity(candidates.count)

        for (idx, cand) in candidates.enumerated() {
            let tNS = cand.title as NSString
            let fullRange = NSRange(location: 0, length: tNS.length)

            // 关键修复：卷章同行必须在纯卷规则之前判定，避免被 volumeRegex 截胡
            if zhVolChapRule.regex.firstMatch(in: cand.title, range: fullRange) != nil {
                nonVolumeSpecialIndices.append(idx)
                continue
            }
            if volumeRegex?.firstMatch(in: cand.title, range: fullRange) != nil {
                volumeHits.append(makeAuxiliaryHit(from: cand, isVolume: true, isSpecial: false))
                continue
            }
            if specialRegex?.firstMatch(in: cand.title, range: fullRange) != nil {
                specialHits.append(makeAuxiliaryHit(from: cand, isVolume: false, isSpecial: true))
                continue
            }
            nonVolumeSpecialIndices.append(idx)
        }

        // Stage 1A: 内置增强规则族
        var evaluations = runTrackA(
            candidates: candidates,
            activeIndices: nonVolumeSpecialIndices,
            volumeHits: volumeHits
        )

        // Stage 1B: 无预设结构聚类与模式归纳引擎
        let trackBEvals = runTrackB(
            candidates: candidates,
            activeIndices: nonVolumeSpecialIndices
        )
        evaluations.append(contentsOf: trackBEvals)

        // Stage 2: 清洗、离群剔除、缺章回捞 & 6 维置信度评分
        var scoredPlans: [SmartChapterPlan] = []
        var bestNonVolumeScore: Double = 0

        for eval in evaluations {
            guard eval.hits.count >= 2 else { continue }
            if let plan = buildScoredPlan(
                evaluation: eval,
                volumeHits: eval.id == "zh_vol_only" ? [] : volumeHits,
                specialHits: specialHits,
                nsText: nsText,
                totalLength: totalLen
            ) {
                if eval.id != "zh_vol_only" {
                    bestNonVolumeScore = max(bestNonVolumeScore, plan.score)
                }
                scoredPlans.append(plan)
            }
        }

        // 纯卷/篇晋升：若没有任何主章节方案达到 55 分且存在 >= 2 个卷节点，则评估纯卷方案
        if bestNonVolumeScore < 55, volumeHits.count >= 2 {
            let volEval = CandidatePlanEvaluation(
                id: "zh_vol_only",
                name: "按卷/篇分章（第X卷 / Volume）",
                prior: 6.5,
                source: .preset,
                hits: volumeHits,
                softPool: [],
                inferredPatternHint: nil,
                isNonNumeric: false
            )
            if let volPlan = buildScoredPlan(
                evaluation: volEval,
                volumeHits: [],
                specialHits: specialHits,
                nsText: nsText,
                totalLength: totalLen
            ) {
                scoredPlans.append(volPlan)
            }
        }

        // 去重与排序（Jaccard >= 0.88 合并，优先保留高分或带 Clean 正则的内置方案）
        scoredPlans.sort {
            if abs($0.score - $1.score) > 0.01 { return $0.score > $1.score }
            return $0.chapters.count > $1.chapters.count
        }
        let dedupedPlans = deduplicatePlans(scoredPlans)
        var topPlans = Array(dedupedPlans.prefix(3))

        if topPlans.isEmpty || topPlans[0].score < 50 {
            topPlans.append(splitByWordCount(nsText: nsText, targetSize: fallbackChunkSize))
        }
        return topPlans
    }

    /// 段落对齐的按字数分段（也供 UI“按字数分段”Tab 直接调用）
    static func splitByWordCount(nsText: NSString, targetSize: Int = 5000) -> SmartChapterPlan {
        let total = nsText.length
        let safeTarget = max(500, targetSize)
        var chapters: [SmartChapterItem] = []
        var start = 0
        var index = 1

        while start < total {
            var end = min(start + safeTarget, total)
            if end < total {
                let searchLen = min(500, total - end)
                let nlRange = nsText.range(of: "\n", range: NSRange(location: end, length: searchLen))
                if nlRange.location != NSNotFound {
                    end = NSMaxRange(nlRange)
                }
            }
            chapters.append(SmartChapterItem(
                title: "第 \(index) 节",
                range: NSRange(location: start, length: end - start),
                isVolume: false,
                isSpecial: false
            ))
            start = end
            index += 1
        }
        return SmartChapterPlan(
            id: "word_count",
            name: "按字数智能分段（约 \(safeTarget) 字）",
            score: 30,
            chapters: chapters,
            medianWordCount: safeTarget,
            inferredPattern: nil,
            source: .wordCount
        )
    }

    // MARK: - Stage 0: Candidate Scanning

    private static func scanCandidates(nsText: NSString, totalLength: Int) -> [CandidateLine] {
        var candidates: [CandidateLine] = []
        var offset = 0
        var prevWasBlank = true
        var prevEndedSentence = true
        var lastCandidateIdx: Int? = nil

        while offset < totalLength {
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            offset = NSMaxRange(lineRange)

            if lineRange.length > 180 {
                prevWasBlank = false
                let tailCheck = nsText.substring(with: NSRange(location: max(lineRange.location, NSMaxRange(lineRange) - 4), length: min(4, lineRange.length)))
                    .trimmingCharacters(in: lineTrimSet)
                prevEndedSentence = tailCheck.last.map { sentenceEndings.contains($0) } ?? true
                lastCandidateIdx = nil
                continue
            }

            let rawLine = nsText.substring(with: lineRange)
            let trimmed = cleanLine(rawLine)

            if trimmed.isEmpty {
                if let idx = lastCandidateIdx {
                    candidates[idx].hasBlankAfter = true
                }
                prevWasBlank = true
                prevEndedSentence = true
                lastCandidateIdx = nil
                continue
            }

            let indent = detectLeadingIndent(rawLine)
            let lineEndedSentence = trimmed.last.map { sentenceEndings.contains($0) } ?? false

            if trimmed.count <= 65, !isLikelyBodyLine(trimmed) {
                let tNS = trimmed as NSString
                let fullRange = NSRange(location: 0, length: tNS.length)
                if endNoiseRegex?.firstMatch(in: trimmed, range: fullRange) == nil {
                    let cand = CandidateLine(
                        title: trimmed,
                        location: lineRange.location,
                        rawLength: lineRange.length,
                        indentKind: indent,
                        hasBlankBefore: prevWasBlank || lineRange.location == 0,
                        hasBlankAfter: false,
                        prevEndsSentence: prevEndedSentence,
                        endsWithPeriod: trimmed.last == "。"
                    )
                    lastCandidateIdx = candidates.count
                    candidates.append(cand)
                } else {
                    lastCandidateIdx = nil
                }
            } else {
                lastCandidateIdx = nil
            }

            prevWasBlank = false
            prevEndedSentence = lineEndedSentence
        }

        return candidates
    }

    private static func detectLeadingIndent(_ rawLine: String) -> LeadingIndentKind {
        guard let first = rawLine.first else { return .none }
        if first == "\t" { return .tab }
        if first == "\u{3000}" { return .fullwidth }
        if first == " " || first == "\u{00A0}" { return .spaces }
        return .none
    }

    // MARK: - Stage 1A: Built-in Rules

    private static func runTrackA(
        candidates: [CandidateLine],
        activeIndices: [Int],
        volumeHits: [LineHit]
    ) -> [CandidatePlanEvaluation] {
        var hitsByRule: [String: [LineHit]] = [:]

        for idx in activeIndices {
            let cand = candidates[idx]
            let tNS = cand.title as NSString
            let fullRange = NSRange(location: 0, length: tNS.length)

            for rule in mainRules {
                guard let m = rule.regex.firstMatch(in: cand.title, range: fullRange) else { continue }
                let numRange = m.range(at: rule.numberGroup)
                guard numRange.location != NSNotFound else { continue }

                if isBodyFollowWord(trimmed: cand.title, matchEnd: NSMaxRange(numRange), ruleId: rule.id) {
                    continue
                }

                let numStr = tNS.substring(with: numRange)
                let parsed = parseAnyNumber(numStr)
                guard let numVal = parsed?.value else { continue }

                // 对于 pure_num / num_sep 中的纯 ASCII 罗马数字，避免混入全大写/混写干扰
                if rule.id == "pure_num" || rule.id == "num_sep" {
                    if parsed?.kind == .romanASCII && parsed == nil { continue }
                }

                var afterEnd = NSMaxRange(numRange)
                var unitStr = ""
                if rule.id == "zh_std" || rule.id == "zh_no_di" || rule.id == "zh_vol_chap" {
                    let rest = afterEnd < tNS.length ? tNS.substring(from: afterEnd) : ""
                    let trimmedRest = rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{3000}" })
                    if let first = trimmedRest.first, "章回节節集幕话話折".contains(first) {
                        unitStr = String(first)
                        afterEnd = tNS.length - (trimmedRest.dropFirst().utf16.count)
                    }
                } else if rule.id == "bracket" {
                    let rest = afterEnd < tNS.length ? tNS.substring(from: afterEnd) : ""
                    let trimmedRest = rest.drop(while: { $0 == " " || $0 == "\t" || $0 == "\u{3000}" })
                    if let first = trimmedRest.first, "】])）〕".contains(first) {
                        unitStr = String(first)
                        afterEnd = tNS.length - (trimmedRest.dropFirst().utf16.count)
                    }
                }
                let afterStr = afterEnd < tNS.length ? tNS.substring(from: afterEnd) : ""
                let sepKind = classifySeparator(afterStr)

                hitsByRule[rule.id, default: []].append(LineHit(
                    title: cand.title,
                    location: cand.location,
                    number: numVal,
                    secondaryNumber: parsed?.secondaryValue,
                    isVolume: false,
                    isSpecial: false,
                    indentKind: cand.indentKind,
                    hasBlankBefore: cand.hasBlankBefore,
                    hasBlankAfter: cand.hasBlankAfter,
                    prevEndsSentence: cand.prevEndsSentence,
                    parsedNumber: parsed,
                    leftPrefix: numRange.location > 0 ? tNS.substring(to: numRange.location) : "",
                    rightUnit: unitStr,
                    rightTail: "",
                    sepKind: sepKind,
                    titlePayload: extractTitlePayload(from: afterStr, sepKind: sepKind),
                    endsWithPeriod: cand.endsWithPeriod
                ))
            }
        }

        var results: [CandidatePlanEvaluation] = []
        for rule in mainRules {
            guard let hits = hitsByRule[rule.id], hits.count >= 2 else { continue }
            let hint: String? = (rule.id == "zh_vol_chap")
                ? #"^[ \t\u3000]*(?:第[ \t\u3000]*[0-9〇零一二两兩三四五六七八九十百千万]+[ \t\u3000]*[卷篇部]|卷[ \t\u3000]*[0-9〇零一二两兩三四五六七八九十百千万]+)[ \t\u3000]+[^\r\n]*第[ \t\u3000]*[0-9〇零一二两兩三四五六七八九十百千万]+[ \t\u3000]*[章回节節集幕话話][^\r\n]*$"#
                : nil
            results.append(CandidatePlanEvaluation(
                id: rule.id,
                name: rule.name,
                prior: rule.prior,
                source: .preset,
                hits: hits,
                softPool: [],
                inferredPatternHint: hint,
                isNonNumeric: false
            ))
        }
        return results
    }

    // MARK: - Stage 1B: Zero-Preset Induction Engine

    private static func runTrackB(
        candidates: [CandidateLine],
        activeIndices: [Int]
    ) -> [CandidatePlanEvaluation] {
        guard activeIndices.count >= 2 else { return [] }

        // 大文件分层采样：超过 5000 条候选时，采前 2500 + 均匀步长 2500 条做模式发现，再全量匹配
        let discoveryIndices: [Int]
        if activeIndices.count > 5000 {
            let head = Array(activeIndices.prefix(2500))
            let tailSlice = activeIndices.dropFirst(2500)
            let strideStep = max(1, tailSlice.count / 2500)
            var sampled = head
            var pos = tailSlice.startIndex
            while pos < tailSlice.endIndex {
                sampled.append(tailSlice[pos])
                let nextOffset = tailSlice.distance(from: pos, to: tailSlice.endIndex)
                if nextOffset <= strideStep { break }
                pos = tailSlice.index(pos, offsetBy: strideStep)
            }
            discoveryIndices = sampled
        } else {
            discoveryIndices = activeIndices
        }

        // 1. 提取轴心观察（基于全量或采样）
        let allRawPivots: [PivotObservation] = activeIndices.compactMap { idx in
            extractPivotObservation(candidateIndex: idx, line: candidates[idx].title)
        }

        let discoverySet = Set(discoveryIndices)
        let discoveryPivots = activeIndices.count > 5000
            ? allRawPivots.filter { discoverySet.contains($0.candidateIndex) }
            : allRawPivots

        // 2. 自动发现高频后置量词 (RightUnit Mining)
        let refinedPivots = mineRightUnits(allPivots: allRawPivots, discoveryPivots: discoveryPivots)

        // 3. 构造并评估候选簇
        var evaluations: [CandidatePlanEvaluation] = []

        // 按 (normLeftPrefix, rightUnit, rightTail, numberFamily) 分组
        struct FamilyKey: Hashable {
            let normLeftPrefix: String
            let rightUnit: String
            let rightTail: String
            let numberFamily: NumberKind
        }

        var byFamily: [FamilyKey: [PivotObservation]] = [:]
        for obs in refinedPivots {
            let key = FamilyKey(
                normLeftPrefix: obs.normLeftPrefix,
                rightUnit: obs.rightUnit,
                rightTail: obs.rightTail,
                numberFamily: obs.parsedNumber.kind
            )
            byFamily[key, default: []].append(obs)
        }

        for (key, obsList) in byFamily where obsList.count >= 2 {
            let isBare = key.normLeftPrefix.isEmpty && key.rightUnit.isEmpty && key.rightTail.isEmpty
            let prior = computePrior(
                leftPrefix: key.normLeftPrefix,
                rightUnit: key.rightUnit,
                rightTail: key.rightTail,
                numberKind: key.numberFamily,
                obsList: obsList
            )

            // 将全量软集合转为 LineHit，供 gap rescue 使用
            let softHits = obsList.map { makeHit(from: $0, candidate: candidates[$0.candidateIndex]) }

            if isBare {
                // 裸序号（如 01/1/一/I 打头，带空格、带符号、不带空格直连文字）按分隔模式精细子聚类
                var bySepGroup: [String: [PivotObservation]] = [:]
                for obs in obsList {
                    let gKey: String
                    switch obs.sepKind {
                    case .whitespace: gKey = "ws"
                    case .directText: gKey = "direct"
                    case .noneEnd: gKey = "none"
                    case .punct(let ch): gKey = "punct:\(ch)"
                    }
                    bySepGroup[gKey, default: []].append(obs)
                }

                // 如果存在多种标点（如 1. 与 1、），也提供合并的 punctAll 族
                let allPunctObs = obsList.filter {
                    if case .punct = $0.sepKind { return true }
                    return false
                }
                if allPunctObs.count >= 2 && bySepGroup.keys.filter({ $0.hasPrefix("punct:") }).count > 1 {
                    bySepGroup["punct_all"] = allPunctObs
                }

                // 空白 + 标点联合族（处理混有 "1. 标题" 和 "2 标题" 的文本）
                let wsPlusPunct = obsList.filter {
                    switch $0.sepKind {
                    case .whitespace, .punct: return true
                    default: return false
                    }
                }
                if wsPlusPunct.count >= 2,
                   bySepGroup["ws"] != nil,
                   !allPunctObs.isEmpty {
                    bySepGroup["ws_or_punct"] = wsPlusPunct
                }

                for (sepKey, groupObs) in bySepGroup where groupObs.count >= 2 {
                    let validObs = groupObs.filter { $0.passedNoSpaceFilter }
                    guard validObs.count >= 2 else { continue }

                    emitArabicPaddingSubclustersIfNeeded(
                        baseKeyDesc: "\(key.numberFamily)_\(sepKey)",
                        observations: validObs,
                        softHits: softHits,
                        candidates: candidates,
                        prior: prior,
                        sepHint: sepKey,
                        into: &evaluations
                    )
                }
            } else {
                // 有明确前缀/单位/尾装饰的强锚点格式
                let validObs = obsList.filter { $0.passedNoSpaceFilter }
                guard validObs.count >= 2 else { continue }

                emitArabicPaddingSubclustersIfNeeded(
                    baseKeyDesc: "\(key.normLeftPrefix)|\(key.rightUnit)|\(key.rightTail)|\(key.numberFamily)",
                    observations: validObs,
                    softHits: softHits,
                    candidates: candidates,
                    prior: prior,
                    sepHint: "anchored",
                    into: &evaluations
                )
            }
        }

        // 4. 跨数字体系合并（例如前十章 "第一章"，后续 "第11章"；或 "01/02" 与 "一/二" 之外同锚点混用）
        let anchoredKeys = byFamily.keys.filter { !($0.normLeftPrefix.isEmpty && $0.rightUnit.isEmpty && $0.rightTail.isEmpty) }
        var byAnchorOnly: [String: [PivotObservation]] = [:]
        for key in anchoredKeys {
            let anchorId = "\(key.normLeftPrefix)|\(key.rightUnit)|\(key.rightTail)"
            if let list = byFamily[key] {
                byAnchorOnly[anchorId, default: []].append(contentsOf: list)
            }
        }
        for (anchorId, obsList) in byAnchorOnly {
            let distinctKinds = Set(obsList.map { $0.parsedNumber.kind })
            guard distinctKinds.count >= 2 else { continue }
            let validObs = obsList
                .filter { $0.passedNoSpaceFilter }
                .sorted { candidates[$0.candidateIndex].location < candidates[$1.candidateIndex].location }
            guard validObs.count >= 3 else { continue }

            let hits = validObs.map { makeHit(from: $0, candidate: candidates[$0.candidateIndex]) }
            let soft = obsList.map { makeHit(from: $0, candidate: candidates[$0.candidateIndex]) }
            let displayName = buildDisplayName(from: validObs, isMixedNumberSystem: true)
            let id = "inferred_" + fnv1aHex("mixed|\(anchorId)")
            evaluations.append(CandidatePlanEvaluation(
                id: id,
                name: displayName,
                prior: 9.0,
                source: .inferred,
                hits: hits,
                softPool: soft,
                inferredPatternHint: nil,
                isNonNumeric: false
            ))
        }

        // 5. 无序号装饰标题聚类（如 —— 破晓 —— / 【初遇】 / ◆ 归途 ◆ / ### 雨夜）
        let numericCandidateSet = Set(refinedPivots.map(\.candidateIndex))
        let decorEvals = buildNonNumericDecorativeClusters(
            candidates: candidates,
            activeIndices: activeIndices,
            excludeIndices: numericCandidateSet
        )
        evaluations.append(contentsOf: decorEvals)

        return evaluations
    }

    private static func emitArabicPaddingSubclustersIfNeeded(
        baseKeyDesc: String,
        observations: [PivotObservation],
        softHits: [LineHit],
        candidates: [CandidateLine],
        prior: Double,
        sepHint: String,
        into evaluations: inout [CandidatePlanEvaluation]
    ) {
        let allHits = observations.map { makeHit(from: $0, candidate: candidates[$0.candidateIndex]) }
        let isArabic = observations.first?.parsedNumber.kind == .arabic

        if isArabic {
            let zeroPaddedCount = observations.filter { $0.parsedNumber.hasLeadingZero }.count
            let singleDigitCount = observations.filter { $0.parsedNumber.width == 1 }.count
            let wideOrPaddedObs = observations.filter { $0.parsedNumber.width >= 2 }

            // 如果同时存在 01..09 零填充和 1..9 单数字，拆出纯净的零填充分支与全量分支共同参与全局竞争
            if zeroPaddedCount >= 2 && singleDigitCount >= 1 && wideOrPaddedObs.count >= 2 {
                let paddedHits = wideOrPaddedObs.map { makeHit(from: $0, candidate: candidates[$0.candidateIndex]) }
                let paddedName = buildDisplayName(from: wideOrPaddedObs, isMixedNumberSystem: false)
                evaluations.append(CandidatePlanEvaluation(
                    id: "inferred_" + fnv1aHex("\(baseKeyDesc)|padded|\(sepHint)"),
                    name: paddedName,
                    prior: min(10.0, prior + 0.6),
                    source: .inferred,
                    hits: paddedHits,
                    softPool: softHits,
                    inferredPatternHint: nil,
                    isNonNumeric: false
                ))
            }
        }

        let displayName = buildDisplayName(from: observations, isMixedNumberSystem: false)
        evaluations.append(CandidatePlanEvaluation(
            id: "inferred_" + fnv1aHex("\(baseKeyDesc)|all|\(sepHint)"),
            name: displayName,
            prior: prior,
            source: .inferred,
            hits: allHits,
            softPool: softHits,
            inferredPatternHint: nil,
            isNonNumeric: false
        ))
    }

    // MARK: - Pivot Extraction & RightUnit Mining

    private static func extractPivotObservation(candidateIndex: Int, line: String) -> PivotObservation? {
        // 先检查对称装饰尾（如 === Log 01 === / —— 01 —— / 【01】）
        let (coreLine, rightTail) = stripTrailingDecorativeTail(line)
        let scalars = Array(coreLine)
        let limit = min(scalars.count, 18)
        guard limit > 0 else { return nil }

        let hasDialogueIntro = coreLine.contains("：“") || coreLine.contains("，“") || coreLine.contains("：「") || coreLine.contains("，「")

        // 扫描前 18 个字符中的第一个有效序号轴心
        var i = 0
        while i < limit {
            let prefix = String(scalars[0..<i])
            if prefix.contains(where: { "。，；！？".contains($0) }) {
                return nil
            }
            if hasDialogueIntro && !prefix.isEmpty && prefix != "第" {
                return nil
            }
            // 若左前缀为纯中文无装饰词段（如人名“盛晚星”），限制长度 <= 4，防止叙述句进入推演
            if !prefix.isEmpty && prefix.contains(where: isCJKChar) && !prefix.contains(where: { isDecorSymbol($0) }) {
                if prefix.count > 4 {
                    return nil
                }
            }

            if let match = matchNumberAt(chars: scalars, start: i, leftPrefix: prefix) {
                let afterChars = Array(scalars[(i + match.charCount)...])
                let afterStr = String(afterChars)
                let sep = classifySeparator(afterStr)
                let payload = extractTitlePayload(from: afterStr, sepKind: sep)
                let passed = passesNoSpaceFilter(
                    leftPrefix: prefix,
                    rightUnit: "",
                    parsed: match.parsed,
                    sepKind: sep,
                    afterStr: afterStr
                )
                return PivotObservation(
                    candidateIndex: candidateIndex,
                    leftPrefix: prefix,
                    normLeftPrefix: normalizePrefixForGrouping(prefix),
                    parsedNumber: match.parsed,
                    afterNumber: afterStr,
                    rightUnit: "",
                    rightTail: rightTail,
                    sepKind: sep,
                    titlePayload: payload,
                    passedNoSpaceFilter: passed
                )
            }
            i += 1
        }
        return nil
    }

    private struct NumberMatch {
        let parsed: ParsedNumber
        let charCount: Int
    }

    private static func matchNumberAt(chars: [Character], start: Int, leftPrefix: String) -> NumberMatch? {
        let ch = chars[start]

        // 1. 阿拉伯数字（含 01 / 001 / 1 / 1-02 / 1.2）
        if isArabicDigit(ch) {
            // 不能紧跟在另一个阿拉伯数字后面
            if start > 0 && isArabicDigit(chars[start - 1]) { return nil }

            var end = start
            while end < chars.count && isArabicDigit(chars[end]) {
                end += 1
            }
            let rawNum = String(chars[start..<end])
            let half = rawNum.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? rawNum
            guard let primaryVal = Int(half), primaryVal >= 0, primaryVal <= 99999 else { return nil }

            // 检查复合编号 1-02 / 1.02（排除三段式日期 2023-05-01）
            if end + 1 < chars.count && (chars[end] == "-" || chars[end] == ".") && isArabicDigit(chars[end + 1]) {
                var secEnd = end + 1
                while secEnd < chars.count && isArabicDigit(chars[secEnd]) {
                    secEnd += 1
                }
                let isThreePartDate = secEnd < chars.count && (chars[secEnd] == "-" || chars[secEnd] == ".") && (secEnd + 1 < chars.count && isArabicDigit(chars[secEnd + 1]))
                if !isThreePartDate {
                    let secRaw = String(chars[(end + 1)..<secEnd])
                    let secHalf = secRaw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? secRaw
                    if let secVal = Int(secHalf), primaryVal >= 1, primaryVal <= 999, secVal >= 0, secVal <= 999 {
                        let fullRaw = String(chars[start..<secEnd])
                        let hasFW = fullRaw.contains { $0 >= "０" && $0 <= "９" }
                        let parsed = ParsedNumber(
                            kind: .compound,
                            value: primaryVal,
                            secondaryValue: secVal,
                            raw: fullRaw,
                            utf16Length: (fullRaw as NSString).length,
                            width: fullRaw.count,
                            hasLeadingZero: false,
                            hasFullwidthDigit: hasFW,
                            hasTraditionalZh: false,
                            isLowercaseRoman: false,
                            compoundSeparator: String(chars[end])
                        )
                        return NumberMatch(parsed: parsed, charCount: secEnd - start)
                    }
                }
            }

            // 排除日期时间紧连格式如 2025-01-01 或 01:30（当后接冒号+数字时视为时间）
            if end + 1 < chars.count && (chars[end] == ":" || chars[end] == "：") && isArabicDigit(chars[end + 1]) {
                return nil
            }

            let hasFW = rawNum.contains { $0 >= "０" && $0 <= "９" }
            let parsed = ParsedNumber(
                kind: .arabic,
                value: primaryVal,
                secondaryValue: nil,
                raw: rawNum,
                utf16Length: (rawNum as NSString).length,
                width: rawNum.count,
                hasLeadingZero: rawNum.count >= 2 && half.hasPrefix("0"),
                hasFullwidthDigit: hasFW,
                hasTraditionalZh: false,
                isLowercaseRoman: false,
                compoundSeparator: nil
            )
            return NumberMatch(parsed: parsed, charCount: end - start)
        }

        // 2. Unicode 罗马数字 Ⅰ-Ⅻ ⅰ-ⅿ
        if unicodeRomanMap[ch] != nil {
            if start > 0 && unicodeRomanMap[chars[start - 1]] != nil { return nil }
            var end = start
            while end < chars.count && unicodeRomanMap[chars[end]] != nil {
                end += 1
            }
            let raw = String(chars[start..<end])
            if let val = parseUnicodeRoman(raw) {
                let isLower = raw.allSatisfy { ("ⅰ"..."ⅿ").contains($0) }
                let parsed = ParsedNumber(
                    kind: .romanUnicode,
                    value: val,
                    secondaryValue: nil,
                    raw: raw,
                    utf16Length: (raw as NSString).length,
                    width: raw.count,
                    hasLeadingZero: false,
                    hasFullwidthDigit: false,
                    hasTraditionalZh: false,
                    isLowercaseRoman: isLower,
                    compoundSeparator: nil
                )
                return NumberMatch(parsed: parsed, charCount: end - start)
            }
        }

        // 3. 带圆圈序号 ①..⑳
        if let scalar = ch.unicodeScalars.first, (0x2460...0x2473).contains(scalar.value) {
            let val = Int(scalar.value - 0x2460) + 1
            let raw = String(ch)
            let parsed = ParsedNumber(
                kind: .circled,
                value: val,
                secondaryValue: nil,
                raw: raw,
                utf16Length: (raw as NSString).length,
                width: 1,
                hasLeadingZero: false,
                hasFullwidthDigit: false,
                hasTraditionalZh: false,
                isLowercaseRoman: false,
                compoundSeparator: nil
            )
            return NumberMatch(parsed: parsed, charCount: 1)
        }

        // 4. 中文数字（零一二三四...）
        if zhDigitOnlySet.contains(ch) {
            if start > 0 && zhDigitOnlySet.contains(chars[start - 1]) { return nil }
            // 特殊避免“万一/一旦/一心/一同/一起/一边/一半/一直/一般/一点”等高频非序号开头词造成无谓干扰？
            // 注意：先解析，若后续能形成连续序列则保留，否则在 noSpaceFilter + scoreSequence 过滤。
            var end = start
            while end < chars.count && zhDigitOnlySet.contains(chars[end]) {
                end += 1
            }
            let raw = String(chars[start..<end])
            if let val = parseNumber(raw), val >= 0, val <= 99999 {
                let hasTrad = raw.contains { zhTraditionalCharsSet.contains($0) }
                let parsed = ParsedNumber(
                    kind: .chinese,
                    value: val,
                    secondaryValue: nil,
                    raw: raw,
                    utf16Length: (raw as NSString).length,
                    width: raw.count,
                    hasLeadingZero: false,
                    hasFullwidthDigit: false,
                    hasTraditionalZh: hasTrad,
                    isLowercaseRoman: false,
                    compoundSeparator: nil
                )
                return NumberMatch(parsed: parsed, charCount: end - start)
            }
        }

        // 5. ASCII 罗马数字（严格边界：前后均不能是 ASCII 字母，且不能后接撇号如 I'm）
        if isASCIIRomanChar(ch) {
            if start > 0 && isASCIILetter(chars[start - 1]) { return nil }
            var end = start
            while end < chars.count && isASCIIRomanChar(chars[end]) {
                end += 1
            }
            if end < chars.count && (isASCIILetter(chars[end]) || chars[end] == "'") {
                return nil
            }
            let raw = String(chars[start..<end])
            if let (val, isLower) = parseStrictASCIIRoman(raw) {
                let parsed = ParsedNumber(
                    kind: .romanASCII,
                    value: val,
                    secondaryValue: nil,
                    raw: raw,
                    utf16Length: (raw as NSString).length,
                    width: raw.count,
                    hasLeadingZero: false,
                    hasFullwidthDigit: false,
                    hasTraditionalZh: false,
                    isLowercaseRoman: isLower,
                    compoundSeparator: nil
                )
                return NumberMatch(parsed: parsed, charCount: end - start)
            }
        }

        // 6. 英文数词（仅当左前缀非空且包含英文字母时识别，如 "Chapter One" / "Act Two"）
        if isASCIILetter(ch) && leftPrefix.contains(where: { isASCIILetter($0) }) {
            if start > 0 && isASCIILetter(chars[start - 1]) { return nil }
            var end = start
            while end < chars.count && (isASCIILetter(chars[end]) || chars[end] == "-") {
                end += 1
            }
            let firstWord = String(chars[start..<end])
            var totalEnd = end
            var combinedRaw = firstWord

            // 检查双词如 "twenty one"
            if let val1 = englishWordMap[firstWord.lowercased()], val1 >= 20, val1 % 10 == 0,
               end < chars.count, chars[end] == " " {
                var w2Start = end + 1
                while w2Start < chars.count && chars[w2Start] == " " { w2Start += 1 }
                var w2End = w2Start
                while w2End < chars.count && isASCIILetter(chars[w2End]) { w2End += 1 }
                let secondWord = String(chars[w2Start..<w2End]).lowercased()
                if let val2 = englishWordMap[secondWord], val2 >= 1, val2 <= 9 {
                    totalEnd = w2End
                    combinedRaw = String(chars[start..<w2End])
                }
            }

            if totalEnd >= chars.count || !isASCIILetter(chars[totalEnd]) {
                if let val = parseEnglishWordNumber(combinedRaw) {
                    let parsed = ParsedNumber(
                        kind: .englishWord,
                        value: val,
                        secondaryValue: nil,
                        raw: combinedRaw,
                        utf16Length: (combinedRaw as NSString).length,
                        width: combinedRaw.count,
                        hasLeadingZero: false,
                        hasFullwidthDigit: false,
                        hasTraditionalZh: false,
                        isLowercaseRoman: false,
                        compoundSeparator: nil
                    )
                    return NumberMatch(parsed: parsed, charCount: totalEnd - start)
                }
            }
        }

        return nil
    }

    private static func mineRightUnits(allPivots: [PivotObservation], discoveryPivots: [PivotObservation]) -> [PivotObservation] {
        struct CoarseKey: Hashable {
            let normLeftPrefix: String
            let rightTail: String
            let numberFamily: NumberKind
        }

        var groups: [CoarseKey: [PivotObservation]] = [:]
        for obs in discoveryPivots {
            let key = CoarseKey(
                normLeftPrefix: obs.normLeftPrefix,
                rightTail: obs.rightTail,
                numberFamily: obs.parsedNumber.kind
            )
            groups[key, default: []].append(obs)
        }

        var discoveredUnitByCoarseKey: [CoarseKey: String] = [:]
        for (key, list) in groups where list.count >= 3 {
            var charCounts: [Character: Int] = [:]
            for obs in list {
                if let first = obs.afterNumber.first {
                    charCounts[first, default: 0] += 1
                }
            }
            if let (topChar, topCount) = charCounts.max(by: { $0.value < $1.value }) {
                let ratio = Double(topCount) / Double(list.count)
                if rightBrackets.contains(topChar) && ratio >= 0.65 && topCount >= 3 {
                    discoveredUnitByCoarseKey[key] = String(topChar)
                } else if isCJKChar(topChar) && ratio >= 0.70 && topCount >= 3 {
                    // 仅当左前缀非空或紧跟高凝聚单个量词（如 1天/2天、1幕/2幕）时提升为单位
                    // 对纯裸数字无空格直连标题（如 01初遇/02重逢），各章首字不同，不会误触发
                    discoveredUnitByCoarseKey[key] = String(topChar)
                }
            }
        }

        return allPivots.map { obs in
            let key = CoarseKey(
                normLeftPrefix: obs.normLeftPrefix,
                rightTail: obs.rightTail,
                numberFamily: obs.parsedNumber.kind
            )
            guard let unit = discoveredUnitByCoarseKey[key],
                  obs.afterNumber.hasPrefix(unit) else {
                return obs
            }
            let strippedAfter = String(obs.afterNumber.dropFirst(unit.count))
            let newSep = classifySeparator(strippedAfter)
            let newPayload = extractTitlePayload(from: strippedAfter, sepKind: newSep)
            let passed = passesNoSpaceFilter(
                leftPrefix: obs.leftPrefix,
                rightUnit: unit,
                parsed: obs.parsedNumber,
                sepKind: newSep,
                afterStr: strippedAfter
            )
            return PivotObservation(
                candidateIndex: obs.candidateIndex,
                leftPrefix: obs.leftPrefix,
                normLeftPrefix: obs.normLeftPrefix,
                parsedNumber: obs.parsedNumber,
                afterNumber: strippedAfter,
                rightUnit: unit,
                rightTail: obs.rightTail,
                sepKind: newSep,
                titlePayload: newPayload,
                passedNoSpaceFilter: passed
            )
        }
    }

    private static func stripTrailingDecorativeTail(_ line: String) -> (core: String, tail: String) {
        let trimmed = line.trimmingCharacters(in: lineTrimSet)
        let tails = ["===", "***", "---", "——", "<<<", ">>>", "★", "☆", "◆", "◇"]
        for t in tails {
            if trimmed.hasSuffix(t) && trimmed.count > t.count + 1 {
                let without = String(trimmed.dropLast(t.count)).trimmingCharacters(in: lineTrimSet)
                if !without.isEmpty {
                    return (without, t)
                }
            }
        }
        return (trimmed, "")
    }

    private static func classifySeparator(_ afterStr: String) -> SepKind {
        guard let first = afterStr.first else { return .noneEnd }
        if first == " " || first == "\t" || first == "\u{3000}" || first == "\u{00A0}" {
            let rest = afterStr.trimmingCharacters(in: lineTrimSet)
            return rest.isEmpty ? .noneEnd : .whitespace
        }
        if sepPunctChars.contains(first) {
            let rest = afterStr.dropFirst().trimmingCharacters(in: lineTrimSet)
            return rest.isEmpty ? .noneEnd : .punct(first)
        }
        return .directText
    }

    private static func extractTitlePayload(from afterStr: String, sepKind: SepKind) -> String {
        switch sepKind {
        case .noneEnd:
            return ""
        case .whitespace:
            return afterStr.trimmingCharacters(in: lineTrimSet)
        case .punct:
            return String(afterStr.dropFirst()).trimmingCharacters(in: lineTrimSet)
        case .directText:
            return afterStr.trimmingCharacters(in: lineTrimSet)
        }
    }

    private static func passesNoSpaceFilter(
        leftPrefix: String,
        rightUnit: String,
        parsed: ParsedNumber,
        sepKind: SepKind,
        afterStr: String
    ) -> Bool {
        // 对有左前缀+单位的强锚点格式（如 第X章），检查常规 bodyFollowSet
        if !leftPrefix.isEmpty || !rightUnit.isEmpty {
            if case .directText = sepKind, let first = afterStr.first {
                if rightUnit == "章" || rightUnit == "回" || rightUnit == "节" || rightUnit == "節" {
                    return !bodyFollowSet.contains(first)
                }
                if rightUnit.isEmpty {
                    switch parsed.kind {
                    case .chinese:
                        return !chineseNoSpaceRejectChars.contains(first)
                    case .arabic:
                        return !arabicNoSpaceRejectUnits.contains(first)
                    default:
                        break
                    }
                }
            }
            return true
        }

        guard case .directText = sepKind, let first = afterStr.first else {
            return true
        }

        switch parsed.kind {
        case .arabic:
            if parsed.hasLeadingZero {
                // 带 0 开头（如 01初遇）：排除 01年5月 这类明确日期或孤立时间表达，不过度误杀 01初遇 / 02年少
                if first == "年" {
                    let rest = afterStr.dropFirst()
                    if let next = rest.first, isArabicDigit(next) { return false }
                }
                if first == "月" || first == "日" || first == "号" {
                    if afterStr.count <= 2 { return false }
                }
                return true
            } else {
                // 不带 0 开头（如 1初遇）：排除明显量词、单位、日期时间
                if arabicNoSpaceRejectUnits.contains(first) {
                    return false
                }
                if first == "年" {
                    let rest = afterStr.dropFirst()
                    if let next = rest.first, isArabicDigit(next) || next == "前" || next == "后" || next == "来" || next == "代" {
                        return false
                    }
                }
                if first == "点" || first == "分" {
                    let rest = afterStr.dropFirst()
                    if let next = rest.first, isArabicDigit(next) || next == "钟" || next == "鐘" {
                        return false
                    }
                }
                let lowerPrefix2 = String(afterStr.prefix(2)).lowercased()
                if arabicNoSpaceASCIIRejectTokens.contains(lowerPrefix2) {
                    if afterStr.count == 2 || !isASCIILetter(afterStr[afterStr.index(afterStr.startIndex, offsetBy: 2)]) {
                        return false
                    }
                }
                return true
            }

        case .chinese:
            // 中文数字无空格直连文字（如 一初遇 / 二重逢）：过滤高频量词、助词、时间词
            if chineseNoSpaceRejectChars.contains(first) {
                return false
            }
            return true

        case .romanASCII, .romanUnicode, .circled, .compound, .englishWord:
            return true
        }
    }

    // MARK: - Non-Numeric Decorative Clustering

    private static func buildNonNumericDecorativeClusters(
        candidates: [CandidateLine],
        activeIndices: [Int],
        excludeIndices: Set<Int>
    ) -> [CandidatePlanEvaluation] {
        struct DecorKey: Hashable {
            let leading: String
            let trailing: String
        }

        var groups: [DecorKey: [(CandidateLine, String)]] = [:]
        let decorChars = CharacterSet(charactersIn: "=-—–*~★☆◆◇■□●○#【】[]（）()《》<>·•|:：/\\")

        for idx in activeIndices where !excludeIndices.contains(idx) {
            let cand = candidates[idx]
            let s = cand.title
            let scalars = Array(s)
            guard scalars.count >= 3 else { continue }

            var lEnd = 0
            while lEnd < scalars.count && (decorChars.contains(scalars[lEnd].unicodeScalars.first!) || scalars[lEnd] == " ") {
                lEnd += 1
            }
            var rStart = scalars.count
            while rStart > lEnd && (decorChars.contains(scalars[rStart - 1].unicodeScalars.first!) || scalars[rStart - 1] == " ") {
                rStart -= 1
            }

            let leadingRaw = String(scalars[0..<lEnd]).trimmingCharacters(in: lineTrimSet)
            let trailingRaw = String(scalars[rStart..<scalars.count]).trimmingCharacters(in: lineTrimSet)
            let coreTitle = String(scalars[lEnd..<rStart]).trimmingCharacters(in: lineTrimSet)

            guard !leadingRaw.isEmpty || !trailingRaw.isEmpty else { continue }
            guard !coreTitle.isEmpty, coreTitle.count <= 32 else { continue }
            // 排除包含句内/句末标点或省略号的括弧短信、论坛评论与旁白（如 [真想知道这男朋友何方神圣。] / 【旅游，安全，勿念。】）
            if coreTitle.contains(where: { "。，；！？,!?\n".contains($0) }) || coreTitle.contains("……") || coreTitle.contains("...") {
                continue
            }
            // 至少一端为多字符装饰或成对括号
            let isPaired = (!leadingRaw.isEmpty && !trailingRaw.isEmpty)
            let hasStrongSingleDecor = leadingRaw.count >= 2 || ["【", "《", "◆", "★", "☆", "#"].contains(String(leadingRaw.prefix(1)))
            guard isPaired || hasStrongSingleDecor else { continue }

            let key = DecorKey(leading: leadingRaw, trailing: trailingRaw)
            groups[key, default: []].append((cand, coreTitle))
        }

        var evaluations: [CandidatePlanEvaluation] = []
        for (key, items) in groups where items.count >= 3 {
            let uniqueTitles = Set(items.map(\.1))
            let uniqueRatio = Double(uniqueTitles.count) / Double(items.count)
            guard uniqueRatio >= 0.60 else { continue }

            let hits = items.map { cand, coreTitle in
                LineHit(
                    title: cand.title,
                    location: cand.location,
                    number: nil,
                    secondaryNumber: nil,
                    isVolume: false,
                    isSpecial: false,
                    indentKind: cand.indentKind,
                    hasBlankBefore: cand.hasBlankBefore,
                    hasBlankAfter: cand.hasBlankAfter,
                    prevEndsSentence: cand.prevEndsSentence,
                    parsedNumber: nil,
                    leftPrefix: key.leading,
                    rightUnit: "",
                    rightTail: key.trailing,
                    sepKind: .directText,
                    titlePayload: coreTitle,
                    endsWithPeriod: cand.endsWithPeriod
                )
            }

            let sampleName = "\(key.leading) 标题 \(key.trailing)".trimmingCharacters(in: .whitespaces)
            let pattern = synthesizeDecorativeRegex(leading: key.leading, trailing: key.trailing, items: items.map(\.0.title))
            evaluations.append(CandidatePlanEvaluation(
                id: "inferred_" + fnv1aHex("decor|\(key.leading)|\(key.trailing)"),
                name: "装饰标题（\(sampleName)）",
                prior: key.trailing.isEmpty ? 6.5 : 7.5,
                source: .inferred,
                hits: hits,
                softPool: [],
                inferredPatternHint: pattern,
                isNonNumeric: true
            ))
        }
        return evaluations
    }

    // MARK: - Stage 2: Cleaning, Outlier Pruning, Gap Rescue & 6-Dim Scoring

    private struct EvaluatedVariant {
        let cleaned: [LineHit]
        let eval: SequenceEvalResult
        let mainChapterCount: Int
    }

    private static func buildScoredPlan(
        evaluation: CandidatePlanEvaluation,
        volumeHits: [LineHit],
        specialHits: [LineHit],
        nsText: NSString,
        totalLength: Int
    ) -> SmartChapterPlan? {
        let nonPeriodHits = evaluation.hits.filter { !$0.endsWithPeriod }
        let hasPeriodHits = evaluation.hits.contains(where: \.endsWithPeriod)

        let chosenVariant: EvaluatedVariant?
        if nonPeriodHits.count >= 2 && hasPeriodHits {
            let noPeriodVariant = evaluateVariant(
                hits: nonPeriodHits,
                volumeHits: volumeHits.filter { !$0.endsWithPeriod },
                specialHits: specialHits.filter { !$0.endsWithPeriod },
                evaluation: evaluation,
                totalLength: totalLength
            )
            let allVariant = evaluateVariant(
                hits: evaluation.hits,
                volumeHits: volumeHits,
                specialHits: specialHits,
                evaluation: evaluation,
                totalLength: totalLength
            )
            if let noPeriod = noPeriodVariant, let all = allVariant {
                let preferAll = (all.eval.rawScore > noPeriod.eval.rawScore + 1.0) ||
                    (all.mainChapterCount > noPeriod.mainChapterCount &&
                     all.eval.stepOnePairs > noPeriod.eval.stepOnePairs &&
                     all.eval.rawScore >= noPeriod.eval.rawScore - 0.5)
                chosenVariant = preferAll ? all : noPeriod
            } else {
                chosenVariant = noPeriodVariant ?? allVariant
            }
        } else if !hasPeriodHits {
            chosenVariant = evaluateVariant(
                hits: evaluation.hits,
                volumeHits: volumeHits.filter { !$0.endsWithPeriod },
                specialHits: specialHits.filter { !$0.endsWithPeriod },
                evaluation: evaluation,
                totalLength: totalLength
            )
        } else {
            chosenVariant = evaluateVariant(
                hits: evaluation.hits,
                volumeHits: volumeHits,
                specialHits: specialHits,
                evaluation: evaluation,
                totalLength: totalLength
            )
        }

        guard let selected = chosenVariant else { return nil }
        let cleaned = selected.cleaned
        let finalEval = selected.eval
        let mainHits = cleaned.filter { !$0.isVolume && !$0.isSpecial }
        let items = buildChapters(from: cleaned, totalLength: totalLength)

        // Stage 3: 合成最小精确正则 + 闭环回测校验
        let synthesizedRegex: String?
        if let hint = evaluation.inferredPatternHint {
            synthesizedRegex = verifyAndRefineRegex(
                initialPattern: hint,
                targetMainHits: mainHits,
                nsText: nsText,
                isBareDirectText: false,
                bareKind: nil
            )
        } else if evaluation.id == "zh_vol_only" {
            synthesizedRegex = verifyAndRefineRegex(
                initialPattern: #"^[ \t\u3000]*(?:第[ \t\u3000]*[0-9〇零一二两兩三四五六七八九十百千万]+[ \t\u3000]*[卷篇部辑輯]|卷[ \t\u3000]*[0-9〇零一二两兩三四五六七八九十百千万]+|(?i)(?:volume|vol\.?|book|part)[ \t\u3000]+(?:[0-9]+|[ivxlcdm]+))(?:[ \t\u3000:：、.\-—–][^\r\n]{1,65})?[ \t\u3000]*$"#,
                targetMainHits: mainHits,
                nsText: nsText,
                isBareDirectText: false,
                bareKind: nil
            )
        } else if let rawPattern = synthesizeRegex(from: mainHits) {
            let isBareDirect = mainHits.allSatisfy { hit in
                guard hit.leftPrefix.isEmpty, hit.rightUnit.isEmpty, hit.rightTail.isEmpty else { return false }
                if case .directText = hit.sepKind { return true }
                return false
            }
            let kind = mainHits.first?.parsedNumber?.kind
            synthesizedRegex = verifyAndRefineRegex(
                initialPattern: rawPattern,
                targetMainHits: mainHits,
                nsText: nsText,
                isBareDirectText: isBareDirect,
                bareKind: kind
            )
        } else {
            synthesizedRegex = nil
        }

        return SmartChapterPlan(
            id: evaluation.id,
            name: evaluation.name,
            score: finalEval.score,
            chapters: items,
            medianWordCount: finalEval.medianLen,
            inferredPattern: synthesizedRegex,
            source: evaluation.source
        )
    }

    private static func evaluateVariant(
        hits: [LineHit],
        volumeHits: [LineHit],
        specialHits: [LineHit],
        evaluation: CandidatePlanEvaluation,
        totalLength: Int
    ) -> EvaluatedVariant? {
        let merged = (hits + volumeHits + specialHits).sorted { $0.location < $1.location }
        var cleaned = cleanHits(merged, totalLength: totalLength)
        guard cleaned.count >= 2 else { return nil }

        // 对含数字序列做邻域一致性离群假标题剔除
        if !evaluation.isNonNumeric {
            cleaned = pruneOutliers(cleaned, totalLength: totalLength)
            guard cleaned.count >= 2 else { return nil }
        }

        // 先做一次基础评估，符合高单调性条件则执行缺章回捞
        let initialEval = scoreSequence(cleaned, totalLength: totalLength, prior: evaluation.prior, isNonNumeric: evaluation.isNonNumeric)
        if !evaluation.isNonNumeric,
           !evaluation.softPool.isEmpty,
           initialEval.score >= 60,
           initialEval.monotonicRatio >= 0.78 {
            cleaned = rescueMissingGaps(cleaned: cleaned, softPool: evaluation.softPool)
        }

        let finalEval = scoreSequence(cleaned, totalLength: totalLength, prior: evaluation.prior, isNonNumeric: evaluation.isNonNumeric)
        guard finalEval.validForPlan, finalEval.score >= 35 else { return nil }

        let mainCount = cleaned.filter { !$0.isVolume && !$0.isSpecial }.count
        return EvaluatedVariant(cleaned: cleaned, eval: finalEval, mainChapterCount: mainCount)
    }

    private static func cleanHits(_ hits: [LineHit], totalLength: Int) -> [LineHit] {
        guard hits.count > 1 else { return hits }
        var list = hits

        // A. 跳过文首目录页（前 15% 区间内连续 >= 5 个间距 < 80 字的密集短行块）
        let tocBoundary = Int(Double(totalLength) * 0.15)
        var tocEndIndex = 0
        var denseCount = 0
        for i in 0..<(list.count - 1) {
            if list[i].location > tocBoundary { break }
            if list[i + 1].location - list[i].location < 80 {
                denseCount += 1
                tocEndIndex = i + 1
            } else if denseCount >= 5 {
                break
            } else {
                denseCount = 0
            }
        }
        if denseCount >= 5, tocEndIndex + 1 < list.count {
            list = Array(list[(tocEndIndex + 1)...])
        }

        // B. 合并爬虫重复标题（间距 < 60 字且非卷节点，优先保留非句号结尾的正规标题）
        var deduped: [LineHit] = []
        for hit in list {
            if let prev = deduped.last, !prev.isVolume, !hit.isVolume,
               hit.location - prev.location < 60,
               (prev.number != nil && prev.number == hit.number) ||
               prev.title == hit.title ||
               hit.title.hasPrefix(prev.title) {
                if (prev.endsWithPeriod && !hit.endsWithPeriod) ||
                   (prev.endsWithPeriod == hit.endsWithPeriod && hit.title.count > prev.title.count) {
                    deduped[deduped.count - 1] = hit
                }
                continue
            }
            deduped.append(hit)
        }
        return deduped
    }

    private static func pruneOutliers(_ hits: [LineHit], totalLength: Int) -> [LineHit] {
        var current = hits
        for _ in 0..<2 {
            let mainIndices = current.indices.filter { !current[$0].isVolume && !current[$0].isSpecial && current[$0].number != nil }
            guard mainIndices.count >= 4 else { break }

            // 计算粗略章节长度中位数
            var rawLens: [Int] = []
            for k in 0..<mainIndices.count {
                let idx = mainIndices[k]
                let nextLoc = (k + 1 < mainIndices.count) ? current[mainIndices[k + 1]].location : totalLength
                rawLens.append(nextLoc - current[idx].location)
            }
            let sortedLens = rawLens.sorted()
            let medianLen = sortedLens[sortedLens.count / 2]

            var removeOffsets = Set<Int>()

            // 1. 首项孤立野值检查（例如版权页年份 2023 排在 第1章 之前）
            if mainIndices.count >= 4 {
                let i0 = mainIndices[0], i1 = mainIndices[1], i2 = mainIndices[2]
                if let n0 = current[i0].number, let n1 = current[i1].number, let n2 = current[i2].number,
                   n1 <= 3, (1...3).contains(n2 - n1),
                   (n0 > n1 + 10 || n0 < 0),
                   (current[i1].location - current[i0].location) < max(250, medianLen / 4) {
                    removeOffsets.insert(i0)
                }
            }

            // 2. 中间单点破坏桥梁连续性检查（例如 14 -> [1/2000] -> 15）
            if mainIndices.count >= 3 {
                for k in 1..<(mainIndices.count - 1) {
                    let iPrev = mainIndices[k - 1]
                    let iCur = mainIndices[k]
                    let iNext = mainIndices[k + 1]

                    // 卷节点紧邻重置不误杀
                    let hasVolumeBetween = (iPrev..<iCur).contains { current[$0].isVolume }
                    if hasVolumeBetween { continue }

                    guard let nPrev = current[iPrev].number,
                          let nCur = current[iCur].number,
                          let nNext = current[iNext].number else { continue }

                    // 如果 cur <= 2 且紧跟它的下一个是 cur + 1（合法新卷重置），保留
                    if nCur <= 2 && nNext == nCur + 1 {
                        continue
                    }

                    let bridgeDiff = nNext - nPrev
                    if bridgeDiff >= 1 && bridgeDiff <= 3 {
                        if !(nCur > nPrev && nCur < nNext) {
                            removeOffsets.insert(iCur)
                        }
                    }
                }
            }

            if removeOffsets.isEmpty { break }
            current = current.enumerated().compactMap { removeOffsets.contains($0.offset) ? nil : $0.element }
        }
        return current
    }

    private static func rescueMissingGaps(cleaned: [LineHit], softPool: [LineHit]) -> [LineHit] {
        var result = cleaned
        var existingLocations = Set(cleaned.map(\.location))
        var insertions: [LineHit] = []

        let mainIndices = cleaned.indices.filter { !cleaned[$0].isVolume && !cleaned[$0].isSpecial && cleaned[$0].number != nil }
        guard mainIndices.count >= 2 else { return cleaned }

        for k in 0..<(mainIndices.count - 1) {
            let cur = cleaned[mainIndices[k]]
            let next = cleaned[mainIndices[k + 1]]
            guard let nCur = cur.number, let nNext = next.number, nNext - nCur == 2 else { continue }

            let targetNum = nCur + 1
            let minLoc = cur.location + 150
            let maxLoc = next.location - 150
            guard minLoc < maxLoc else { continue }

            let matches = softPool.filter {
                $0.number == targetNum &&
                $0.location > minLoc &&
                $0.location < maxLoc &&
                !existingLocations.contains($0.location)
            }
            if matches.count == 1, let rescued = matches.first {
                insertions.append(rescued)
                existingLocations.insert(rescued.location)
            }
        }

        if !insertions.isEmpty {
            result.append(contentsOf: insertions)
            result.sort { $0.location < $1.location }
        }
        return result
    }

    private struct SequenceEvalResult {
        let score: Double
        let rawScore: Double
        let medianLen: Int
        let monotonicRatio: Double
        let stepOnePairs: Int
        let validForPlan: Bool
    }

    private static func scoreSequence(
        _ hits: [LineHit],
        totalLength: Int,
        prior: Double,
        isNonNumeric: Bool
    ) -> SequenceEvalResult {
        var lengths: [Int] = []
        var nonVolumeHits: [LineHit] = []
        for i in 0..<hits.count {
            let nextLoc = (i + 1 < hits.count) ? hits[i + 1].location : totalLength
            if !hits[i].isVolume {
                lengths.append(max(0, nextLoc - hits[i].location))
                nonVolumeHits.append(hits[i])
            }
        }
        guard !lengths.isEmpty else {
            return SequenceEvalResult(score: 0, rawScore: 0, medianLen: 0, monotonicRatio: 0, stepOnePairs: 0, validForPlan: false)
        }

        let sortedLen = lengths.sorted()
        let median = sortedLen[sortedLen.count / 2]
        let tinyRatio = Double(lengths.filter { $0 < 100 }.count) / Double(lengths.count)

        // A. 序号单调与连续性 (0...35)
        var seqScore = 0.0
        var monotonicRatio = 0.0
        var stepOnePairs = 0
        if isNonNumeric {
            seqScore = 18.0
        } else {
            let distinctNums = Set(nonVolumeHits.compactMap(\.number))
            // 防止类似英语第一人称 "I ..." 在全文出现多次却全部是数字 1 的伪章节
            if distinctNums.count < 2 {
                return SequenceEvalResult(score: 0, rawScore: 0, medianLen: median, monotonicRatio: 0, stepOnePairs: 0, validForPlan: false)
            }

            var validPairs = 0
            var goodPoints = 0.0
            var lastNum: Int? = nil
            for hit in hits {
                if hit.isVolume { lastNum = nil; continue }
                guard let n = hit.number else { continue }
                if let prev = lastNum {
                    validPairs += 1
                    let diff = n - prev
                    if diff == 1 {
                        goodPoints += 1.0
                        stepOnePairs += 1
                    } else if diff >= 2 && diff <= 5 {
                        goodPoints += 0.75
                    } else if hit.secondaryNumber != nil && prev == n {
                        goodPoints += 0.7
                    }
                }
                lastNum = n
            }
            if validPairs > 0 {
                monotonicRatio = goodPoints / Double(validPairs)
                seqScore = monotonicRatio * 35.0
            } else {
                seqScore = 12.0
            }
        }

        // B. 章节字数分布健康度 (0...25)
        var lenScore = 0.0
        if (400...25000).contains(median) {
            lenScore += 15.0
        } else if (150...40000).contains(median) {
            lenScore += 8.0
        }
        lenScore += max(0.0, 10.0 * (1.0 - tinyRatio * 2.5))

        // C. 全文覆盖度 (0...15) — 防住局部 1. 2. 3. 列表骗高分
        var coverageScore = 0.0
        if totalLength > 0, let firstLoc = hits.first?.location {
            let leadingRatio = Double(firstLoc) / Double(totalLength)
            if leadingRatio <= 0.15 {
                coverageScore += 5.0
            } else if leadingRatio <= 0.30 {
                coverageScore += 2.5
            }

            let maxLen = sortedLen.last ?? totalLength
            let maxChapterRatio = Double(maxLen) / Double(totalLength)
            if lengths.count >= 3 {
                if maxChapterRatio <= 0.45 {
                    coverageScore += 10.0
                } else if maxChapterRatio <= 0.70 {
                    coverageScore += max(0.0, 10.0 * (1.0 - (maxChapterRatio - 0.45) / 0.25))
                }
            } else {
                coverageScore += 6.0
            }
        }

        // D. 排版上下文一致性 (0...10)
        var layoutScore = 0.0
        if !nonVolumeHits.isEmpty {
            let cleanStartCount = nonVolumeHits.filter { $0.prevEndsSentence || $0.hasBlankBefore || $0.location == 0 }.count
            let cleanStartRatio = Double(cleanStartCount) / Double(nonVolumeHits.count)
            layoutScore += cleanStartRatio * 6.0

            var indentCounts: [LeadingIndentKind: Int] = [:]
            for h in nonVolumeHits {
                indentCounts[h.indentKind, default: 0] += 1
            }
            let maxIndent = indentCounts.values.max() ?? 0
            let indentConsistency = Double(maxIndent) / Double(nonVolumeHits.count)
            layoutScore += indentConsistency * 4.0
        }

        // E. 锚点特异性先验 (0...10)
        let priorScore = min(10.0, max(0.0, prior))

        // F. 标题多样性与长度健康度 (0...5)
        var diversityScore = 0.0
        let mainTitles = nonVolumeHits.filter { !$0.isSpecial }.map(\.title)
        if !mainTitles.isEmpty {
            let uniqueRatio = Double(Set(mainTitles).count) / Double(mainTitles.count)
            if isNonNumeric && uniqueRatio < 0.60 {
                return SequenceEvalResult(score: 0, rawScore: 0, medianLen: median, monotonicRatio: 0, stepOnePairs: 0, validForPlan: false)
            }
            if uniqueRatio >= 0.80 {
                diversityScore += 5.0
            } else {
                diversityScore += uniqueRatio * 5.0
            }
        }

        let rawScore = seqScore + lenScore + coverageScore + layoutScore + priorScore + diversityScore
        let totalScore = min(100.0, rawScore)
        return SequenceEvalResult(
            score: totalScore,
            rawScore: rawScore,
            medianLen: median,
            monotonicRatio: monotonicRatio,
            stepOnePairs: stepOnePairs,
            validForPlan: true
        )
    }

    private static func buildChapters(from hits: [LineHit], totalLength: Int) -> [SmartChapterItem] {
        var result: [SmartChapterItem] = []
        if let first = hits.first, first.location > 80 {
            result.append(SmartChapterItem(
                title: "前言",
                range: NSRange(location: 0, length: first.location),
                isVolume: false,
                isSpecial: true
            ))
        }
        for i in 0..<hits.count {
            let start = hits[i].location
            let end = (i + 1 < hits.count) ? hits[i + 1].location : totalLength
            result.append(SmartChapterItem(
                title: hits[i].title,
                range: NSRange(location: start, length: max(0, end - start)),
                isVolume: hits[i].isVolume,
                isSpecial: hits[i].isSpecial
            ))
        }
        return result
    }

    // MARK: - Stage 3: Minimal Regex Synthesis & Self-Verification

    private static func synthesizeRegex(from mainHits: [LineHit]) -> String? {
        let parsedHits = mainHits.filter { $0.parsedNumber != nil }
        guard parsedHits.count >= 2 else { return nil }

        // 1. 左前缀
        let rawPrefixes = parsedHits.map(\.leftPrefix)
        let prefixPattern: String
        let needCaseInsensitive: Bool
        if rawPrefixes.allSatisfy({ $0.isEmpty }) {
            prefixPattern = ""
            needCaseInsensitive = parsedHits.contains {
                guard let pn = $0.parsedNumber else { return false }
                return pn.kind == .romanASCII && pn.isLowercaseRoman
            }
        } else {
            let uniquePrefixes = Set(rawPrefixes)
            let anyMixedCase = Set(rawPrefixes.map { $0.lowercased() }).count < uniquePrefixes.count
            let samplePrefix = rawPrefixes.first(where: { !$0.isEmpty }) ?? ""
            prefixPattern = escapeLiteralGeneralizingWhitespace(samplePrefix)
            needCaseInsensitive = anyMixedCase || parsedHits.contains {
                guard let pn = $0.parsedNumber else { return false }
                return (pn.kind == .romanASCII && pn.isLowercaseRoman) || pn.kind == .englishWord
            }
        }

        // 2. 数字槽位
        let parsedNumbers = parsedHits.compactMap(\.parsedNumber)
        let distinctKinds = Set(parsedNumbers.map(\.kind))
        let numberPattern: String
        if distinctKinds.count == 1, let singleKind = distinctKinds.first {
            numberPattern = synthesizeNumberSlot(kind: singleKind, samples: parsedNumbers)
        } else {
            let parts = Array(Set(parsedNumbers.map(\.kind))).sorted { "\($0)" < "\($1)" }.map { kind in
                synthesizeNumberSlot(kind: kind, samples: parsedNumbers.filter { $0.kind == kind })
            }
            numberPattern = "(?:" + parts.joined(separator: "|") + ")"
        }

        // 3. 右量词
        let units = Set(parsedHits.map(\.rightUnit).filter { !$0.isEmpty })
        let unitPattern: String
        if units.isEmpty {
            unitPattern = ""
        } else if units.count == 1, let u = units.first {
            unitPattern = NSRegularExpression.escapedPattern(for: u)
        } else {
            let escaped = units.sorted().map { NSRegularExpression.escapedPattern(for: $0) }.joined()
            unitPattern = "[\(escaped)]"
        }

        // 4. 分隔符 + 标题载荷
        let hasNoneEnd = parsedHits.contains {
            if case .noneEnd = $0.sepKind { return true }
            return false
        }
        let hasWS = parsedHits.contains {
            if case .whitespace = $0.sepKind { return true }
            return false
        }
        let punctChars = Set(parsedHits.compactMap { hit -> Character? in
            if case .punct(let ch) = hit.sepKind { return ch }
            return nil
        })
        let hasDirect = parsedHits.contains {
            if case .directText = $0.sepKind { return true }
            return false
        }

        let maxTitleLen = max(24, min(65, (parsedHits.map(\.titlePayload.count).max() ?? 20) + 14))
        let isBare = prefixPattern.isEmpty && unitPattern.isEmpty && parsedHits.allSatisfy { $0.rightTail.isEmpty }
        let singleKind = distinctKinds.count == 1 ? distinctKinds.first : nil

        let tailSuffix: String
        let tails = Set(parsedHits.map(\.rightTail).filter { !$0.isEmpty })
        if let tail = tails.first {
            tailSuffix = #"[ \t\u3000]*"# + NSRegularExpression.escapedPattern(for: tail)
        } else {
            tailSuffix = ""
        }

        let afterUnitPart: String
        if !hasWS && punctChars.isEmpty && !hasDirect {
            // 纯序号行
            afterUnitPart = ""
        } else if hasDirect && !hasWS && punctChars.isEmpty && !hasNoneEnd {
            // 纯无空格直连文字（01初遇 / 1初遇 / 一初遇 / I初遇 / Ⅰ初遇）
            let directGuard = buildDirectTextTitlePattern(
                kind: singleKind,
                isBare: isBare,
                maxLen: maxTitleLen,
                addBodyNegativeLookahead: isBare
            )
            afterUnitPart = directGuard
        } else if (hasWS || !punctChars.isEmpty) && !hasDirect {
            var sepClassParts = ""
            if hasWS || !punctChars.isEmpty {
                sepClassParts += #" \t\u3000"#
            }
            for ch in punctChars.sorted() {
                sepClassParts += escapeInsideCharClass(ch)
            }
            let titleSegment = "[\(sepClassParts)]+[^\\r\\n]{1,\(maxTitleLen)}"
            afterUnitPart = hasNoneEnd ? "(?:\(titleSegment))?" : titleSegment
        } else {
            // 混合分隔（如带空格/标点与无空格直连或纯序号混用）
            var branches: [String] = []
            if hasWS || !punctChars.isEmpty {
                var sepClassParts = #" \t\u3000"#
                for ch in punctChars.sorted() {
                    sepClassParts += escapeInsideCharClass(ch)
                }
                branches.append("[\(sepClassParts)]+[^\\r\\n]{1,\(maxTitleLen)}")
            }
            if hasDirect {
                branches.append(buildDirectTextTitlePattern(
                    kind: singleKind,
                    isBare: isBare,
                    maxLen: maxTitleLen,
                    addBodyNegativeLookahead: isBare
                ))
            }
            let joined = "(?:" + branches.joined(separator: "|") + ")"
            afterUnitPart = hasNoneEnd ? "\(joined)?" : joined
        }

        let flags = needCaseInsensitive ? "(?i)" : ""
        let pattern = "^\(flags)" + #"[ \t\u3000]*"# + prefixPattern + numberPattern + unitPattern + afterUnitPart + tailSuffix + #"[ \t\u3000]*$"#
        return pattern
    }

    private static func synthesizeNumberSlot(kind: NumberKind, samples: [ParsedNumber]) -> String {
        switch kind {
        case .arabic:
            let hasFW = samples.contains(where: \.hasFullwidthDigit)
            let anyLeadingZero = samples.contains(where: \.hasLeadingZero)
            let anySingleDigit = samples.contains { $0.width == 1 }
            let minWidth = samples.map(\.width).min() ?? 1
            let minVal = samples.map(\.value).min() ?? 1

            let digitUnit = hasFW ? "[0-9０-９]" : "\\d"
            if anyLeadingZero && !anySingleDigit && minWidth >= 2 {
                return "\(digitUnit){\(minWidth),}"
            } else if !anyLeadingZero && minVal >= 1 && !hasFW {
                return "[1-9]\\d*"
            } else {
                return "\(digitUnit)+"
            }

        case .chinese:
            let hasTrad = samples.contains(where: \.hasTraditionalZh)
            if hasTrad {
                return "[〇零一二两兩三四五六七八九十百千万壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬]+"
            }
            return "[〇零一二两三四五六七八九十百千万]+"

        case .romanASCII:
            return romanBodyPattern

        case .romanUnicode:
            let hasLower = samples.contains(where: \.isLowercaseRoman)
            return hasLower ? "[Ⅰ-ⅫⅬⅭⅮⅯⅰ-ⅿ]+" : "[Ⅰ-ⅫⅬⅭⅮⅯ]+"

        case .circled:
            return "[①-⑳]"

        case .englishWord:
            return "(?:\(enWordNumberPattern))"

        case .compound:
            let seps = Set(samples.compactMap(\.compoundSeparator))
            let sepClass = seps.isEmpty ? "[-.]" : "[" + seps.sorted().map { escapeInsideCharClass($0.first!) }.joined() + "]"
            return "\\d+\(sepClass)\\d+"
        }
    }

    private static func buildDirectTextTitlePattern(
        kind: NumberKind?,
        isBare: Bool,
        maxLen: Int,
        addBodyNegativeLookahead: Bool
    ) -> String {
        let restLen = max(1, maxLen - 1)
        let negativeLookahead: String
        if addBodyNegativeLookahead {
            switch kind {
            case .arabic:
                negativeLookahead = "(?!个|個|名|位|件|条|條|次|遍|步|人|只|隻|套|把|张|張|台|辆|輛|层|層|楼|级|岁|歲|万|萬|亿|億|元|块|塊|米|斤|克|吨|度|倍|成|折|%|％|℃|号|號|日|秒|时|時|天|月|年\\d|点\\d|分\\d)"
            case .chinese:
                negativeLookahead = "(?!个|個|名|位|件|条|條|次|遍|回|趟|声|聲|步|天|日|月|年|时|時|分|秒|的|了|着|过|過|是|就|也|都|才|在|把|被|给|給|说|說|道|问|問|看|听|聽|走|来|來|去)"
            case .romanASCII:
                negativeLookahead = "(?![A-Za-z'])"
            default:
                negativeLookahead = ""
            }
        } else if kind == .romanASCII {
            negativeLookahead = "(?![A-Za-z'])"
        } else {
            negativeLookahead = ""
        }

        let firstCharClass: String
        switch kind {
        case .arabic:
            firstCharClass = "[^\\s0-9０-９:：、.\\-—–·/]"
        case .chinese:
            firstCharClass = "[^\\s〇零一二两兩三四五六七八九十百千万壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬:：、.\\-—–·/]"
        case .romanASCII:
            firstCharClass = "[^\\sA-Za-z':：、.\\-—–·/]"
        case .romanUnicode:
            firstCharClass = "[^\\sⅠ-ⅫⅬⅭⅮⅯⅰ-ⅿ:：、.\\-—–·/]"
        default:
            firstCharClass = "[^\\s:：、.\\-—–·/]"
        }

        let prefixGuard = isBare ? negativeLookahead : ""
        return "\(prefixGuard)\(firstCharClass)[^\\r\\n]{0,\(restLen)}"
    }

    private static func synthesizeDecorativeRegex(leading: String, trailing: String, items: [String]) -> String {
        let leadPat = leading.isEmpty ? "" : escapeLiteralGeneralizingWhitespace(leading) + #"[ \t\u3000]*"#
        let trailPat = trailing.isEmpty ? "" : #"[ \t\u3000]*"# + escapeLiteralGeneralizingWhitespace(trailing)
        let maxLen = max(12, min(35, (items.map(\.count).max() ?? 20)))
        return #"^[ \t\u3000]*"# + leadPat + "[^\\r\\n。，；、,;]{1,\(maxLen)}" + trailPat + #"[ \t\u3000]*$"#
    }

    private static func verifyAndRefineRegex(
        initialPattern: String,
        targetMainHits: [LineHit],
        nsText: NSString,
        isBareDirectText: Bool,
        bareKind: NumberKind?
    ) -> String? {
        guard !targetMainHits.isEmpty else { return nil }
        guard let rx1 = try? NSRegularExpression(pattern: initialPattern, options: [.anchorsMatchLines]) else {
            return nil
        }

        let targetLocations = Set(targetMainHits.map(\.location))
        let f1Initial = evaluateRegexF1(regex: rx1, nsText: nsText, targetLocations: targetLocations)
        if f1Initial.precision >= 0.85 {
            return initialPattern
        }

        // 收紧一轮：追加行尾标点负向前瞻，若正文允许句号标题则保留句号
        let allowPeriod = targetMainHits.contains(where: \.endsWithPeriod)
        let badTrailLookahead = allowPeriod ? "(?![^\\r\\n]*[，；、,;]$)" : "(?![^\\r\\n]*[。，；、,;]$)"
        let tightenedPattern: String
        if initialPattern.hasPrefix("^") && !initialPattern.contains(badTrailLookahead) {
            tightenedPattern = "^\(badTrailLookahead)" + String(initialPattern.dropFirst())
        } else {
            tightenedPattern = initialPattern
        }

        if let rx2 = try? NSRegularExpression(pattern: tightenedPattern, options: [.anchorsMatchLines]) {
            let f1Tight = evaluateRegexF1(regex: rx2, nsText: nsText, targetLocations: targetLocations)
            if f1Tight.f1 >= f1Initial.f1 {
                return tightenedPattern
            }
        }
        return initialPattern
    }

    private static func evaluateRegexF1(
        regex: NSRegularExpression,
        nsText: NSString,
        targetLocations: Set<Int>
    ) -> (precision: Double, recall: Double, f1: Double) {
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: nsText as String, options: [], range: fullRange)
        guard !matches.isEmpty else { return (0, 0, 0) }
        let matchedLocations = Set(matches.map { $0.range.location })
        let tp = matchedLocations.intersection(targetLocations).count
        let precision = Double(tp) / Double(matchedLocations.count)
        let recall = Double(tp) / Double(max(1, targetLocations.count))
        let f1 = (precision + recall > 0) ? (2 * precision * recall) / (precision + recall) : 0
        return (precision, recall, f1)
    }

    // MARK: - Plan Deduplication & Naming

    private static func deduplicatePlans(_ sortedPlans: [SmartChapterPlan]) -> [SmartChapterPlan] {
        var accepted: [SmartChapterPlan] = []
        for candidate in sortedPlans {
            let candSet = Set(candidate.chapters.filter { !$0.isVolume && !$0.isSpecial }.map { $0.range.location })
            var mergedIntoExisting = false
            for idx in accepted.indices {
                let existing = accepted[idx]
                let existSet = Set(existing.chapters.filter { !$0.isVolume && !$0.isSpecial }.map { $0.range.location })
                let unionCount = candSet.union(existSet).count
                guard unionCount > 0 else { continue }
                let jaccard = Double(candSet.intersection(existSet).count) / Double(unionCount)
                if jaccard >= 0.88 {
                    // 若分数接近（3 分以内），优先保留内置预设名并携带推演出的干净正则
                    if existing.source != .preset && candidate.source == .preset && (existing.score - candidate.score) <= 3.0 {
                        accepted[idx] = SmartChapterPlan(
                            id: candidate.id,
                            name: candidate.name,
                            score: max(candidate.score, existing.score),
                            chapters: candidate.chapters,
                            medianWordCount: candidate.medianWordCount,
                            inferredPattern: candidate.inferredPattern ?? existing.inferredPattern,
                            source: .preset
                        )
                    } else if existing.inferredPattern == nil, let pat = candidate.inferredPattern {
                        accepted[idx] = SmartChapterPlan(
                            id: existing.id,
                            name: existing.name,
                            score: existing.score,
                            chapters: existing.chapters,
                            medianWordCount: existing.medianWordCount,
                            inferredPattern: pat,
                            source: existing.source
                        )
                    }
                    mergedIntoExisting = true
                    break
                }
            }
            if !mergedIntoExisting {
                accepted.append(candidate)
            }
        }
        return accepted
    }

    private static func computePrior(
        leftPrefix: String,
        rightUnit: String,
        rightTail: String,
        numberKind: NumberKind,
        obsList: [PivotObservation]
    ) -> Double {
        let isBare = leftPrefix.isEmpty && rightUnit.isEmpty && rightTail.isEmpty
        if !isBare {
            var score = 7.5
            if !leftPrefix.isEmpty && !rightUnit.isEmpty { score += 2.0 }
            else if !rightTail.isEmpty { score += 1.0 }
            if obsList.count >= 5 { score += 0.5 }
            return min(10.0, score)
        }

        let hasLeadingZero = obsList.contains { $0.parsedNumber.hasLeadingZero }
        let hasPunct = obsList.contains {
            if case .punct = $0.sepKind { return true }
            return false
        }
        let hasWS = obsList.contains {
            if case .whitespace = $0.sepKind { return true }
            return false
        }
        let hasDirect = obsList.contains {
            if case .directText = $0.sepKind { return true }
            return false
        }

        switch numberKind {
        case .romanUnicode, .circled:
            return hasPunct || hasWS ? 7.5 : 6.8
        case .compound:
            return 7.5
        case .arabic:
            if hasLeadingZero {
                return (hasPunct || hasWS) ? 7.2 : 6.8
            }
            if hasPunct { return 6.6 }
            if hasWS { return 6.0 }
            if hasDirect { return 5.4 }
            return 4.2
        case .chinese:
            if hasPunct { return 7.0 }
            if hasWS { return 6.4 }
            if hasDirect { return 5.2 }
            return 4.2
        case .romanASCII:
            if hasPunct || hasWS { return 6.5 }
            if hasDirect { return 5.8 }
            return 4.5
        case .englishWord:
            return 6.0
        }
    }

    private static func buildDisplayName(from obsList: [PivotObservation], isMixedNumberSystem: Bool) -> String {
        guard let sample = obsList.first else { return "自动推演格式" }
        let numDesc: String
        if isMixedNumberSystem {
            numDesc = "混合序号"
        } else {
            switch sample.parsedNumber.kind {
            case .arabic:
                numDesc = obsList.contains(where: { $0.parsedNumber.hasLeadingZero }) ? "0X数字" : "数字"
            case .chinese:
                numDesc = "中文数字"
            case .romanASCII, .romanUnicode:
                numDesc = "罗马数字"
            case .circled:
                numDesc = "圆圈序号"
            case .englishWord:
                numDesc = "英文数字"
            case .compound:
                numDesc = "复合序号"
            }
        }

        let isBare = sample.leftPrefix.isEmpty && sample.rightUnit.isEmpty && sample.rightTail.isEmpty
        if isBare {
            let sepDesc: String
            switch sample.sepKind {
            case .whitespace: sepDesc = "空格标题"
            case .punct(let ch): sepDesc = "“\(ch)”分隔"
            case .directText: sepDesc = "无空格直连"
            case .noneEnd: sepDesc = "独立序号行"
            }
            return "推演：\(numDesc)\(sepDesc)"
        } else {
            let sampleShow = [sample.leftPrefix, sample.parsedNumber.raw, sample.rightUnit, sample.rightTail]
                .joined()
                .trimmingCharacters(in: .whitespaces)
            let clipped = String(sampleShow.prefix(16))
            return "推演：\(clipped)..."
        }
    }

    // MARK: - Helpers & Number Parsers

    private static func makeAuxiliaryHit(from cand: CandidateLine, isVolume: Bool, isSpecial: Bool) -> LineHit {
        LineHit(
            title: cand.title,
            location: cand.location,
            number: nil,
            secondaryNumber: nil,
            isVolume: isVolume,
            isSpecial: isSpecial,
            indentKind: cand.indentKind,
            hasBlankBefore: cand.hasBlankBefore,
            hasBlankAfter: cand.hasBlankAfter,
            prevEndsSentence: cand.prevEndsSentence,
            parsedNumber: nil,
            leftPrefix: "",
            rightUnit: "",
            rightTail: "",
            sepKind: .noneEnd,
            titlePayload: "",
            endsWithPeriod: cand.endsWithPeriod
        )
    }

    private static func makeHit(from obs: PivotObservation, candidate: CandidateLine) -> LineHit {
        LineHit(
            title: candidate.title,
            location: candidate.location,
            number: obs.parsedNumber.value,
            secondaryNumber: obs.parsedNumber.secondaryValue,
            isVolume: false,
            isSpecial: false,
            indentKind: candidate.indentKind,
            hasBlankBefore: candidate.hasBlankBefore,
            hasBlankAfter: candidate.hasBlankAfter,
            prevEndsSentence: candidate.prevEndsSentence,
            parsedNumber: obs.parsedNumber,
            leftPrefix: obs.leftPrefix,
            rightUnit: obs.rightUnit,
            rightTail: obs.rightTail,
            sepKind: obs.sepKind,
            titlePayload: obs.titlePayload,
            endsWithPeriod: candidate.endsWithPeriod
        )
    }

    private static func cleanLine(_ s: String) -> String {
        s.trimmingCharacters(in: lineTrimSet)
    }

    private static func isLikelyBodyLine(_ s: String) -> Bool {
        guard let first = s.first, let last = s.last else { return true }
        if hardBadEndings.contains(last) { return true }
        if (first == "“" && !s.contains("”")) ||
           (first == "「" && !s.contains("」")) ||
           (first == "『" && !s.contains("』")) ||
           (first == "\"" && s.filter({ $0 == "\"" }).count == 1) {
            return true
        }
        // 完整引号包裹的对白句（如 “第一章写完了？”）视为正文对白
        if (first == "“" && last == "”") || (first == "\"" && last == "\"") {
            return true
        }
        if first == "「" && last == "」" {
            if s.count > 20 || s.contains(where: { "。，！？；,!?".contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func isDecorSymbol(_ ch: Character) -> Bool {
        "=-—–*~★☆◆◇■□●○#【】[]（）()《》<>·•|:：/\\".contains(ch)
    }

    private static func isBodyFollowWord(trimmed: String, matchEnd: Int, ruleId: String) -> Bool {
        guard ruleId == "zh_std" || ruleId == "zh_no_di" || ruleId == "num_sep" else { return false }
        let ns = trimmed as NSString
        var idx = matchEnd
        if idx < ns.length {
            let charRange = ns.rangeOfComposedCharacterSequence(at: idx)
            let ch = ns.substring(with: charRange)
            if "章回节節集幕话話折".contains(ch) { idx = NSMaxRange(charRange) }
        }
        if idx < ns.length {
            let nextRange = ns.rangeOfComposedCharacterSequence(at: idx)
            let nextStr = ns.substring(with: nextRange)
            if let nextChar = nextStr.first, bodyFollowSet.contains(nextChar) { return true }
        }
        return false
    }

    private static func normalizePrefixForGrouping(_ prefix: String) -> String {
        let collapsed = prefix.replacingOccurrences(of: #"[ \t\u3000\u00A0]+"#, with: " ", options: .regularExpression)
        if collapsed.allSatisfy({ $0.isASCII }) {
            return collapsed.lowercased()
        }
        return collapsed
    }

    private static func escapeLiteralGeneralizingWhitespace(_ s: String) -> String {
        var result = ""
        var inSpace = false
        for ch in s {
            if ch == " " || ch == "\t" || ch == "\u{3000}" || ch == "\u{00A0}" {
                if !inSpace {
                    result += #"[ \t\u3000]+"#
                    inSpace = true
                }
            } else {
                inSpace = false
                result += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        return result
    }

    private static func escapeInsideCharClass(_ ch: Character) -> String {
        switch ch {
        case "-", "]", "[", "\\", "^":
            return "\\\(ch)"
        default:
            return String(ch)
        }
    }

    private static func fnv1aHex(_ input: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private static func isArabicDigit(_ ch: Character) -> Bool {
        (ch >= "0" && ch <= "9") || (ch >= "０" && ch <= "９")
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        (ch >= "A" && ch <= "Z") || (ch >= "a" && ch <= "z")
    }

    private static func isASCIIRomanChar(_ ch: Character) -> Bool {
        switch ch {
        case "I", "V", "X", "L", "C", "D", "M",
             "i", "v", "x", "l", "c", "d", "m":
            return true
        default:
            return false
        }
    }

    private static func isCJKChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    private static func parseAnyNumber(_ raw: String) -> ParsedNumber? {
        let trimmed = raw.trimmingCharacters(in: lineTrimSet)
        guard !trimmed.isEmpty else { return nil }
        let half = trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed

        if half.allSatisfy({ $0 >= "0" && $0 <= "9" }), let val = Int(half), val <= 99999 {
            return ParsedNumber(
                kind: .arabic,
                value: val,
                secondaryValue: nil,
                raw: trimmed,
                utf16Length: (trimmed as NSString).length,
                width: trimmed.count,
                hasLeadingZero: trimmed.count >= 2 && half.hasPrefix("0"),
                hasFullwidthDigit: trimmed.contains { $0 >= "０" && $0 <= "９" },
                hasTraditionalZh: false,
                isLowercaseRoman: false,
                compoundSeparator: nil
            )
        }

        if let (rVal, isLower) = parseStrictASCIIRoman(trimmed) {
            return ParsedNumber(
                kind: .romanASCII,
                value: rVal,
                secondaryValue: nil,
                raw: trimmed,
                utf16Length: (trimmed as NSString).length,
                width: trimmed.count,
                hasLeadingZero: false,
                hasFullwidthDigit: false,
                hasTraditionalZh: false,
                isLowercaseRoman: isLower,
                compoundSeparator: nil
            )
        }

        if let uVal = parseUnicodeRoman(trimmed) {
            return ParsedNumber(
                kind: .romanUnicode,
                value: uVal,
                secondaryValue: nil,
                raw: trimmed,
                utf16Length: (trimmed as NSString).length,
                width: trimmed.count,
                hasLeadingZero: false,
                hasFullwidthDigit: false,
                hasTraditionalZh: false,
                isLowercaseRoman: trimmed.allSatisfy { ("ⅰ"..."ⅿ").contains($0) },
                compoundSeparator: nil
            )
        }

        if let enVal = parseEnglishWordNumber(trimmed) {
            return ParsedNumber(
                kind: .englishWord,
                value: enVal,
                secondaryValue: nil,
                raw: trimmed,
                utf16Length: (trimmed as NSString).length,
                width: trimmed.count,
                hasLeadingZero: false,
                hasFullwidthDigit: false,
                hasTraditionalZh: false,
                isLowercaseRoman: false,
                compoundSeparator: nil
            )
        }

        if let zhVal = parseNumber(trimmed) {
            return ParsedNumber(
                kind: .chinese,
                value: zhVal,
                secondaryValue: nil,
                raw: trimmed,
                utf16Length: (trimmed as NSString).length,
                width: trimmed.count,
                hasLeadingZero: false,
                hasFullwidthDigit: false,
                hasTraditionalZh: trimmed.contains { zhTraditionalCharsSet.contains($0) },
                isLowercaseRoman: false,
                compoundSeparator: nil
            )
        }
        return nil
    }

    private static func parseStrictASCIIRoman(_ raw: String) -> (Int, Bool)? {
        guard !raw.isEmpty, raw.count <= 15 else { return nil }
        let allUpper = raw.allSatisfy { $0 >= "A" && $0 <= "Z" }
        let allLower = raw.allSatisfy { $0 >= "a" && $0 <= "z" }
        guard allUpper || allLower else { return nil }

        let upper = raw.uppercased()
        guard let rx = strictASCIIRomanRegex else { return nil }
        let ns = upper as NSString
        guard rx.firstMatch(in: upper, range: NSRange(location: 0, length: ns.length)) != nil else {
            return nil
        }
        guard let val = parseRoman(upper), (1...3999).contains(val) else { return nil }
        return (val, allLower)
    }

    private static func parseUnicodeRoman(_ raw: String) -> Int? {
        guard !raw.isEmpty else { return nil }
        var total = 0
        var prev = 0
        for ch in raw.reversed() {
            guard let v = unicodeRomanMap[ch] else { return nil }
            total += (v < prev) ? -v : v
            prev = v
        }
        return total > 0 ? total : nil
    }

    private static func parseEnglishWordNumber(_ raw: String) -> Int? {
        let normalized = raw.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = englishWordMap[normalized] {
            return direct
        }
        let parts = normalized.split(separator: " ").map(String.init)
        if parts.count == 2,
           let tens = englishWordMap[parts[0]], tens >= 20, tens % 10 == 0,
           let ones = englishWordMap[parts[1]], (1...9).contains(ones) {
            return tens + ones
        }
        return nil
    }

    private static func parseNumber(_ raw: String) -> Int? {
        guard !raw.isEmpty else { return nil }
        let half = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        if let v = Int(half) { return v }
        if let roman = parseRoman(half.uppercased()) { return roman }

        let hasUnit = half.contains { unitMap[$0] != nil }
        if !hasUnit {
            var val = 0
            for ch in half {
                guard let d = digitMap[ch] else { return nil }
                let (mul, mulOverflow) = val.multipliedReportingOverflow(by: 10)
                if mulOverflow { return nil }
                let (next, addOverflow) = mul.addingReportingOverflow(d)
                if addOverflow { return nil }
                val = next
            }
            return val
        }

        var total = 0, section = 0, number = 0, lastUnit = 1
        var sawZero = false
        for ch in half {
            if let d = digitMap[ch] {
                if d == 0 { sawZero = true } else { number = d; sawZero = false }
            } else if let u = unitMap[ch] {
                if u == 10000 {
                    let (sumSec, sumOverflow) = section.addingReportingOverflow(number)
                    if sumOverflow { return nil }
                    let (scaled, mulOverflow) = sumSec.multipliedReportingOverflow(by: 10000)
                    if mulOverflow { return nil }
                    let (nextTotal, addOverflow) = total.addingReportingOverflow(scaled)
                    if addOverflow { return nil }
                    total = nextTotal
                    section = 0; number = 0; lastUnit = 10000
                } else {
                    if number == 0 && u == 10 && section == 0 { number = 1 }
                    let (scaled, mulOverflow) = number.multipliedReportingOverflow(by: u)
                    if mulOverflow { return nil }
                    let (nextSection, addOverflow) = section.addingReportingOverflow(scaled)
                    if addOverflow { return nil }
                    section = nextSection
                    number = 0; lastUnit = u; sawZero = false
                }
            } else {
                return nil
            }
        }
        if number > 0 && lastUnit >= 100 && !sawZero {
            let (scaled, mulOverflow) = number.multipliedReportingOverflow(by: lastUnit / 10)
            if mulOverflow { return nil }
            let (nextSection, addOverflow) = section.addingReportingOverflow(scaled)
            if addOverflow { return nil }
            section = nextSection
        } else {
            let (nextSection, addOverflow) = section.addingReportingOverflow(number)
            if addOverflow { return nil }
            section = nextSection
        }
        let (finalVal, finalOverflow) = total.addingReportingOverflow(section)
        return finalOverflow ? nil : finalVal
    }

    private static func parseRoman(_ s: String) -> Int? {
        var total = 0, prev = 0
        for ch in s.reversed() {
            guard let v = romanMap[ch] else { return nil }
            total += (v < prev) ? -v : v
            prev = v
        }
        return total > 0 ? total : nil
    }
}
