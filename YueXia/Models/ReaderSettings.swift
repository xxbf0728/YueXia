import Foundation
import SwiftUI
import UIKit

enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum BookshelfViewMode: String, Codable, CaseIterable, Identifiable {
    case grid
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return "网格视图"
        case .list: return "列表视图"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum BookshelfSortOrder: String, Codable, CaseIterable, Identifiable {
    case addedAt
    case lastOpened
    case title
    case author
    case progress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .addedAt: return "导入时间"
        case .lastOpened: return "最近阅读"
        case .title: return "书名"
        case .author: return "作者"
        case .progress: return "阅读进度"
        }
    }
}

enum BookshelfCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case novel
    case comic
    case pdf

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .all: return "全部"
        case .novel: return "小说"
        case .comic: return "漫画"
        case .pdf: return "PDF"
        }
    }

    var navigationTitle: String {
        switch self {
        case .all: return "书架"
        case .novel: return "小说"
        case .comic: return "漫画"
        case .pdf: return "PDF"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "books.vertical"
        case .novel: return "book"
        case .comic: return "photo.on.rectangle.angled"
        case .pdf: return "doc.text"
        }
    }

    func matches(_ book: BookItem) -> Bool {
        switch self {
        case .all:
            return true
        case .novel:
            return book.effectiveCategory == .novel
        case .comic:
            return book.effectiveCategory == .comic
        case .pdf:
            return book.effectiveCategory == .pdf
        }
    }

    /// Top-to-bottom display order so the bottom-most item closest to the thumb is `.all`.
    static func availableCategoriesTopToBottom(for books: [BookItem]) -> [BookshelfCategory] {
        let ordered: [BookshelfCategory] = [.pdf, .comic, .novel, .all]
        return ordered.filter { category in
            category == .all || books.contains { category.matches($0) }
        }
    }
}

enum NovelFontFamily: String, Codable, CaseIterable, Identifiable {
    case system
    case pingFang
    case songti
    case yuanti
    case kaiti
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "系统默认"
        case .pingFang: return "苹方简体"
        case .songti: return "宋体"
        case .yuanti: return "圆体"
        case .kaiti: return "楷体"
        case .custom: return "自定义字体"
        }
    }

    var uiFontName: String? {
        switch self {
        case .system: return nil
        case .pingFang: return "PingFangSC-Regular"
        case .songti: return "STSongti-SC-Regular"
        case .yuanti: return "STYuanti-SC-Regular"
        case .kaiti: return "STKaitiSC-Regular"
        case .custom: return nil
        }
    }

    var cssFontFamily: String {
        switch self {
        case .system: return "-apple-system, 'PingFang SC', sans-serif"
        case .pingFang: return "'PingFang SC', -apple-system, sans-serif"
        case .songti: return "'Songti SC', 'STSong', serif"
        case .yuanti: return "'Yuanti SC', 'STYuanti-SC-Regular', sans-serif"
        case .kaiti: return "'Kaiti SC', 'STKaiti', serif"
        case .custom: return "-apple-system, sans-serif"
        }
    }
}

