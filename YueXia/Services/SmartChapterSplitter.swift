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

    enum LeadingIndentKind: Hashable {
        case none
        case spaces
        case fullwidth
        case tab
    }

    struct CandidateLine {
        let title: String
        let location: Int
        let rawLength: Int
        let indentKind: LeadingIndentKind
        let hasBlankBefore: Bool
        var hasBlankAfter: Bool
        let prevEndsSentence: Bool
        let endsWithPeriod: Bool
    }

    enum NumberKind: Hashable {
        case arabic
        case chinese
        case romanASCII
        case romanUnicode
        case circled
        case englishWord
        case compound
    }

    struct ParsedNumber {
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

    struct LineHit {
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
        var absorbedStartLocation: Int? = nil
        var precedingVolumeName: String? = nil

        var effectiveStartLocation: Int {
            absorbedStartLocation ?? location
        }
    }

    enum SepKind: Hashable {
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

    struct PivotObservation {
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

    struct Rule {
        let id: String
        let name: String
        let prior: Double
        let regex: NSRegularExpression
        let numberGroup: Int
    }

    struct CandidatePlanEvaluation {
        let id: String
        let name: String
        let prior: Double
        let source: SmartChapterPlanSource
        let hits: [LineHit]
        let softPool: [LineHit]
        let inferredPatternHint: String?
        let isNonNumeric: Bool
    }

    struct EvaluatedVariant {
        let cleaned: [LineHit]
        let eval: SequenceEvalResult
        let mainChapterCount: Int
    }

    struct SequenceEvalResult {
        let score: Double
        let rawScore: Double
        let medianLen: Int
        let monotonicRatio: Double
        let stepOnePairs: Int
        let validForPlan: Bool
    }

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
                // 卷节点不携带章号，使用标题多样性和正文分布评分。
                isNonNumeric: true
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

    // MARK: - Stage 2: Cleaning, Outlier Pruning, Gap Rescue & 6-Dim Scoring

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
                nsText: nsText,
                totalLength: totalLength
            )
            let allVariant = evaluateVariant(
                hits: evaluation.hits,
                volumeHits: volumeHits,
                specialHits: specialHits,
                evaluation: evaluation,
                nsText: nsText,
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
                nsText: nsText,
                totalLength: totalLength
            )
        } else {
            chosenVariant = evaluateVariant(
                hits: evaluation.hits,
                volumeHits: volumeHits,
                specialHits: specialHits,
                evaluation: evaluation,
                nsText: nsText,
                totalLength: totalLength
            )
        }

        guard let selected = chosenVariant else { return nil }
        let cleaned = selected.cleaned
        let finalEval = selected.eval
        let volumeOnly = evaluation.id == "zh_vol_only"
        let mainHits = cleaned.filter { !$0.isSpecial && $0.isVolume == volumeOnly }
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
        } else if volumeOnly {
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
        nsText: NSString,
        totalLength: Int
    ) -> EvaluatedVariant? {
        let merged = (hits + volumeHits + specialHits).sorted { $0.location < $1.location }
        var cleaned = cleanHits(merged, totalLength: totalLength)
        guard cleaned.count >= 2 else { return nil }

        // 清洗无实质卷首正文的空卷与重复卷标题（仅对非纯卷方案生效）
        if evaluation.id != "zh_vol_only" {
            cleaned = cleanVolumeHits(cleaned, nsText: nsText, totalLength: totalLength)
            guard cleaned.count >= 2 else { return nil }
        }

        // 对含数字序列做邻域一致性离群假标题剔除
        if !evaluation.isNonNumeric {
            cleaned = pruneOutliers(cleaned, totalLength: totalLength)
            guard cleaned.count >= 2 else { return nil }
        }

        // 先做一次基础评估，符合高单调性条件则执行缺章回捞
        let volumeOnly = evaluation.id == "zh_vol_only"
        func score(_ sequence: [LineHit]) -> SequenceEvalResult {
            scoreSequence(sequence, totalLength: totalLength, prior: evaluation.prior,
                          isNonNumeric: evaluation.isNonNumeric, volumeOnly: volumeOnly)
        }
        var finalEval = score(cleaned)
        if !evaluation.isNonNumeric,
           !evaluation.softPool.isEmpty,
           finalEval.score >= 60,
           finalEval.monotonicRatio >= 0.78 {
            cleaned = rescueMissingGaps(cleaned: cleaned, softPool: evaluation.softPool)
            finalEval = score(cleaned)
        }
        guard finalEval.validForPlan, finalEval.score >= 35 else { return nil }

        let mainCount = cleaned.filter { !$0.isSpecial && $0.isVolume == volumeOnly }.count
        return EvaluatedVariant(cleaned: cleaned, eval: finalEval, mainChapterCount: mainCount)
    }

    private static func scoreSequence(
        _ hits: [LineHit],
        totalLength: Int,
        prior: Double,
        isNonNumeric: Bool,
        volumeOnly: Bool
    ) -> SequenceEvalResult {
        var lengths: [Int] = []
        var scoredHits: [LineHit] = []
        for i in 0..<hits.count {
            let nextLoc = (i + 1 < hits.count) ? hits[i + 1].effectiveStartLocation : totalLength
            if hits[i].isVolume == volumeOnly {
                lengths.append(max(0, nextLoc - hits[i].effectiveStartLocation))
                scoredHits.append(hits[i])
            }
        }
        guard !lengths.isEmpty else {
            return SequenceEvalResult(score: 0, rawScore: 0, medianLen: 0, monotonicRatio: 0, stepOnePairs: 0, validForPlan: false)
        }

        let sortedLen = lengths.sorted()
        let median = sortedLen[sortedLen.count / 2]
        let tinyRatio = Double(lengths.filter { $0 < 100 }.count) / Double(lengths.count)

        // 连续编号只出现在正文极短的一段时，不能用末项之后的大段正文充当章节覆盖率。
        if let first = scoredHits.first, let last = scoredHits.last,
           scoredHits.count >= 3, tinyRatio > 0.5,
           last.location - first.location < totalLength / 20,
           scoredHits.allSatisfy({ hit in
               guard hit.leftPrefix.isEmpty, hit.rightUnit.isEmpty, hit.number != nil else { return false }
               if case .punct = hit.sepKind { return true }
               return false
           }) {
            return SequenceEvalResult(score: 0, rawScore: 0, medianLen: median, monotonicRatio: 0, stepOnePairs: 0, validForPlan: false)
        }

        // A. 序号单调与连续性 (0...35)
        var seqScore = 0.0
        var monotonicRatio = 0.0
        var stepOnePairs = 0
        if isNonNumeric {
            seqScore = 18.0
        } else {
            let distinctNums = Set(scoredHits.compactMap(\.number))
            // 防止类似英语第一人称 "I ..." 在全文出现多次却全部是数字 1 的伪章节
            if distinctNums.count < 2 {
                return SequenceEvalResult(score: 0, rawScore: 0, medianLen: median, monotonicRatio: 0, stepOnePairs: 0, validForPlan: false)
            }

            var validPairs = 0
            var goodPoints = 0.0
            var lastNum: Int? = nil
            var lastTitle: String? = nil
            var activeVolumeKey: String? = nil
            var crossedDifferentVolume = false
            for hit in hits {
                if hit.isVolume {
                    let volKey = normalizedVolumeKey(hit.title)
                    if lastNum != nil && volKey != activeVolumeKey {
                        crossedDifferentVolume = true
                    }
                    activeVolumeKey = volKey
                    continue
                }
                if let volKey = hit.precedingVolumeName {
                    if lastNum != nil && volKey != activeVolumeKey {
                        crossedDifferentVolume = true
                    }
                    activeVolumeKey = volKey
                }
                guard let n = hit.number else { continue }
                if let prev = lastNum {
                    let isNewVolumeReset = crossedDifferentVolume && n <= 2 && n < prev
                    crossedDifferentVolume = false
                    if !isNewVolumeReset {
                        validPairs += 1
                        let diff = n - prev
                        if diff == 1 {
                            goodPoints += 1.0
                            stepOnePairs += 1
                        } else if diff >= 2 && diff <= 5 {
                            goodPoints += 0.75
                        } else if prev == n && (hit.secondaryNumber != nil || (lastTitle != nil && lastTitle != hit.title)) {
                            goodPoints += 0.7
                        }
                    }
                } else {
                    crossedDifferentVolume = false
                }
                lastNum = n
                lastTitle = hit.title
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
        if totalLength > 0, let firstLoc = hits.first?.effectiveStartLocation {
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
        if !scoredHits.isEmpty {
            let cleanStartCount = scoredHits.filter { $0.prevEndsSentence || $0.hasBlankBefore || $0.effectiveStartLocation == 0 }.count
            let cleanStartRatio = Double(cleanStartCount) / Double(scoredHits.count)
            layoutScore += cleanStartRatio * 6.0

            var indentCounts: [LeadingIndentKind: Int] = [:]
            for h in scoredHits {
                indentCounts[h.indentKind, default: 0] += 1
            }
            let maxIndent = indentCounts.values.max() ?? 0
            let indentConsistency = Double(maxIndent) / Double(scoredHits.count)
            layoutScore += indentConsistency * 4.0
        }

        // E. 锚点特异性先验 (0...10)
        let priorScore = min(10.0, max(0.0, prior))

        // F. 标题多样性与长度健康度 (0...5)
        var diversityScore = 0.0
        let mainTitles = scoredHits.filter { !$0.isSpecial }.map(\.title)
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
        if let first = hits.first, first.effectiveStartLocation > 80 {
            result.append(SmartChapterItem(
                title: "前言",
                range: NSRange(location: 0, length: first.effectiveStartLocation),
                isVolume: false,
                isSpecial: true
            ))
        }
        for i in 0..<hits.count {
            let start = hits[i].effectiveStartLocation
            let end = (i + 1 < hits.count) ? hits[i + 1].effectiveStartLocation : totalLength
            result.append(SmartChapterItem(
                title: hits[i].title,
                range: NSRange(location: start, length: max(0, end - start)),
                isVolume: hits[i].isVolume,
                isSpecial: hits[i].isSpecial
            ))
        }
        return result
    }

    // MARK: - Shared Helpers

    static func computePrior(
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

    static func buildDisplayName(from obsList: [PivotObservation], isMixedNumberSystem: Bool) -> String {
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

    static func makeHit(from obs: PivotObservation, candidate: CandidateLine) -> LineHit {
        LineHit(
            title: candidate.title,
            location: candidate.location,
            // 复合编号 1-01、1-02 按后一段递增，前一段标记卷次。
            number: obs.parsedNumber.secondaryValue ?? obs.parsedNumber.value,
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
            endsWithPeriod: candidate.endsWithPeriod,
            precedingVolumeName: obs.parsedNumber.kind == .compound ? String(obs.parsedNumber.value) : nil
        )
    }

    static func fnv1aHex(_ input: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }
}
