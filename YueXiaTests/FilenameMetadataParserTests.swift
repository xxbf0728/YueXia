import Foundation
import XCTest
@testable import YueXia

final class FilenameMetadataParserTests: XCTestCase {

    // MARK: - Novel New Format: [作者]《小说名》

    func testParseNovelBracketFormatBasicAndExtensions() {
        let cases: [(input: String, expectedTitle: String, expectedAuthor: String)] = [
            ("[张三]《长夜难明》.txt", "长夜难明", "张三"),
            ("【李四】《长安十二时辰》.TXT", "长安十二时辰", "李四"),
            ("[王五】《繁花》", "繁花", "王五"),
            ("【赵六]《三体》.txt", "三体", "赵六"),
            ("  [  byron  ]   《  唐璜  》  .txt", "唐璜", "byron")
        ]

        for item in cases {
            let parsed = FilenameMetadataParser.parse(rawName: item.input, isComic: false)
            XCTAssertEqual(parsed.title, item.expectedTitle, "input: \(item.input)")
            XCTAssertEqual(parsed.author, item.expectedAuthor, "input: \(item.input)")
            XCTAssertNil(parsed.originalTitle, "input: \(item.input)")
        }
    }

    func testParseNovelBracketFormatWithEmojis() {
        let leading = FilenameMetadataParser.parse(rawName: "🔥[作者甲]《雪中悍刀行》.txt", isComic: false)
        XCTAssertEqual(leading.title, "🔥雪中悍刀行")
        XCTAssertEqual(leading.author, "作者甲")
        XCTAssertNil(leading.originalTitle)

        let middleAndTrailing = FilenameMetadataParser.parse(rawName: "[作者乙] 🌙 《诡秘之主》 ✨.txt", isComic: false)
        XCTAssertEqual(middleAndTrailing.title, "🌙诡秘之主")
        XCTAssertEqual(middleAndTrailing.author, "作者乙")
        XCTAssertNil(middleAndTrailing.originalTitle)

        let deduplicated = FilenameMetadataParser.parse(rawName: "🌙[作者丙]《🌙夜的命名术》.txt", isComic: false)
        XCTAssertEqual(deduplicated.title, "🌙夜的命名术")
        XCTAssertEqual(deduplicated.author, "作者丙")
        XCTAssertNil(deduplicated.originalTitle)
    }

    // MARK: - Novel Legacy Fallback Formats

    func testParseNovelLegacyFallbacks() {
        let byCompact = FilenameMetadataParser.parse(rawName: "《剑来》by烽火戏诸侯.txt", isComic: false)
        XCTAssertEqual(byCompact.title, "剑来")
        XCTAssertEqual(byCompact.author, "烽火戏诸侯")
        XCTAssertNil(byCompact.originalTitle)

        let bySpacedSuffix = FilenameMetadataParser.parse(rawName: "《庆余年》 by 猫腻 完结.txt", isComic: false)
        XCTAssertEqual(bySpacedSuffix.title, "庆余年")
        XCTAssertEqual(bySpacedSuffix.author, "猫腻")
        XCTAssertNil(bySpacedSuffix.originalTitle)

        let labelInTitle = FilenameMetadataParser.parse(rawName: "《将夜》作者：猫腻.txt", isComic: false)
        XCTAssertEqual(labelInTitle.title, "将夜")
        XCTAssertEqual(labelInTitle.author, "猫腻")
        XCTAssertNil(labelInTitle.originalTitle)

        let labelHalfWidth = FilenameMetadataParser.parse(rawName: "《大道争锋》作者: 误道者（全本）.txt", isComic: false)
        XCTAssertEqual(labelHalfWidth.title, "大道争锋")
        XCTAssertEqual(labelHalfWidth.author, "误道者")
        XCTAssertNil(labelHalfWidth.originalTitle)

        let plainWithAuthorLabel = FilenameMetadataParser.parse(rawName: "凡人修仙传 作者：忘语.txt", isComic: false)
        XCTAssertEqual(plainWithAuthorLabel.title, "凡人修仙传")
        XCTAssertEqual(plainWithAuthorLabel.author, "忘语")
        XCTAssertNil(plainWithAuthorLabel.originalTitle)

        let bracketNoiseFallback = FilenameMetadataParser.parse(rawName: "[完结]《书名》by张三.txt", isComic: false)
        XCTAssertEqual(bracketNoiseFallback.title, "书名")
        XCTAssertEqual(bracketNoiseFallback.author, "张三")
        XCTAssertNil(bracketNoiseFallback.originalTitle)

        let titleOnly = FilenameMetadataParser.parse(rawName: "《无名之书》.txt", isComic: false)
        XCTAssertEqual(titleOnly.title, "无名之书")
        XCTAssertNil(titleOnly.author)
        XCTAssertNil(titleOnly.originalTitle)

        let emojiTitleOnly = FilenameMetadataParser.parse(rawName: "🌙《月下读书》.txt", isComic: false)
        XCTAssertEqual(emojiTitleOnly.title, "🌙月下读书")
        XCTAssertNil(emojiTitleOnly.author)
        XCTAssertNil(emojiTitleOnly.originalTitle)
    }