enum NovelThemePreset: String, Codable, CaseIterable, Identifiable {
    case warmCharcoal
    case darkGray
    case warmSepia
    case eyeGreen
    case paperWhite
    case custom

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = NovelThemePreset(rawValue: raw) ?? .warmCharcoal
    }

    var title: String {
        switch self {
        case .warmCharcoal: return "暖炭灰"
        case .darkGray: return "深灰"
        case .warmSepia: return "羊皮纸"
        case .eyeGreen: return "护眼绿"
        case .paperWhite: return "素白"
        case .custom: return "自定义"
        }
    }

    var backgroundHex: String {
        switch self {
        case .warmCharcoal: return "#3B3A38"
        case .darkGray: return "#1C1C1E"
        case .warmSepia: return "#EBD7C0"
        case .eyeGreen: return "#CCE2CE"
        case .paperWhite: return "#FAF9F6"
        case .custom: return "#1C1C1E"
        }
    }

    var textHex: String {
        switch self {
        case .warmCharcoal: return "#C7C5C0"
        case .darkGray: return "#D4D6DA"
        case .warmSepia: return "#3B2E22"
        case .eyeGreen: return "#1F3323"
        case .paperWhite: return "#1C1D20"
        case .custom: return "#D4D6DA"
        }
    }

    var headerFooterHex: String? {
        switch self {
        case .warmCharcoal: return "#B5B3AE"
        default: return nil
        }
    }

    var isDark: Bool {
        isDark(customBackgroundHex: backgroundHex)
    }

    func isDark(customBackgroundHex: String) -> Bool {
        switch self {
        case .warmCharcoal, .darkGray:
            return true
        case .warmSepia, .eyeGreen, .paperWhite:
            return false
        case .custom:
            return ColorHexHelper.luminance(of: customBackgroundHex) < 0.5
        }
    }

    static var presetSwatches: [NovelThemePreset] {
        allCases.filter { $0 != .custom }
    }
}

enum NovelFooterProgressMode: String, Codable, CaseIterable, Identifiable {
    case bookPercentage
    case chapterPages
    case bookPages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bookPercentage: return "全书百分比"
        case .chapterPages: return "当前章页数"
        case .bookPages: return "全书页数"
        }
    }
}

struct ReaderPreferences: Codable, Hashable {
    // App & Bookshelf
    var appearanceMode: AppAppearanceMode = .system
    var enableAppLock: Bool = false
    var hideContentInAppSwitcher: Bool = false
    var totalReadingSeconds: Double = 0
    var bookshelfColumns: Int = 3
    var bookshelfViewMode: BookshelfViewMode = .grid
    var showRecentHeroCarousel: Bool = false
    var bookshelfSortOrder: BookshelfSortOrder = .addedAt
    var lastBookshelfCategory: BookshelfCategory = .all

    // Novel Reader (Jinjiang-inspired breathable typography)
    var novelFontSize: Double = 17.5
    var novelLineSpacing: Double = 12.0
    var novelParagraphSpacing: Double = 11.0
    var novelLetterSpacing: Double = 0.3
    var novelHorizontalMargin: Double = 19.0
    var novelVerticalMargin: Double = 16.0
    var novelFirstLineIndent: Bool = true
    var novelFontFamily: NovelFontFamily = .system
    var customFontFileName: String? = nil
    var novelThemePreset: NovelThemePreset = .warmCharcoal
    var customBackgroundHex: String = "#1C1C1E"
    var customTextHex: String = "#D6D8DC"
    var pageTurnStyle: PageTurnStyle = .slide
    var readerBrightness: Double = 0.85
    var useSystemBrightness: Bool = true
    var showReaderStatusBarHeader: Bool = true
    var novelFooterProgressMode: NovelFooterProgressMode = .bookPercentage
    var enablePaperTexture: Bool = true
    var keepScreenAwakeWhileReading: Bool = true
    var enableHapticFeedback: Bool = true

    // Comic Reader
    var defaultComicDirection: ComicReadingDirection = .rightToLeft
    var defaultComicFitMode: ComicFitMode = .fitScreen
    var comicAutoCropMargins: Bool = false
    var comicSplitDoublePageInPortrait: Bool = false
    var showComicAnnotations: Bool = true
    var comicInvertInDarkMode: Bool = false
    var comicTapZonesEnabled: Bool = true
    var comicLoupeMagnification: Double = 2.8
    var comicBackgroundHex: String = "#000000"
    var comicPageTransition: ComicPageTransition = .paged
    var comicScrollDirection: ComicScrollDirection = .horizontal
    var comicPageCountMode: ComicPageCountMode = .single
    var comicDockPosition: ComicDockPosition = .bottom
    var comicImageFilter: ComicImageFilter = .none
    var comicCompressionMode: ComicCompressionMode = .heic

    // PDF Document Reader
    var pdfInvertColors: Bool = false
    var pdfHorizontalPaging: Bool = false

