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
        XCTAssertEqual(best.chapters.filter(\.isVolume).count, 2)
        XCTAssertEqual(best.chapters.filter { !$0.isVolume }.count, 4)
        XCTAssertGreaterThanOrEqual(best.score, 95)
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
}
