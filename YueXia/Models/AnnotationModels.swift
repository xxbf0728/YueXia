import Foundation
import SwiftUI
import UIKit

enum HighlightColor: String, Codable, CaseIterable, Identifiable {
    case amber
    case sky
    case rose
    case lavender

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "amber"
        switch raw {
        case "amber": self = .amber
        case "sky": self = .sky
        case "rose": self = .rose
        case "lavender": self = .lavender
        default: self = .amber
        }
    }

    var title: String {
        switch self {
        case .amber: return "金句"
        case .sky: return "伏笔"
        case .rose: return "名场面"
        case .lavender: return "待查"
        }
    }

    var colorName: String {
        switch self {
        case .amber: return "暖黄"
        case .sky: return "天蓝"
        case .rose: return "绯红"
        case .lavender: return "紫藤"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .amber: return Color(red: 0.98, green: 0.77, blue: 0.24)
        case .sky: return Color(red: 0.25, green: 0.65, blue: 0.98)
        case .rose: return Color(red: 0.96, green: 0.42, blue: 0.48)
        case .lavender: return Color(red: 0.70, green: 0.52, blue: 0.96)
        }
    }

    var uiColor: UIColor {
        switch self {
        case .amber: return UIColor(red: 0.98, green: 0.77, blue: 0.24, alpha: 1.0)
        case .sky: return UIColor(red: 0.25, green: 0.65, blue: 0.98, alpha: 1.0)
        case .rose: return UIColor(red: 0.96, green: 0.42, blue: 0.48, alpha: 1.0)
        case .lavender: return UIColor(red: 0.70, green: 0.52, blue: 0.96, alpha: 1.0)
        }
    }

    var cssHex: String {
        switch self {
        case .amber: return "#FAC43D"
        case .sky: return "#40A6FA"
        case .rose: return "#F56B7A"
        case .lavender: return "#B385F5"
        }
    }

    private static let cachedMenuDotImages: [HighlightColor: UIImage] = {
        let size = CGSize(width: 14, height: 14)
        var map: [HighlightColor: UIImage] = [:]
        for color in HighlightColor.allCases {
            let renderer = UIGraphicsImageRenderer(size: size)
            let img = renderer.image { ctx in
                color.uiColor.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
            }
            map[color] = img.withRenderingMode(.alwaysOriginal)
        }
        return map
    }()

    var menuDotImage: UIImage? {
        Self.cachedMenuDotImages[self]
    }
}

enum AnnotationKind: String, Codable, CaseIterable, Identifiable {
    case textHighlight
    case textUnderline
    case bookmark
    case comicClip
    case comicFullPage

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "textHighlight"
        switch raw {
        case "textHighlight": self = .textHighlight
        case "textUnderline": self = .textUnderline
        case "bookmark": self = .bookmark
        case "comicClip": self = .comicClip
        case "comicFullPage", "comicPin", "comicBox", "comicPageNote": self = .comicFullPage
        default: self = .textHighlight
        }
    }

    var title: String {
        switch self {
        case .textHighlight: return "划线"
        case .textUnderline: return "下划线"
        case .bookmark: return "书签"
        case .comicClip: return "漫画截取"
        case .comicFullPage: return "整页收藏"
        }
    }

    var systemImage: String {
        switch self {
        case .textHighlight: return "highlighter"
        case .textUnderline: return "underline"
        case .bookmark: return "bookmark.fill"
        case .comicClip: return "crop"
        case .comicFullPage: return "photo.on.rectangle"
        }
    }

    var isComicClip: Bool {
        self == .comicClip || self == .comicFullPage
    }

    var isNovelExcerpt: Bool {
        self == .textHighlight || self == .textUnderline
    }

    var isBookmarkCollection: Bool {
        self == .bookmark || isComicClip
    }
}

struct NormalizedRect: Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = max(0, min(1, x))
        self.y = max(0, min(1, y))
        self.width = max(0, min(1, width))
        self.height = max(0, min(1, height))
    }

    init(rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
    }
}

struct AnnotationItem: Identifiable, Codable, Hashable {
    let id: UUID
    let bookId: UUID
    var kind: AnnotationKind
    var color: HighlightColor
    var tags: [String]
    var note: String
    var quoteText: String