    private enum LegacyCodingKeys: String, CodingKey {
        case novelUsePageCurl
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system
        enableAppLock = try c.decodeIfPresent(Bool.self, forKey: .enableAppLock) ?? false
        hideContentInAppSwitcher = try c.decodeIfPresent(Bool.self, forKey: .hideContentInAppSwitcher) ?? false
        totalReadingSeconds = try c.decodeIfPresent(Double.self, forKey: .totalReadingSeconds) ?? 0
        bookshelfColumns = try c.decodeIfPresent(Int.self, forKey: .bookshelfColumns) ?? 3
        if let rawMode = try c.decodeIfPresent(String.self, forKey: .bookshelfViewMode),
           let parsedMode = BookshelfViewMode(rawValue: rawMode) {
            bookshelfViewMode = parsedMode
        } else {
            bookshelfViewMode = .grid
        }
        showRecentHeroCarousel = try c.decodeIfPresent(Bool.self, forKey: .showRecentHeroCarousel) ?? false
        bookshelfSortOrder = try c.decodeIfPresent(BookshelfSortOrder.self, forKey: .bookshelfSortOrder) ?? .addedAt
        lastBookshelfCategory = try c.decodeIfPresent(BookshelfCategory.self, forKey: .lastBookshelfCategory) ?? .all

        novelFontSize = try c.decodeIfPresent(Double.self, forKey: .novelFontSize) ?? 17.5
        novelLineSpacing = try c.decodeIfPresent(Double.self, forKey: .novelLineSpacing) ?? 12.0
        novelParagraphSpacing = try c.decodeIfPresent(Double.self, forKey: .novelParagraphSpacing) ?? 11.0
        novelLetterSpacing = try c.decodeIfPresent(Double.self, forKey: .novelLetterSpacing) ?? 0.3
        novelHorizontalMargin = try c.decodeIfPresent(Double.self, forKey: .novelHorizontalMargin) ?? 19.0
        novelVerticalMargin = try c.decodeIfPresent(Double.self, forKey: .novelVerticalMargin) ?? 16.0
        if novelFontSize == 18.5 && novelLineSpacing == 8.5 && novelParagraphSpacing == 5.5 {
            novelFontSize = 17.5
            novelLineSpacing = 12.0
            novelParagraphSpacing = 11.0
            if novelLetterSpacing == 0.2 { novelLetterSpacing = 0.3 }
            if novelHorizontalMargin == 16.0 { novelHorizontalMargin = 19.0 }
        }
        novelFirstLineIndent = try c.decodeIfPresent(Bool.self, forKey: .novelFirstLineIndent) ?? true
        novelFontFamily = try c.decodeIfPresent(NovelFontFamily.self, forKey: .novelFontFamily) ?? .system
        customFontFileName = try c.decodeIfPresent(String.self, forKey: .customFontFileName)
        if let rawPreset = try c.decodeIfPresent(String.self, forKey: .novelThemePreset),
           let parsedPreset = NovelThemePreset(rawValue: rawPreset) {
            novelThemePreset = parsedPreset
        } else {
            novelThemePreset = .warmCharcoal
        }
        customBackgroundHex = try c.decodeIfPresent(String.self, forKey: .customBackgroundHex) ?? "#1C1C1E"
        customTextHex = try c.decodeIfPresent(String.self, forKey: .customTextHex) ?? "#D6D8DC"
        let decodedPageTurnStyle = (try c.decodeIfPresent(String.self, forKey: .pageTurnStyle))
            .flatMap(PageTurnStyle.init(rawValue:)) ?? .slide
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyUsePageCurl = try legacy.decodeIfPresent(Bool.self, forKey: .novelUsePageCurl) ?? false
        pageTurnStyle = legacyUsePageCurl ? .curl : decodedPageTurnStyle
        readerBrightness = try c.decodeIfPresent(Double.self, forKey: .readerBrightness) ?? 0.85
        useSystemBrightness = try c.decodeIfPresent(Bool.self, forKey: .useSystemBrightness) ?? true
        showReaderStatusBarHeader = try c.decodeIfPresent(Bool.self, forKey: .showReaderStatusBarHeader) ?? true
        novelFooterProgressMode = try c.decodeIfPresent(NovelFooterProgressMode.self, forKey: .novelFooterProgressMode) ?? .bookPercentage
        enablePaperTexture = try c.decodeIfPresent(Bool.self, forKey: .enablePaperTexture) ?? true
        keepScreenAwakeWhileReading = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwakeWhileReading) ?? true
        enableHapticFeedback = try c.decodeIfPresent(Bool.self, forKey: .enableHapticFeedback) ?? true