    // MARK: - Novel Boundary Cases

    func testParseNovelBoundaryCases() {
        let plain = FilenameMetadataParser.parse(rawName: "普通小说文件名.txt", isComic: false)
        XCTAssertEqual(plain.title, "普通小说文件名")
        XCTAssertNil(plain.author)
        XCTAssertNil(plain.originalTitle)

        let emptyBrackets = FilenameMetadataParser.parse(rawName: "[]《空括号》.txt", isComic: false)
        XCTAssertEqual(emptyBrackets.title, "空括号")
        XCTAssertNil(emptyBrackets.author)
        XCTAssertNil(emptyBrackets.originalTitle)

        let whitespaceBrackets = FilenameMetadataParser.parse(rawName: "[   ]《空白括号》.txt", isComic: false)
        XCTAssertEqual(whitespaceBrackets.title, "空白括号")
        XCTAssertNil(whitespaceBrackets.author)
        XCTAssertNil(whitespaceBrackets.originalTitle)

        let nonEmojiPrefix = FilenameMetadataParser.parse(rawName: "前缀[作者]《小说名》.txt", isComic: false)
        XCTAssertEqual(nonEmojiPrefix.title, "小说名")
        XCTAssertNil(nonEmojiPrefix.author)
        XCTAssertNil(nonEmojiPrefix.originalTitle)

        let emptyTitle = FilenameMetadataParser.parse(rawName: "[作者]《   》.txt", isComic: false)
        XCTAssertEqual(emptyTitle.title, "[作者]《   》")
        XCTAssertEqual(emptyTitle.author, "作者")
        XCTAssertNil(emptyTitle.originalTitle)
    }

    // MARK: - Comic Regression Tests

    func testParseComicRemainsUnchanged() {
        let full = FilenameMetadataParser.parse(rawName: "[尾田荣一郎]《海贼王》[ONE PIECE].cbz", isComic: true)
        XCTAssertEqual(full.title, "海贼王")
        XCTAssertEqual(full.author, "尾田荣一郎")
        XCTAssertEqual(full.originalTitle, "ONE PIECE")

        let chineseBracketsEmoji = FilenameMetadataParser.parse(rawName: "🌟【荒川弘】《钢之炼金术师》【Fullmetal Alchemist】🔥.zip", isComic: true)
        XCTAssertEqual(chineseBracketsEmoji.title, "🌟钢之炼金术师")
        XCTAssertEqual(chineseBracketsEmoji.author, "荒川弘")
        XCTAssertEqual(chineseBracketsEmoji.originalTitle, "Fullmetal Alchemist")

        let withoutOriginal = FilenameMetadataParser.parse(rawName: "[井上雄彦]《灌篮高手》", isComic: true)
        XCTAssertEqual(withoutOriginal.title, "灌篮高手")
        XCTAssertEqual(withoutOriginal.author, "井上雄彦")
        XCTAssertNil(withoutOriginal.originalTitle)

        let withoutAuthor = FilenameMetadataParser.parse(rawName: "《进击的巨人》[Shingeki no Kyojin].cbz", isComic: true)
        XCTAssertEqual(withoutAuthor.title, "进击的巨人")
        XCTAssertNil(withoutAuthor.author)
        XCTAssertEqual(withoutAuthor.originalTitle, "Shingeki no Kyojin")

        let plain = FilenameMetadataParser.parse(rawName: "普通漫画文件夹", isComic: true)
        XCTAssertEqual(plain.title, "普通漫画文件夹")
        XCTAssertNil(plain.author)
        XCTAssertNil(plain.originalTitle)
    }

    // MARK: - ReDoS Regression Tests

    func testParseComicReDoSResistanceWithFortySpacesAndNoBookMarks() {
        let input = "a" + String(repeating: " ", count: 40) + "b"
        let start = CFAbsoluteTimeGetCurrent()
        let parsed = FilenameMetadataParser.parse(rawName: input, isComic: true)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.1)
        XCTAssertEqual(parsed.title, input)
        XCTAssertNil(parsed.author)
        XCTAssertNil(parsed.originalTitle)

        let emojiInput = "🔥" + String(repeating: " ", count: 40) + "无书名号漫画"
        let start2 = CFAbsoluteTimeGetCurrent()
        let parsed2 = FilenameMetadataParser.parse(rawName: emojiInput, isComic: true)
        let elapsed2 = CFAbsoluteTimeGetCurrent() - start2
        XCTAssertLessThan(elapsed2, 0.1)
        XCTAssertEqual(parsed2.title, emojiInput)
        XCTAssertNil(parsed2.author)
        XCTAssertNil(parsed2.originalTitle)
    }
}
