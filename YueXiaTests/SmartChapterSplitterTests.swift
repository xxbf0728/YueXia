import Foundation
import XCTest
@testable import YueXia

final class SmartChapterSplitterTests: XCTestCase {

    private func makeBody(length: Int = 520) -> String {
        let unit = "夜色渐沉，风穿过长街，灯火在石板路上摇曳。少年停下脚步，抬头望向远方山峦，心中盘算着接下来的行程。\n"
        var result = ""
        while result.count < length {
            result += unit
        }
        return result
    }

    func testChineseNumbersWithVariants() throws {
        let body = makeBody()

        // 1. 繁体财务大写 + "两"
        let basicVariants = [
            "第壹章 初入江湖\n\(body)",
            "第两章 风起云涌\n\(body)",
            "第三章 剑出鞘\n\(body)",
            "第肆章 归途\n\(body)"
        ].joined(separator: "\n")

        let basicPlans = SmartChapterSplitter.detect(text: basicVariants)
        let basicBest = try XCTUnwrap(basicPlans.first)
        XCTAssertEqual(basicBest.id, "zh_std")
        XCTAssertEqual(basicBest.chapters.count, 4)
        XCTAssertGreaterThanOrEqual(basicBest.score, 95)

        // 2. 略称 "一百二" (=120) 连续衔接 119 -> 120 -> 121
        let hundredTwenty = [
            "第一百一十九章 暗流\n\(body)",
            "第一百二章 破局\n\(body)",
            "第一百二十一章 余波\n\(body)"
        ].joined(separator: "\n")

        let hundredPlans = SmartChapterSplitter.detect(text: hundredTwenty)
        let hundredBest = try XCTUnwrap(hundredPlans.first)
        XCTAssertEqual(hundredBest.id, "zh_std")
        XCTAssertEqual(hundredBest.chapters.count, 3)
        XCTAssertGreaterThanOrEqual(hundredBest.score, 95)

        // 3. 逐位零读法 "二〇〇" / "二〇一" / "二〇二"
        let digitZero = [
            "第二〇〇章 序幕\n\(body)",
            "第二〇一章 转折\n\(body)",
            "第二〇二章 终局\n\(body)"
        ].joined(separator: "\n")

        let zeroPlans = SmartChapterSplitter.detect(text: digitZero)
        let zeroBest = try XCTUnwrap(zeroPlans.first)
        XCTAssertEqual(zeroBest.id, "zh_std")
        XCTAssertEqual(zeroBest.chapters.count, 3)
        XCTAssertGreaterThanOrEqual(zeroBest.score, 95)
    }