        defaultComicDirection = try c.decodeIfPresent(ComicReadingDirection.self, forKey: .defaultComicDirection) ?? .rightToLeft
        defaultComicFitMode = try c.decodeIfPresent(ComicFitMode.self, forKey: .defaultComicFitMode) ?? .fitScreen
        comicAutoCropMargins = try c.decodeIfPresent(Bool.self, forKey: .comicAutoCropMargins) ?? false
        comicSplitDoublePageInPortrait = try c.decodeIfPresent(Bool.self, forKey: .comicSplitDoublePageInPortrait) ?? false
        showComicAnnotations = try c.decodeIfPresent(Bool.self, forKey: .showComicAnnotations) ?? true
        comicInvertInDarkMode = try c.decodeIfPresent(Bool.self, forKey: .comicInvertInDarkMode) ?? false
        comicTapZonesEnabled = try c.decodeIfPresent(Bool.self, forKey: .comicTapZonesEnabled) ?? true
        comicLoupeMagnification = try c.decodeIfPresent(Double.self, forKey: .comicLoupeMagnification) ?? 2.8
        comicBackgroundHex = try c.decodeIfPresent(String.self, forKey: .comicBackgroundHex) ?? "#000000"
        comicPageTransition = try c.decodeIfPresent(ComicPageTransition.self, forKey: .comicPageTransition) ?? .paged
        comicScrollDirection = try c.decodeIfPresent(ComicScrollDirection.self, forKey: .comicScrollDirection) ?? .horizontal
        comicPageCountMode = try c.decodeIfPresent(ComicPageCountMode.self, forKey: .comicPageCountMode) ?? .single
        comicDockPosition = try c.decodeIfPresent(ComicDockPosition.self, forKey: .comicDockPosition) ?? .bottom
        comicImageFilter = try c.decodeIfPresent(ComicImageFilter.self, forKey: .comicImageFilter) ?? .none
        comicCompressionMode = try c.decodeIfPresent(ComicCompressionMode.self, forKey: .comicCompressionMode) ?? .heic

        pdfInvertColors = try c.decodeIfPresent(Bool.self, forKey: .pdfInvertColors) ?? false
        pdfHorizontalPaging = try c.decodeIfPresent(Bool.self, forKey: .pdfHorizontalPaging) ?? false
    }

    var activeBackgroundHex: String {
        novelThemePreset == .custom ? customBackgroundHex : novelThemePreset.backgroundHex
    }

    var activeTextHex: String {
        if novelThemePreset == .custom {
            return ColorHexHelper.isColorLight(hex: customBackgroundHex) ? "#1C1D20" : "#D6D8DC"
        }
        return novelThemePreset.textHex
    }

    var activeBackgroundColor: Color {
        ColorHexHelper.color(from: activeBackgroundHex)
    }

    var activeTextColor: Color {
        ColorHexHelper.color(from: activeTextHex)
    }

    var activeBackgroundUIColor: UIColor {
        ColorHexHelper.uiColor(from: activeBackgroundHex)
    }

    var activeTextUIColor: UIColor {
        ColorHexHelper.uiColor(from: activeTextHex)
    }

    var isActiveThemeDark: Bool {
        novelThemePreset.isDark(customBackgroundHex: customBackgroundHex)
    }

    var activeHeaderFooterColor: Color {
        if let hex = novelThemePreset.headerFooterHex {
            return ColorHexHelper.color(from: hex)
        }
        return activeTextColor.opacity(0.55)
    }

    var activeHeaderFooterUIColor: UIColor {
        if let hex = novelThemePreset.headerFooterHex {
            return ColorHexHelper.uiColor(from: hex)
        }
        return activeTextUIColor.withAlphaComponent(0.55)
    }
}