    // Location in TXT / EPUB / PDF
    var chapterIndex: Int?
    var chapterTitle: String?
    var rangeLocation: Int?
    var rangeLength: Int?
    var pageIndex: Int? // 0-based page index (PDF or Physical Comic Page)
    var pdfSelectionRects: [NormalizedRect]?

    // Location / Media in Comic
    var normalizedX: Double?
    var normalizedY: Double?
    var normalizedRect: NormalizedRect?
    var clippedImageName: String?

    var createdAt: Date
    var updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case bookId
        case kind
        case color
        case tags
        case note
        case quoteText
        case chapterIndex
        case chapterTitle
        case rangeLocation
        case rangeLength
        case pageIndex
        case pdfSelectionRects
        case normalizedX
        case normalizedY
        case normalizedRect
        case clippedImageName
        case createdAt
        case updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        bookId = try c.decode(UUID.self, forKey: .bookId)
        kind = try c.decode(AnnotationKind.self, forKey: .kind)
        color = try c.decodeIfPresent(HighlightColor.self, forKey: .color) ?? .amber
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        quoteText = try c.decodeIfPresent(String.self, forKey: .quoteText) ?? ""
        chapterIndex = try c.decodeIfPresent(Int.self, forKey: .chapterIndex)
        chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle)
        rangeLocation = try c.decodeIfPresent(Int.self, forKey: .rangeLocation)
        rangeLength = try c.decodeIfPresent(Int.self, forKey: .rangeLength)
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex)
        pdfSelectionRects = try c.decodeIfPresent([NormalizedRect].self, forKey: .pdfSelectionRects)
        normalizedX = try c.decodeIfPresent(Double.self, forKey: .normalizedX)
        normalizedY = try c.decodeIfPresent(Double.self, forKey: .normalizedY)
        normalizedRect = try c.decodeIfPresent(NormalizedRect.self, forKey: .normalizedRect)
        clippedImageName = try c.decodeIfPresent(String.self, forKey: .clippedImageName)
        let now = Date()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    var trimmedNote: String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    init(
        id: UUID = UUID(),
        bookId: UUID,
        kind: AnnotationKind,
        color: HighlightColor = .amber,
        tags: [String] = [],
        note: String = "",
        quoteText: String = "",
        chapterIndex: Int? = nil,
        chapterTitle: String? = nil,
        rangeLocation: Int? = nil,
        rangeLength: Int? = nil,
        pageIndex: Int? = nil,
        pdfSelectionRects: [NormalizedRect]? = nil,
        normalizedX: Double? = nil,
        normalizedY: Double? = nil,
        normalizedRect: NormalizedRect? = nil,
        clippedImageName: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.kind = kind
        self.color = color
        self.tags = tags
        self.note = note
        self.quoteText = quoteText
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.rangeLocation = rangeLocation
        self.rangeLength = rangeLength
        self.pageIndex = pageIndex
        self.pdfSelectionRects = pdfSelectionRects
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.normalizedRect = normalizedRect
        self.clippedImageName = clippedImageName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var locationSummary: String {
        if kind.isComicClip, let pageIndex {
            return "第 \(pageIndex + 1) 页"
        }
        if let chapterTitle, !chapterTitle.isEmpty {
            return chapterTitle
        }
        if let pageIndex {
            return "第 \(pageIndex + 1) 页"
        }
        if let chapterIndex {
            return "第 \(chapterIndex + 1) 章"
        }
        return "定位记录"
    }

    func progressText(for book: BookItem?) -> String? {
        if kind.isComicClip {
            if let pageIndex {
                if let total = book?.totalUnits, total > 0 {
                    return "第 \(pageIndex + 1)/\(total) 页"
                }
                return "第 \(pageIndex + 1) 页"
            }
            return nil
        }

        if kind == .bookmark {
            if let total = book?.totalUnits, total > 0 {
                if book?.format == .pdf, let pageIndex {
                    let pct = Int(round(min(1.0, Double(pageIndex + 1) / Double(total)) * 100.0))
                    return "第 \(pageIndex + 1)/\(total) 页 · \(pct)%"
                }
                if let chapterIndex {
                    let pct = Int(round(min(1.0, Double(chapterIndex + 1) / Double(total)) * 100.0))
                    return "\(pct)%"
                }
            }
            if let pageIndex {
                return "第 \(pageIndex + 1) 页"
            }
        }
        return nil
    }
}
