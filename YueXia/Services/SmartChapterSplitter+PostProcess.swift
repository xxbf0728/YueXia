import Foundation

extension SmartChapterSplitter {

    // MARK: - Word-Count Fallback Splitting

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

    // MARK: - Line Filtering & Cleanup

    static func cleanLine(_ s: String) -> String {
        s.trimmingCharacters(in: lineTrimSet)
    }

    static func isLikelyBodyLine(_ s: String) -> Bool {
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

    static func cleanHits(_ hits: [LineHit], totalLength: Int) -> [LineHit] {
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
            // 英文叙述中的 I 紧接另一行罗马序号标题时，不能覆盖首章或重启编号。
            if let previous = deduped.last,
               previous.parsedNumber?.kind == .romanASCII,
               hit.parsedNumber?.kind == .romanASCII, hit.parsedNumber?.raw == "I",
               hit.leftPrefix.isEmpty, hit.rightUnit.isEmpty, hit.sepKind == .whitespace,
               !hit.hasBlankBefore, !hit.prevEndsSentence,
               hit.location - previous.location < 60 {
                continue
            }
            if let prev = deduped.last, !prev.isVolume, !hit.isVolume,
               hit.location - prev.location < 60,
               (prev.number != nil && prev.number == hit.number && prev.precedingVolumeName == hit.precedingVolumeName) ||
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

    static func normalizedVolumeKey(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: lineTrimSet)
        let components = trimmed.components(separatedBy: lineTrimSet).filter { !$0.isEmpty }
        return components.joined(separator: " ").lowercased()
    }

    private static func netBodyCharCount(
        afterHeadingAt headingLocation: Int,
        until nextLocation: Int,
        in nsText: NSString,
        limit: Int = 80
    ) -> Int {
        let totalLen = nsText.length
        guard headingLocation >= 0, headingLocation < totalLen else { return 0 }
        let safeNext = min(max(headingLocation, nextLocation), totalLen)
        let headingLineRange = nsText.lineRange(for: NSRange(location: headingLocation, length: 0))
        let bodyStart = NSMaxRange(headingLineRange)
        guard bodyStart < safeNext else { return 0 }

        let bodySlice = nsText.substring(with: NSRange(location: bodyStart, length: safeNext - bodyStart))
        var count = 0
        for scalar in bodySlice.unicodeScalars where !lineTrimSet.contains(scalar) {
            count += 1
            if count >= limit {
                return count
            }
        }
        return count
    }

    static func cleanVolumeHits(_ hits: [LineHit], nsText: NSString, totalLength: Int) -> [LineHit] {
        guard !hits.isEmpty else { return hits }
        var result: [LineHit] = []
        result.reserveCapacity(hits.count)

        var pendingStartLocation: Int? = nil
        var pendingVolumeKey: String? = nil

        for i in 0..<hits.count {
            let hit = hits[i]
            if hit.isVolume {
                let nextLoc = (i + 1 < hits.count) ? hits[i + 1].effectiveStartLocation : totalLength
                let bodyChars = netBodyCharCount(
                    afterHeadingAt: hit.location,
                    until: nextLoc,
                    in: nsText,
                    limit: 80
                )
                let hasFollowingNonVolume = hits[(i + 1)...].contains { !$0.isVolume }
                if bodyChars < 80 && hasFollowingNonVolume {
                    if pendingStartLocation == nil {
                        pendingStartLocation = hit.effectiveStartLocation
                    }
                    pendingVolumeKey = normalizedVolumeKey(hit.title)
                    continue
                }

                // Retain volume hit (either has >= 80 net body chars or no following chapter)
                var retained = hit
                if let start = pendingStartLocation {
                    retained.absorbedStartLocation = start
                    pendingStartLocation = nil
                }
                pendingVolumeKey = nil
                result.append(retained)
            } else {
                var chapter = hit
                if let start = pendingStartLocation {
                    chapter.absorbedStartLocation = start
                    pendingStartLocation = nil
                }
                if let volKey = pendingVolumeKey {
                    chapter.precedingVolumeName = volKey
                    pendingVolumeKey = nil
                }
                result.append(chapter)
            }
        }
        return result
    }

    static func pruneOutliers(_ hits: [LineHit], totalLength: Int) -> [LineHit] {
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

                    // 卷节点紧邻重置不误杀（仅跨不同卷名或存在保留卷节点时放行）
                    let hasRetainedVolumeBetween = (iPrev..<iCur).contains { current[$0].isVolume }
                    let hasDifferentAbsorbedVolume = current[iCur].precedingVolumeName != nil
                        && current[iCur].precedingVolumeName != current[iPrev].precedingVolumeName
                    if hasRetainedVolumeBetween || hasDifferentAbsorbedVolume { continue }

                    guard let nPrev = current[iPrev].number,
                          let nCur = current[iCur].number,
                          let nNext = current[iNext].number else { continue }

                    // 如果 cur <= 2 且紧跟它的下一个是 cur + 1（合法新卷重置），保留
                    if nCur <= 2 && nNext == nCur + 1 {
                        continue
                    }

                    let bridgeDiff = nNext - nPrev
                    if bridgeDiff >= 1 && bridgeDiff <= 3 {
                        if !(nCur >= nPrev && nCur <= nNext) {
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

    static func rescueMissingGaps(cleaned: [LineHit], softPool: [LineHit]) -> [LineHit] {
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

    // MARK: - Stage 3: Minimal Regex Synthesis & Self-Verification

    static func synthesizeRegex(from mainHits: [LineHit]) -> String? {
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

    static func synthesizeDecorativeRegex(leading: String, trailing: String, items: [String]) -> String {
        let leadPat = leading.isEmpty ? "" : escapeLiteralGeneralizingWhitespace(leading) + #"[ \t\u3000]*"#
        let trailPat = trailing.isEmpty ? "" : #"[ \t\u3000]*"# + escapeLiteralGeneralizingWhitespace(trailing)
        let maxLen = max(12, min(35, (items.map(\.count).max() ?? 20)))
        return #"^[ \t\u3000]*"# + leadPat + "[^\\r\\n。，；、,;]{1,\(maxLen)}" + trailPat + #"[ \t\u3000]*$"#
    }

    static func verifyAndRefineRegex(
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

    static func deduplicatePlans(_ sortedPlans: [SmartChapterPlan]) -> [SmartChapterPlan] {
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

    // MARK: - Regex Escaping Helpers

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

}