enum ColorHexHelper {
    static func color(from hex: String) -> Color {
        Color(uiColor(from: hex))
    }

    static func uiColor(from hex: String) -> UIColor {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else {
            return UIColor.black
        }
        let r = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(rgb & 0x0000FF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    static func hexString(from color: Color) -> String {
        let uiColor = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = Int(round(max(0, min(1, r)) * 255))
        let gi = Int(round(max(0, min(1, g)) * 255))
        let bi = Int(round(max(0, min(1, b)) * 255))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    static func luminance(of hex: String) -> CGFloat {
        let ui = uiColor(from: hex)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b
    }

    static func isColorLight(hex: String) -> Bool {
        luminance(of: hex) > 0.55
    }
}

enum ComicPageTransition: String, Codable, CaseIterable, Identifiable {
    case paged
    case continuous
    case pageCurl

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paged: return "分页"
        case .continuous: return "连续"
        case .pageCurl: return "卷页"
        }
    }

    var symbolName: String {
        switch self {
        case .paged: return "book.pages"
        case .continuous: return "rectangle.stack"
        case .pageCurl: return "book"
        }
    }
}

enum ComicScrollDirection: String, Codable, CaseIterable, Identifiable {
    case horizontal
    case vertical

    var id: String { rawValue }

    var title: String {
        switch self {
        case .horizontal: return "横向"
        case .vertical: return "纵向"
        }
    }

    var symbolName: String {
        switch self {
        case .horizontal: return "arrow.left.and.right"
        case .vertical: return "arrow.up.and.down"
        }
    }
}

enum ComicPageCountMode: String, Codable, CaseIterable, Identifiable {
    case single
    case double

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "double":
            self = .double
        case "single", "auto":
            self = .single
        default:
            self = .single
        }
    }

    var title: String {
        switch self {
        case .single: return "单页"
        case .double: return "双页"
        }
    }

    var symbolName: String {
        switch self {
        case .single: return "rectangle"
        case .double: return "rectangle.split.2x1"
        }
    }
}

enum ComicDockPosition: String, Codable, CaseIterable, Identifiable {
    case bottom
    case left
    case right

    var id: String { rawValue }

    static var panelsCases: [ComicDockPosition] { [.left, .right, .bottom] }

    var title: String {
        switch self {
        case .bottom: return "底部"
        case .left: return "左侧"
        case .right: return "右侧"
        }
    }

    var symbolName: String {
        switch self {
        case .left: return "sidebar.left"
        case .right: return "sidebar.right"
        case .bottom: return "dock.rectangle"
        }
    }
}

enum ComicBackgroundPreset: String, CaseIterable, Identifiable {
    case black = "#000000"
    case darkGray = "#1C1D22"
    case white = "#F5F5F5"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .black: return "黑色"
        case .darkGray: return "深灰"
        case .white: return "白色"
        }
    }

    var symbolName: String {
        switch self {
        case .black: return "circle.fill"
        case .darkGray: return "circle.lefthalf.filled"
        case .white: return "circle"
        }
    }

    static func from(hex: String) -> ComicBackgroundPreset {
        ComicBackgroundPreset(rawValue: hex.uppercased()) ?? .black
    }
}

enum ComicImageFilter: String, Codable, CaseIterable, Identifiable {
    case none
    case grayscale
    case highContrast
    case invert
    case warmPaper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "原图"
        case .grayscale: return "黑白灰度"
        case .highContrast: return "高对比度"
        case .invert: return "反色"
        case .warmPaper: return "暖色护眼"
        }
    }
}