    func testBodyDialogueAndPunctuationFiltering() throws {
        let body = makeBody()
        let noiseLines = [
            "“第一章 假标题",
            "「第二章 假标题",
            "\"第三章 假标题",
            "第一章 结束。",
            "第二章 未完，",
            "第一章的内容很精彩",
            "第二章里藏着秘密"
        ].joined(separator: "\n")

        let text = """
        第1章 启程
        \(noiseLines)
        \(body)
        第2章 迷雾
        \(noiseLines)
        \(body)
        第3章 破晓
        \(body)
        """

        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.id, "zh_std")
        XCTAssertEqual(best.chapters.map(\.title), ["第1章 启程", "第2章 迷雾", "第3章 破晓"])
    }

    func testSkipLeadingTableOfContents() throws {
        let body = makeBody(length: 650)
        let toc = (1...6).map { "第\($0)章" }.joined(separator: "\n")
        let intro = String(repeating: "这是一段超过八十字的书籍简介与出版说明，用于测试文首目录页跳过逻辑是否能够准确跳过前面密集排列的空目录标题并正确识别真正正文第一章。", count: 2)
        let chaptersText = (1...6).map { "第\($0)章 真正正文\n\(body)" }.joined(separator: "\n")

        let text = "\(toc)\n\(intro)\n\(chaptersText)"
        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)

        XCTAssertEqual(best.id, "zh_std")
        let mainChapters = best.chapters.filter { !$0.isSpecial }
        XCTAssertEqual(mainChapters.count, 6)
        XCTAssertEqual(mainChapters.first?.title, "第1章 真正正文")
    }

    func testDeduplicateRepeatedTitles() throws {
        let body = makeBody()
        let text = """
        第1章
        第1章 真正的标题
        \(body)
        第2章 重复标题
        第2章 重复标题
        \(body)
        第3章 正常标题
        \(body)
        """

        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.id, "zh_std")
        XCTAssertEqual(
            best.chapters.map(\.title),
            ["第1章 真正的标题", "第2章 重复标题", "第3章 正常标题"]
        )
    }

    func testMultiVolumeChapterNumberReset() throws {
        let body = makeBody()
        let text = """
        第一卷 少年篇
        第一章 初见
        \(body)
        第二章 离别
        \(body)
        第二卷 江湖篇
        第一章 重逢
        \(body)
        第二章 决战
        \(body)
        """

        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.id, "zh_std")
        XCTAssertEqual(best.chapters.filter(\.isVolume).count, 0)
        XCTAssertEqual(
            best.chapters.map(\.title),
            ["第一章 初见", "第二章 离别", "第一章 重逢", "第二章 决战"]
        )
        XCTAssertGreaterThanOrEqual(best.score, 95)

        let nsText = text as NSString
        let firstSlice = nsText.substring(with: best.chapters[0].range)
        let secondSlice = nsText.substring(with: best.chapters[1].range)
        let thirdSlice = nsText.substring(with: best.chapters[2].range)
        XCTAssertTrue(firstSlice.hasPrefix("第一卷 少年篇"))
        XCTAssertFalse(secondSlice.contains("第二卷 江湖篇"))
        XCTAssertTrue(thirdSlice.hasPrefix("第二卷 江湖篇"))
    }

    func testVolumeWithPrefaceBodyRetained() throws {
        let body = makeBody()
        let volPreface = makeBody(length: 120)
        let text = """
        第一卷 少年篇
        \(volPreface)
        第一章 初见
        \(body)
        第二章 离别
        \(body)
        第二卷 江湖篇
        \(volPreface)
        第一章 重逢
        \(body)
        第二章 决战
        \(body)
        """

        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.id, "zh_std")
        XCTAssertEqual(best.chapters.filter(\.isVolume).count, 2)
        XCTAssertEqual(best.chapters.filter { !$0.isVolume }.count, 4)
        XCTAssertGreaterThanOrEqual(best.score, 95)
    }

    func testRepeatedVolumeHeaderBeforeEveryChapter() throws {
        let body = makeBody()
        let text = """
        第一卷 少年篇
        第一章 初见
        \(body)
        第一卷 少年篇
        第二章 离别
        \(body)
        第一卷 少年篇
        第三章 重逢
        \(body)
        第一卷 少年篇
        第四章 决战
        \(body)
        """

        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.id, "zh_std")
        XCTAssertEqual(best.chapters.filter(\.isVolume).count, 0)
        XCTAssertEqual(
            best.chapters.map(\.title),
            ["第一章 初见", "第二章 离别", "第三章 重逢", "第四章 决战"]
        )
        XCTAssertGreaterThanOrEqual(best.score, 95)

        let nsText = text as NSString
        var cursor = 0
        for chapter in best.chapters {
            XCTAssertEqual(chapter.range.location, cursor)
            cursor = NSMaxRange(chapter.range)
            let slice = nsText.substring(with: chapter.range)
            XCTAssertTrue(slice.hasPrefix("第一卷 少年篇"))
            XCTAssertEqual(slice.components(separatedBy: "第一卷 少年篇").count - 1, 1)
        }
        XCTAssertEqual(cursor, nsText.length)
    }

    func testEnglishAndRomanNumeralChapters() throws {
        let body = makeBody()
        let romanText = """
        Prologue
        \(body)
        Chapter I: Dawn
        \(body)
        Chapter II: Noon
        \(body)
        Chapter III: Dusk
        \(body)
        Chapter IV: Night
        \(body)
        Epilogue
        \(body)
        """

        let romanPlans = SmartChapterSplitter.detect(text: romanText)
        let romanBest = try XCTUnwrap(romanPlans.first)
        XCTAssertEqual(romanBest.id, "en_chap")
        XCTAssertEqual(romanBest.chapters.count, 6)
        XCTAssertTrue(romanBest.chapters.first?.isSpecial == true)
        XCTAssertTrue(romanBest.chapters.last?.isSpecial == true)
        XCTAssertGreaterThanOrEqual(romanBest.score, 95)

        let arabicText = """
        Chapter 1 Beginning
        \(body)
        Chapter 2 Journey
        \(body)
        Chapter 3 Ending
        \(body)
        """

        let arabicPlans = SmartChapterSplitter.detect(text: arabicText)
        let arabicBest = try XCTUnwrap(arabicPlans.first)
        XCTAssertEqual(arabicBest.id, "en_chap")
        XCTAssertEqual(arabicBest.chapters.count, 3)
        XCTAssertGreaterThanOrEqual(arabicBest.score, 95)
    }

    func testWordCountParagraphAlignedFallback() throws {
        let paragraph = "这是一段没有章节标题的纯文本内容，用来验证当全文无法识别出明确章节结构时，按字数分段是否能够按段落换行对齐且无遗漏。\n"
        var plainText = ""
        for _ in 0..<180 {
            plainText += paragraph
        }

        let plans = SmartChapterSplitter.detect(text: plainText, fallbackChunkSize: 3000)
        XCTAssertEqual(plans.count, 1)
        let fallback = try XCTUnwrap(plans.first)
        XCTAssertEqual(fallback.id, "word_count")
        XCTAssertGreaterThanOrEqual(fallback.chapters.count, 3)

        let nsText = plainText as NSString
        let direct = SmartChapterSplitter.splitByWordCount(nsText: nsText, targetSize: 3000)
        XCTAssertEqual(direct.chapters, fallback.chapters)

        var expectedLocation = 0
        for (idx, item) in direct.chapters.enumerated() {
            XCTAssertEqual(item.range.location, expectedLocation)
            expectedLocation = NSMaxRange(item.range)
            if idx < direct.chapters.count - 1 {
                let segment = nsText.substring(with: item.range)
                XCTAssertTrue(segment.hasSuffix("\n"))
            }
        }
        XCTAssertEqual(expectedLocation, nsText.length)
    }

    func testTxtEncodingDecodeOrder() throws {
        let service = TxtParserService.shared
        let sample = "第一章 初见\n窗外细雨绵绵，屋内茶香袅袅。"

        // UTF-8
        let utf8Data = try XCTUnwrap(sample.data(using: .utf8))
        let utf8Decoded = service.decodeText(from: utf8Data)
        XCTAssertEqual(utf8Decoded.encodingRaw, String.Encoding.utf8.rawValue)
        XCTAssertEqual(utf8Decoded.text, sample)

        // GB18030
        let gbEncoding = String.Encoding(rawValue: TxtEncodingOption.gb18030Raw)
        let gbData = try XCTUnwrap(sample.data(using: gbEncoding))
        let gbDecoded = service.decodeText(from: gbData)
        XCTAssertEqual(gbDecoded.encodingRaw, TxtEncodingOption.gb18030Raw)
        XCTAssertEqual(gbDecoded.text, sample)

        // UTF-16 LE with BOM
        let utf16LEPayload = try XCTUnwrap(sample.data(using: .utf16LittleEndian))
        var utf16LEWithBOM = Data([0xFF, 0xFE])
        utf16LEWithBOM.append(utf16LEPayload)
        let utf16LEDecoded = service.decodeText(from: utf16LEWithBOM)
        XCTAssertEqual(utf16LEDecoded.encodingRaw, String.Encoding.utf16LittleEndian.rawValue)
        XCTAssertEqual(utf16LEDecoded.text, sample)

        // UTF-16 BE with BOM
        let utf16BEPayload = try XCTUnwrap(sample.data(using: .utf16BigEndian))
        var utf16BEWithBOM = Data([0xFE, 0xFF])
        utf16BEWithBOM.append(utf16BEPayload)
        let utf16BEDecoded = service.decodeText(from: utf16BEWithBOM)
        XCTAssertEqual(utf16BEDecoded.encodingRaw, String.Encoding.utf16BigEndian.rawValue)
        XCTAssertEqual(utf16BEDecoded.text, sample)

        // BOM-less UTF-16 LE (mixed ASCII + CJK)
        let mixedSample = "Chapter 1\n第一章 正文内容\nEnd of chapter."
        let bomlessLEData = try XCTUnwrap(mixedSample.data(using: .utf16LittleEndian))
        let bomlessLEDecoded = service.decodeText(from: bomlessLEData)
        XCTAssertEqual(bomlessLEDecoded.encodingRaw, String.Encoding.utf16LittleEndian.rawValue)
        XCTAssertEqual(bomlessLEDecoded.text, mixedSample)

        // Big5 (with explicit encoding selection)
        let tradSample = "第一卷 繁體測試\n這是繁體中文小說內容。"
        let big5Encoding = String.Encoding(rawValue: TxtEncodingOption.big5Raw)
        let big5Data = try XCTUnwrap(tradSample.data(using: big5Encoding))
        let big5Decoded = service.decodeText(from: big5Data, preferredEncodingRaw: TxtEncodingOption.big5Raw)
        XCTAssertEqual(big5Decoded.encodingRaw, TxtEncodingOption.big5Raw)
        XCTAssertEqual(big5Decoded.text, tradSample)
    }

    // MARK: - Leading-Zero & Non-Leading-Zero Arabic Formats

    func testLeadingZeroArabicWithAndWithoutSpace() throws {
        let body = makeBody()

        // 1. 01 标题 ... 12 标题 (含正文时间噪声 01:30 与单数字噪声 2 小时后)
        let titlesWS = [
            "01 初遇", "02 重逢", "03 暗涌", "04 迷雾", "05 试探",
            "06 破局", "07 余波", "08 归途", "09 破晓", "10 远行", "11 终战", "12 尾声"
        ]
        let textWS = titlesWS.map { title in
            "\(title)\n01:30\n2 小时后\n\(body)"
        }.joined(separator: "\n")

        let plansWS = SmartChapterSplitter.detect(text: textWS)
        let bestWS = try XCTUnwrap(plansWS.first)
        XCTAssertEqual(bestWS.chapters.map(\.title), titlesWS)
        let patternWS = try XCTUnwrap(bestWS.inferredPattern)
        XCTAssertTrue(patternWS.contains(#"\d{2,}"#))
        let roundTripWS = TxtParserService.shared.segmentByCustomRegex(in: textWS, pattern: patternWS)
        XCTAssertFalse(roundTripWS.usedFallback)
        XCTAssertEqual(roundTripWS.chapters.map(\.title), titlesWS)

        // 2. 01初遇 ... 10归途 (无空格直连文字)
        let titlesDirect = [
            "01初遇", "02重逢", "03暗涌", "04迷雾", "05试探",
            "06破局", "07余波", "08归途", "09破晓", "10终局"
        ]
        let textDirect = titlesDirect.map { title in
            "\(title)\n01:30\n2 个小时\n1天\n\(body)"
        }.joined(separator: "\n")

        let plansDirect = SmartChapterSplitter.detect(text: textDirect)
        let bestDirect = try XCTUnwrap(plansDirect.first)
        XCTAssertEqual(bestDirect.chapters.map(\.title), titlesDirect)
        let patternDirect = try XCTUnwrap(bestDirect.inferredPattern)
        let roundTripDirect = TxtParserService.shared.segmentByCustomRegex(in: textDirect, pattern: patternDirect)
        XCTAssertFalse(roundTripDirect.usedFallback)
        XCTAssertEqual(roundTripDirect.chapters.map(\.title), titlesDirect)

        // 3. 三位前导零 + 标点（001.初遇 / 002、重逢）
        let titles3 = ["001.初遇", "002.重逢", "003.归途", "004.破晓"]
        let text3 = titles3.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let best3 = try XCTUnwrap(SmartChapterSplitter.detect(text: text3).first)
        XCTAssertEqual(best3.chapters.map(\.title), titles3)
        let pat3 = try XCTUnwrap(best3.inferredPattern)
        XCTAssertTrue(pat3.contains(#"\d{3,}"#))
    }

    func testNonLeadingZeroArabicWithAndWithoutSpace() throws {
        let body = makeBody()

        // 1. 1 标题 ... 10 标题
        let titlesWS = (1...10).map { "\($0) 风起云涌第\($0)幕" }
        let textWS = titlesWS.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let bestWS = try XCTUnwrap(SmartChapterSplitter.detect(text: textWS).first)
        XCTAssertEqual(bestWS.chapters.map(\.title), titlesWS)
        let patWS = try XCTUnwrap(bestWS.inferredPattern)
        let roundTripWS = TxtParserService.shared.segmentByCustomRegex(in: textWS, pattern: patWS)
        XCTAssertEqual(roundTripWS.chapters.map(\.title), titlesWS)

        // 2. 1初遇 ... 10终局 (无空格直连 + 数量词噪声过滤)
        let titlesDirect = [
            "1初遇", "2重逢", "3暗涌", "4迷雾", "5试探",
            "6破局", "7余波", "8归途", "9破晓", "10终局"
        ]
        let textDirect = titlesDirect.map { title in
            "\(title)\n3天后\n100万\n2个人\n\(body)"
        }.joined(separator: "\n")

        let bestDirect = try XCTUnwrap(SmartChapterSplitter.detect(text: textDirect).first)
        XCTAssertEqual(bestDirect.chapters.map(\.title), titlesDirect)
        let patDirect = try XCTUnwrap(bestDirect.inferredPattern)
        let roundTripDirect = TxtParserService.shared.segmentByCustomRegex(in: textDirect, pattern: patDirect)
        XCTAssertFalse(roundTripDirect.usedFallback)
        XCTAssertEqual(roundTripDirect.chapters.map(\.title), titlesDirect)

        // 3. 混合前导零与单数（01 初遇, 2 重逢, 03 归途, 4 破晓）
        let mixedTitles = ["01 初遇", "2 重逢", "03 归途", "4 破晓"]
        let mixedText = mixedTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let mixedBest = try XCTUnwrap(SmartChapterSplitter.detect(text: mixedText).first)
        XCTAssertEqual(mixedBest.chapters.map(\.title), mixedTitles)
    }

    // MARK: - Chinese Numerals (With/Without Space & Punctuation)

    func testChineseLeadingNumeralsWithAndWithoutSpace() throws {
        let body = makeBody()

        // 1. 一 初遇 ... 十一 归途
        let titlesWS = ["一 初遇", "二 重逢", "三 暗涌", "四 破局", "十一 归途"]
        let textWS = titlesWS.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let bestWS = try XCTUnwrap(SmartChapterSplitter.detect(text: textWS).first)
        XCTAssertEqual(bestWS.chapters.map(\.title), titlesWS)

        // 2. 一初遇 ... 五终局 (无空格直连 + 高频正文噪声过滤)
        let titlesDirect = ["一初遇", "二重逢", "三归途", "四破晓", "五终局"]
        let textDirect = titlesDirect.map { title in
            "\(title)\n一个人走在街上\n一时之间\n三年前\n\(body)"
        }.joined(separator: "\n")
        let bestDirect = try XCTUnwrap(SmartChapterSplitter.detect(text: textDirect).first)
        XCTAssertEqual(bestDirect.chapters.map(\.title), titlesDirect)
        let patDirect = try XCTUnwrap(bestDirect.inferredPattern)
        let roundTripDirect = TxtParserService.shared.segmentByCustomRegex(in: textDirect, pattern: patDirect)
        XCTAssertFalse(roundTripDirect.usedFallback)
        XCTAssertEqual(roundTripDirect.chapters.map(\.title), titlesDirect)

        // 3. 一、初遇 / 二、重逢
        let titlesPunct = ["一、初遇", "二、重逢", "三、破晓", "四、归途"]
        let textPunct = titlesPunct.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let bestPunct = try XCTUnwrap(SmartChapterSplitter.detect(text: textPunct).first)
        XCTAssertEqual(bestPunct.chapters.map(\.title), titlesPunct)
    }

    // MARK: - Roman Numerals (ASCII & Unicode, With/Without Space)

    func testRomanLeadingNumeralsASCIIAndUnicode() throws {
        let body = makeBody()

        // 1. ASCII Roman + space + English first-person noise
        let asciiWSTitles = ["I Dawn", "II Noon", "III Dusk", "IV Night"]
        let asciiWSText = asciiWSTitles.map { title in
            "\(title)\nI went home\nI am fine\nMix well\n\(body)"
        }.joined(separator: "\n")
        let bestAsciiWS = try XCTUnwrap(SmartChapterSplitter.detect(text: asciiWSText).first)
        XCTAssertEqual(bestAsciiWS.chapters.map(\.title), asciiWSTitles)

        // 2. ASCII Roman without space + CJK + ASCII word noise
        let asciiDirectTitles = ["I初遇", "II重逢", "III归途", "IV破晓"]
        let asciiDirectText = asciiDirectTitles.map { title in
            "\(title)\nIn the dark\nCivil war\nI'm fine\n\(body)"
        }.joined(separator: "\n")
        let bestAsciiDirect = try XCTUnwrap(SmartChapterSplitter.detect(text: asciiDirectText).first)
        XCTAssertEqual(bestAsciiDirect.chapters.map(\.title), asciiDirectTitles)
        let patAsciiDirect = try XCTUnwrap(bestAsciiDirect.inferredPattern)
        let rtAsciiDirect = TxtParserService.shared.segmentByCustomRegex(in: asciiDirectText, pattern: patAsciiDirect)
        XCTAssertFalse(rtAsciiDirect.usedFallback)
        XCTAssertEqual(rtAsciiDirect.chapters.map(\.title), asciiDirectTitles)

        // 3. Unicode Roman with space & without space
        let uniWSTitles = ["Ⅰ 初遇", "Ⅱ 重逢", "Ⅲ 归途", "Ⅳ 破晓"]
        let uniWSText = uniWSTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let bestUniWS = try XCTUnwrap(SmartChapterSplitter.detect(text: uniWSText).first)
        XCTAssertEqual(bestUniWS.chapters.map(\.title), uniWSTitles)

        let uniDirectTitles = ["Ⅰ初遇", "Ⅱ重逢", "Ⅲ归途", "Ⅳ破晓"]
        let uniDirectText = uniDirectTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let bestUniDirect = try XCTUnwrap(SmartChapterSplitter.detect(text: uniDirectText).first)
        XCTAssertEqual(bestUniDirect.chapters.map(\.title), uniDirectTitles)
    }

    // MARK: - Zero-Preset Induction & Bug Fixes

    func testUnconventionalZeroPresetFormatsAndRegexSynthesis() throws {
        let body = makeBody()

        // 1. ☆、事件001：雨夜
        let starTitles = ["☆、事件001：雨夜", "☆、事件002：归途", "☆、事件003：破晓", "☆、事件004：终焉"]
        let starText = starTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let starBest = try XCTUnwrap(SmartChapterSplitter.detect(text: starText).first)
        XCTAssertEqual(starBest.source, .inferred)
        XCTAssertEqual(starBest.chapters.map(\.title), starTitles)
        let starPat = try XCTUnwrap(starBest.inferredPattern)
        XCTAssertEqual(TxtParserService.shared.segmentByCustomRegex(in: starText, pattern: starPat).chapters.map(\.title), starTitles)

        // 2. === Log 01 - Dawn ===
        let logTitles = ["=== Log 01 - Dawn ===", "=== Log 02 - Noon ===", "=== Log 03 - Dusk ===", "=== Log 04 - Night ==="]
        let logText = logTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let logBest = try XCTUnwrap(SmartChapterSplitter.detect(text: logText).first)
        XCTAssertEqual(logBest.chapters.map(\.title), logTitles)
        let logPat = try XCTUnwrap(logBest.inferredPattern)
        XCTAssertEqual(TxtParserService.shared.segmentByCustomRegex(in: logText, pattern: logPat).chapters.map(\.title), logTitles)

        // 3. 【1-01】序幕
        let compTitles = ["【1-01】序幕", "【1-02】暗涌", "【1-03】破晓", "【1-04】终局"]
        let compText = compTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let compBest = try XCTUnwrap(SmartChapterSplitter.detect(text: compText).first)
        XCTAssertEqual(compBest.chapters.map(\.title), compTitles)

        // 4. 第1天 醒来（自动发现后置量词“天”）
        let dayTitles = ["第1天 醒来", "第2天 探索", "第3天 归途", "第4天 破晓"]
        let dayText = dayTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let dayBest = try XCTUnwrap(SmartChapterSplitter.detect(text: dayText).first)
        XCTAssertEqual(dayBest.chapters.map(\.title), dayTitles)
        let dayPat = try XCTUnwrap(dayBest.inferredPattern)
        XCTAssertTrue(dayPat.contains("天"))

        // 5. 无序号装饰标题（—— 初遇 ——）+ 重复分割线噪声
        let decorTitles = ["—— 初遇 ——", "—— 重逢 ——", "—— 破晓 ——", "—— 终局 ——"]
        let decorText = decorTitles.map { "\($0)\n===\n\(body)" }.joined(separator: "\n")
        let decorBest = try XCTUnwrap(SmartChapterSplitter.detect(text: decorText).first)
        XCTAssertEqual(decorBest.chapters.map(\.title), decorTitles)
    }

    func testVolumeAndChapterCountersRestartIndependently() throws {
        let body = makeBody()
        let titles = ["【1-01】开端", "【1-02】出发", "【2-01】相逢", "【2-02】终章"]
        let text = titles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let best = try XCTUnwrap(SmartChapterSplitter.detect(text: text).first)
        XCTAssertEqual(best.chapters.map(\.title), titles)

        let volumes = ["第一卷 少年", "第二卷 江湖", "第三卷 归来"]
        let volumeText = volumes.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let volumePlan = try XCTUnwrap(SmartChapterSplitter.detect(text: volumeText).first)
        XCTAssertEqual(volumePlan.id, "zh_vol_only")
        XCTAssertTrue(volumePlan.chapters.allSatisfy(\.isVolume))
        XCTAssertEqual(volumePlan.chapters.map(\.title), volumes)
    }

    func testDistributedNumberedHeadingsAreNotALocalList() throws {
        let titles = ["1. 力量", "2. 敏捷", "3. 智力"]
        let body = makeBody(length: 6000)
        let text = titles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let best = try XCTUnwrap(SmartChapterSplitter.detect(text: text).first)
        XCTAssertEqual(best.chapters.map(\.title), titles)
    }

    func testBugFixesAndNoiseResilience() throws {
        let body = makeBody()

        // 1. zh_vol_chap 不再被 volumeRegex 截胡
        let volChapTitles = ["第一卷 第一章 初见", "第一卷 第二章 离别", "第二卷 第一章 重逢", "第二卷 第二章 决战"]
        let volChapText = volChapTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let volChapBest = try XCTUnwrap(SmartChapterSplitter.detect(text: volChapText).first)
        XCTAssertEqual(volChapBest.id, "zh_vol_chap")
        XCTAssertEqual(volChapBest.chapters.map(\.title), volChapTitles)

        // 2. zh_std 无空格直连（第一章初入江湖）+ 正文噪声过滤
        let noSpaceZh = ["第一章初入江湖", "第二章风起云涌", "第三章破晓时刻"]
        let noSpaceZhText = noSpaceZh.map { "\($0)\n第一章的内容很精彩\n\(body)" }.joined(separator: "\n")
        let noSpaceZhBest = try XCTUnwrap(SmartChapterSplitter.detect(text: noSpaceZhText).first)
        XCTAssertEqual(noSpaceZhBest.id, "zh_std")
        XCTAssertEqual(noSpaceZhBest.chapters.map(\.title), noSpaceZh)

        // 3. 纯卷/篇书籍晋升为主方案（不再回退按字数分段）
        let pureVolTitles = ["第一卷 少年时代", "第二卷 江湖风云", "第三卷 终焉之路"]
        let pureVolText = pureVolTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let pureVolBest = try XCTUnwrap(SmartChapterSplitter.detect(text: pureVolText).first)
        XCTAssertEqual(pureVolBest.id, "zh_vol_only")
        XCTAssertEqual(pureVolBest.chapters.map(\.title), pureVolTitles)

        // 4. 离群假标题剔除（第14章与第15章中间混入的第1章假标题）
        let outlierText = [
            "第13章 前奏\n\(body)",
            "第14章 正文\n第1章 回忆片段\n\(body)",
            "第15章 高潮\n\(body)",
            "第16章 尾声\n\(body)"
        ].joined(separator: "\n")
        let outlierBest = try XCTUnwrap(SmartChapterSplitter.detect(text: outlierText).first)
        XCTAssertEqual(outlierBest.chapters.map(\.title), ["第13章 前奏", "第14章 正文", "第15章 高潮", "第16章 尾声"])

        // 5. 局部列表（1. 2. 3.）抗干扰：占全文极小局部时不应击败按字数分段或成为高分推荐
        let longBody = makeBody(length: 6000)
        let localListText = longBody + "\n1. 力量\n2. 敏捷\n3. 智力\n" + longBody + "\n" + longBody
        let localPlans = SmartChapterSplitter.detect(text: localListText, fallbackChunkSize: 4000)
        XCTAssertEqual(localPlans.first?.id, "word_count")
    }

    func testSentenceStylePeriodEndedChaptersAndRealWorldNoise() throws {
        let body = makeBody(length: 560)

        // 1. 混合句号结尾与非句号结尾的句子型章节标题（含 ＊ 分隔、括弧短信/论坛评论、叙述对白噪声）
        let mixedTitles = [
            "第一章 盛晚星舔了舔发痛的唇角。",
            "第二章 手老实放着别乱碰我。",
            "第三章 祁政舔了下后槽牙，这小少爷真的很欠。",
            "第四章 祁政将浴室门推开，冷不丁就看到了这幅香艳的画面。",
            "第五章 少年把尾音拖的黏糊糊的，暧昧不清。",
            "第六章 软唇贴在男人脸上/哥哥，你不会是处男吧",
            "第七章 第一印象往往决定后续发展",
            "第八章 两人之间的气氛微妙起来",
            "第九章 这女人是来给祁政说媒的。",
            "第十章 雨滴顺着屋檐滑落下来。",
            "第十一章 夜晚的山风吹散了燥热（番外前奏）",
            "第十二章 “就一个认识了几天的乡野村夫，地位就这么重要了?”",
            "第十三章 月光洒在院子里的石桌上。",
            "第十四章 完结：所有的等待都迎来了答案。"
        ]
        let noiseBlock = [
            "＊",
            "【旅游，安全，勿念。】",
            "[这小少爷脾气不好，大侄子你赶紧的，再不来我就遭殃了。]",
            "[真想知道这男朋友何方神圣。]",
            "盛晚星两次求欢全被拒，气的嘴巴都鼓了起来。",
            "祁政淡淡道：“别乱动。”"
        ].joined(separator: "\n")

        let mixedText = "小少爷下乡记\n作者：示例\n" + mixedTitles.map { title in
            "\(title)\n\(noiseBlock)\n\(body)"
        }.joined(separator: "\n")

        let mixedPlans = SmartChapterSplitter.detect(text: mixedText)
        let mixedBest = try XCTUnwrap(mixedPlans.first)
        XCTAssertEqual(mixedBest.id, "zh_std")
        let mixedMain = mixedBest.chapters.filter { !$0.isSpecial && !$0.isVolume }
        XCTAssertEqual(mixedMain.map(\.title), mixedTitles)
        XCTAssertGreaterThanOrEqual(mixedBest.score, 95)

        let mixedPattern = try XCTUnwrap(mixedBest.inferredPattern)
        let mixedRoundTrip = TxtParserService.shared.segmentByCustomRegex(in: mixedText, pattern: mixedPattern)
        XCTAssertFalse(mixedRoundTrip.usedFallback)
        XCTAssertEqual(mixedRoundTrip.chapters.map(\.title), mixedTitles)

        // 2. 100% 句号结尾的中文章节 & 100% 句号结尾的 01 数字章节
        let allPeriodZh = ["第一章 初遇。", "第二章 重逢。", "第三章 归途。", "第四章 破晓。"]
        let allPeriodZhText = allPeriodZh.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let periodZhBest = try XCTUnwrap(SmartChapterSplitter.detect(text: allPeriodZhText).first)
        XCTAssertEqual(periodZhBest.id, "zh_std")
        XCTAssertEqual(periodZhBest.chapters.map(\.title), allPeriodZh)
        let periodZhPat = try XCTUnwrap(periodZhBest.inferredPattern)
        XCTAssertEqual(TxtParserService.shared.segmentByCustomRegex(in: allPeriodZhText, pattern: periodZhPat).chapters.map(\.title), allPeriodZh)

        let allPeriodNum = ["01 初遇。", "02 重逢。", "03 归途。", "04 破晓。"]
        let allPeriodNumText = allPeriodNum.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let periodNumBest = try XCTUnwrap(SmartChapterSplitter.detect(text: allPeriodNumText).first)
        XCTAssertEqual(periodNumBest.chapters.map(\.title), allPeriodNum)
        let periodNumPat = try XCTUnwrap(periodNumBest.inferredPattern)
        XCTAssertEqual(TxtParserService.shared.segmentByCustomRegex(in: allPeriodNumText, pattern: periodNumPat).chapters.map(\.title), allPeriodNum)
    }

    // MARK: - Regression Fixes

    func testSpecialChapterHeadingWithBracketsAndNoSpace() throws {
        let body = makeBody()
        let text = [
            "第一章 初遇\n番外里写了后续的故事\n\(body)",
            "第二章 重逢\n\(body)",
            "第三章 终局\n\(body)",
            "番外【XXX一】\n\(body)",
            "番外【XXX二】\n\(body)",
            "番外【XXX三】\n\(body)"
        ].joined(separator: "\n")

        let plans = SmartChapterSplitter.detect(text: text)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.id, "zh_std")
        let specials = best.chapters.filter(\.isSpecial)
        XCTAssertEqual(specials.map(\.title), ["番外【XXX一】", "番外【XXX二】", "番外【XXX三】"])
        XCTAssertEqual(best.chapters.count, 6)

        let service = TxtParserService.shared
        XCTAssertTrue(service.isChapterHeadingLine("番外【XXX一】"))
        XCTAssertTrue(service.isChapterHeadingLine("番外(1)"))
        XCTAssertTrue(service.isChapterHeadingLine("番外《标题》"))
        XCTAssertFalse(service.isChapterHeadingLine("番外里写了后续的故事"))
    }

    func testSameNumberSplitChaptersAndOutlierPruning() throws {
        let body = makeBody()

        // 1. 正文中间同章号拆章保留
        let midTitles = [
            "三十一【起】",
            "三十二【承】",
            "三十三【转】",
            "三十四【归】（上）",
            "三十四【归】（下）",
            "三十五【终】"
        ]
        let midText = midTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let midBest = try XCTUnwrap(SmartChapterSplitter.detect(text: midText).first)
        XCTAssertEqual(midBest.chapters.map(\.title), midTitles)

        // 2. 正文末尾同章号拆章保留
        let tailTitles = [
            "三十一【起】",
            "三十二【承】",
            "三十三【转】",
            "三十四【归】（上）",
            "三十四【归】（下）"
        ]
        let tailText = tailTitles.map { "\($0)\n\(body)" }.joined(separator: "\n")
        let tailBest = try XCTUnwrap(SmartChapterSplitter.detect(text: tailText).first)
        XCTAssertEqual(tailBest.chapters.map(\.title), tailTitles)

        // 3. 跳出 [nPrev, nNext] 区间的野值（14 -> 2023 -> 15）仍被剔除
        let outlierText = [
            "第13章 前奏\n\(body)",
            "第14章 正文\n第2023章 年份误报\n\(body)",
            "第15章 高潮\n\(body)",
            "第16章 尾声\n\(body)"
        ].joined(separator: "\n")
        let outlierBest = try XCTUnwrap(SmartChapterSplitter.detect(text: outlierText).first)
        XCTAssertEqual(
            outlierBest.chapters.map(\.title),
            ["第13章 前奏", "第14章 正文", "第15章 高潮", "第16章 尾声"]
        )
    }

    func testLongChinesePrefixNumericChaptersAndNarrativeGuard() throws {
        let body = makeBody()

        // 1. 全文 40 章长中文前缀 + 两位数字，夹杂 01√、后段纯数字 34..40 与长叙述句数字噪声
        let expectedTitles = (1...40).map { String(format: "长中文前缀名称%02d", $0) }
        var sections: [String] = []
        for i in 1...40 {
            let title = String(format: "长中文前缀名称%02d", i)
            var extraNoise = "他在古老的石桥边等了足足12天终于等来消息\n风穿过长街，少年看见门口挂着3盏灯笼\n"
            if i == 1 {
                extraNoise += "01√\n"
            }
            if i >= 34 {
                extraNoise += "\(i)\n"
            }
            sections.append("\(title)\n\(extraNoise)\(body)")
        }
        let fullText = sections.joined(separator: "\n")

        let plans = SmartChapterSplitter.detect(text: fullText)
        let best = try XCTUnwrap(plans.first)
        XCTAssertEqual(best.source, .inferred)
        XCTAssertEqual(best.chapters.map(\.title), expectedTitles)

        let pattern = try XCTUnwrap(best.inferredPattern)
        let roundTrip = TxtParserService.shared.segmentByCustomRegex(in: fullText, pattern: pattern)
        XCTAssertFalse(roundTrip.usedFallback)
        XCTAssertEqual(roundTrip.chapters.map(\.title), expectedTitles)

        // 2. 仅出现 2 次相同长中文前缀叙述句时不应误切（门槛 >= 3）
        let longBody = makeBody(length: 4000)
        let narrativeOnlyText = [
            longBody,
            "少年站在石桥边数了1朵云",
            longBody,
            "少年站在石桥边数了2朵云",
            longBody
        ].joined(separator: "\n")
        let narrativePlans = SmartChapterSplitter.detect(text: narrativeOnlyText, fallbackChunkSize: 4000)
        XCTAssertEqual(narrativePlans.first?.id, "word_count")
    }
}
