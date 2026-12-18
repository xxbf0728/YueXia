import Foundation

struct SmartChapterItem: Codable, Hashable, Sendable {
    let title: String
    let range: NSRange       // 基于 NSString (UTF-16) 的偏移与长度，不修改原文
    let isVolume: Bool       // 卷/篇级节点
    let isSpecial: Bool      // 序章/楔子/番外/后记
}

struct SmartChapterPlan: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let score: Double        // 0...100
    let chapters: [SmartChapterItem]
    let medianWordCount: Int
    var previewTitles: [String] { Array(chapters.prefix(5).map(\.title)) }
}

final class SmartChapterSplitter {

    private struct Rule {
        let id: String
        let name: String
        let prior: Double
        let regex: NSRegularExpression
        let numberGroup: Int
    }

    private struct LineHit {
        let title: String
        let location: Int
        let number: Int?
        let isVolume: Bool
        let isSpecial: Bool
    }

    // 阿拉伯 + 全角 + 简体(含两) + 繁体/财务大写
    private static let numChars = #"[0-9０-９〇零一二两兩三四五六七八九十百千万壹贰貳叁參肆伍陆陸柒捌玖拾佰仟萬]+"#

    private static let mainRules: [Rule] = {
        let specs: [(String, String, Double, String, Int)] = [
            ("zh_std",      "标准中文章节（第X章）", 10,  #"^第\s*(\#(numChars))\s*[章回节節集幕话話折](?:[\s:：、.\-—–].*)?$"#, 1),
            ("zh_vol_chap", "卷章同行格式",         9.5, #"^(?:第\s*\#(numChars)\s*[卷篇部]|卷\s*\#(numChars))\s+.*第\s*(\#(numChars))\s*[章回节節集幕话話].*$"#, 1),
            ("en_chap",     "英文章节（Chapter X）", 9,   #"^(?i)(?:chapter|chap\.?|ch\.?|episode|ep\.?)\s+([0-9]+|[ivxlcdm]+)(?:[\s:：.\-—–].*)?$"#, 1),
            ("zh_no_di",    "无“第”字章节（X章）",  8,   #"^(\#(numChars))\s*[章回节節集幕话話](?:[\s:：、.\-—–].*)?$"#, 1),
            ("bracket",     "括号编号（【001】）",   7,   #"^[【\[（(〔]\s*(\#(numChars))\s*[】\]）)〕](?:[\s:：、.\-—–].*)?$"#, 1),
            ("num_sep",     "数字分隔符（001. 标题）", 5,  #"^(\#(numChars))\s*[.、:：\-—–]\s*\S.*$"#, 1),
            ("pure_num",    "独立纯数字行",          3,   #"^(\#(numChars))$"#, 1),
        ]
        return specs.compactMap { id, name, prior, pattern, group in
            guard let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
            return Rule(id: id, name: name, prior: prior, regex: rx, numberGroup: group)
        }
    }()

    private static let volumeRegex = try? NSRegularExpression(
        pattern: #"^(?:第\s*\#(numChars)\s*[卷篇部辑輯]|卷\s*\#(numChars)|(?i)(?:volume|book|part)\s+[0-9ivxlcdm]+)(?:[\s:：、.\-—–].*)?$"#
    )

    private static let specialRegex = try? NSRegularExpression(
        pattern: #"^(?:楔子|序章|序言|序幕|引子|前言|终章|終章|尾声|尾聲|后记|後記|完本感言|番外|特典|后日谈|(?i)(?:prologue|epilogue|interlude|afterword|extra))(?:[\s:：、.\-—–0-9一二三四五六七八九十].*)?$"#
    )

    private static let endNoiseRegex = try? NSRegularExpression(
        pattern: #"^(?:正文完|全书完|全書完|本章完|（完）|\(完\))$"#
    )

    private static let bodyFollowSet: Set<Character> = [
        "的", "了", "里", "中", "就", "是", "都", "才", "也",
        "万", "萬", "亿", "億", "年", "月", "日", "分", "秒", "次", "名", "个", "個", "步"
    ]
    private static let badEndings: Set<Character> = ["。", "，", "；", "、", ",", ";"]

    /// 自动分析全文，返回按置信度排序的 Top 3 候选方案（含无匹配时的段落对齐按字数兜底）
    static func detect(text: String, fallbackChunkSize: Int = 5000) -> [SmartChapterPlan] {
        let nsText = text as NSString
        let totalLen = nsText.length
        guard totalLen > 0 else { return [] }

        var hitsByRule: [String: [LineHit]] = [:]
        var specialHits: [LineHit] = []
        var volumeHits: [LineHit] = []

        var offset = 0
        while offset < totalLen {
            let lineRange = nsText.lineRange(for: NSRange(location: offset, length: 0))
            offset = NSMaxRange(lineRange)

            if lineRange.length > 120 { continue }

            let trimmed = cleanLine(nsText.substring(with: lineRange))
            guard !trimmed.isEmpty, trimmed.count <= 45, !isLikelyBodyLine(trimmed) else { continue }

            let tNS = trimmed as NSString
            let fullRange = NSRange(location: 0, length: tNS.length)

            if endNoiseRegex?.firstMatch(in: trimmed, range: fullRange) != nil { continue }

            if volumeRegex?.firstMatch(in: trimmed, range: fullRange) != nil {
                volumeHits.append(LineHit(title: trimmed, location: lineRange.location, number: nil, isVolume: true, isSpecial: false))
                continue
            }

            if specialRegex?.firstMatch(in: trimmed, range: fullRange) != nil {
                specialHits.append(LineHit(title: trimmed, location: lineRange.location, number: nil, isVolume: false, isSpecial: true))
                continue
            }

            for rule in mainRules {
                guard let m = rule.regex.firstMatch(in: trimmed, range: fullRange) else { continue }
                let numRange = m.range(at: rule.numberGroup)
                guard numRange.location != NSNotFound else { continue }
                if isBodyFollowWord(trimmed: trimmed, matchEnd: NSMaxRange(numRange), ruleId: rule.id) {
                    continue
                }
                let parsedNum = parseNumber(tNS.substring(with: numRange))
                hitsByRule[rule.id, default: []].append(
                    LineHit(title: trimmed, location: lineRange.location, number: parsedNum, isVolume: false, isSpecial: false)
                )
            }
        }

        var plans: [SmartChapterPlan] = []
        for rule in mainRules {
            guard let mainHits = hitsByRule[rule.id], mainHits.count >= 2 else { continue }

            let merged = (mainHits + volumeHits + specialHits).sorted { $0.location < $1.location }
            let cleaned = cleanHits(merged, totalLength: totalLen)
            guard cleaned.count >= 2 else { continue }

            let (score, medianLen) = scoreSequence(cleaned, totalLength: totalLen, prior: rule.prior)
            if score >= 35 {
                let items = buildChapters(from: cleaned, totalLength: totalLen)
                plans.append(SmartChapterPlan(id: rule.id, name: rule.name, score: score, chapters: items, medianWordCount: medianLen))
            }
        }

        plans.sort { $0.score > $1.score }
        var topPlans = Array(plans.prefix(3))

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
        return SmartChapterPlan(id: "word_count", name: "按字数智能分段（约 \(safeTarget) 字）", score: 30, chapters: chapters, medianWordCount: safeTarget)
    }

    // MARK: - 内部过滤与评分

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

    private static func cleanLine(_ s: String) -> String {
        s.trimmingCharacters(in: lineTrimSet)
    }

    private static func isLikelyBodyLine(_ s: String) -> Bool {
        guard let first = s.first, let last = s.last else { return true }
        if badEndings.contains(last) { return true }
        if (first == "“" && !s.contains("”")) ||
           (first == "「" && !s.contains("」")) ||
           (first == "\"" && s.filter({ $0 == "\"" }).count == 1) {
            return true
        }
        return false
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

    private static func cleanHits(_ hits: [LineHit], totalLength: Int) -> [LineHit] {
        guard hits.count > 1 else { return hits }
        var list = hits

        // A. 跳过文首目录页（前 8% 区间内连续 >= 5 个间距 < 40 字的空标题）
        let tocBoundary = Int(Double(totalLength) * 0.08)
        var tocEndIndex = 0
        var denseCount = 0
        for i in 0..<(list.count - 1) {
            if list[i].location > tocBoundary { break }
            if list[i + 1].location - list[i].location < 40 {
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

        // B. 合并爬虫重复标题（间距 < 30 字且非卷节点）
        var deduped: [LineHit] = []
        for hit in list {
            if let prev = deduped.last, !prev.isVolume, !hit.isVolume,
               hit.location - prev.location < 30,
               (prev.number != nil && prev.number == hit.number) || prev.title == hit.title {
                if hit.title.count > prev.title.count {
                    deduped[deduped.count - 1] = hit
                }
                continue
            }
            deduped.append(hit)
        }
        return deduped
    }

    private static func scoreSequence(_ hits: [LineHit], totalLength: Int, prior: Double) -> (Double, Int) {
        var lengths: [Int] = []
        for i in 0..<hits.count {
            let nextLoc = (i + 1 < hits.count) ? hits[i + 1].location : totalLength
            if !hits[i].isVolume {
                lengths.append(nextLoc - hits[i].location)
            }
        }
        guard !lengths.isEmpty else { return (0, 0) }
        let sortedLen = lengths.sorted()
        let median = sortedLen[sortedLen.count / 2]
        let tinyRatio = Double(lengths.filter { $0 < 100 }.count) / Double(lengths.count)

        var lenScore = 0.0
        if (400...25000).contains(median) { lenScore += 30 }
        else if (150...40000).contains(median) { lenScore += 15 }
        lenScore += max(0, 20.0 * (1.0 - tinyRatio * 2.5))

        var validPairs = 0
        var goodPairs = 0
        var lastNum: Int? = nil
        for hit in hits {
            if hit.isVolume { lastNum = nil; continue }
            guard let n = hit.number else { continue }
            if let prev = lastNum {
                validPairs += 1
                let diff = n - prev
                if diff >= 1 && diff <= 5 { goodPairs += 1 }
            }
            lastNum = n
        }
        let seqScore = validPairs > 0 ? (Double(goodPairs) / Double(validPairs)) * 40.0 : 15.0

        return (min(100, lenScore + seqScore + prior), median)
    }

    private static func buildChapters(from hits: [LineHit], totalLength: Int) -> [SmartChapterItem] {
        var result: [SmartChapterItem] = []
        if let first = hits.first, first.location > 80 {
            result.append(SmartChapterItem(title: "前言", range: NSRange(location: 0, length: first.location), isVolume: false, isSpecial: true))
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
