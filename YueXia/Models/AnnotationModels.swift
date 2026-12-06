import Foundation
import SwiftUI
import UIKit

enum HighlightColor: String, Codable, CaseIterable, Identifiable {
    case amber
    case mint
    case sky
    case rose
    case lavender

    var id: String { rawValue }

    var title: String {
        switch self {
        case .amber: return "暖黄"
        case .mint: return "青柠"
        case .sky: return "天蓝"
        case .rose: return "绯红"
        case .lavender: return "紫藤"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .amber: return Color(red: 0.98, green: 0.77, blue: 0.24)
        case .mint: return Color(red: 0.30, green: 0.84, blue: 0.56)
        case .sky: return Color(red: 0.25, green: 0.65, blue: 0.98)
        case .rose: return Color(red: 0.96, green: 0.42, blue: 0.48)
        case .lavender: return Color(red: 0.70, green: 0.52, blue: 0.96)
        }
    }

    var uiColor: UIColor {
        switch self {
        case .amber: return UIColor(red: 0.98, green: 0.77, blue: 0.24, alpha: 1.0)
        case .mint: return UIColor(red: 0.30, green: 0.84, blue: 0.56, alpha: 1.0)
        case .sky: return UIColor(red: 0.25, green: 0.65, blue: 0.98, alpha: 1.0)
        case .rose: return UIColor(red: 0.96, green: 0.42, blue: 0.48, alpha: 1.0)
        case .lavender: return UIColor(red: 0.70, green: 0.52, blue: 0.96, alpha: 1.0)
        }
    }

    var cssHex: String {
        switch self {
        case .amber: return "#FAC43D"
        case .mint: return "#4DD68F"
        case .sky: return "#40A6FA"
        case .rose: return "#F56B7A"
        case .lavender: return "#B385F5"
        }
    }
}

enum AnnotationKind: String, Codable, CaseIterable, Identifiable {
    case textHighlight
    case textUnderline
    case bookmark
    case comicPin
    case comicBox
    case comicPageNote

    var id: String { rawValue }

    var title: String {
        switch self {
        case .textHighlight: return "高亮"
        case .textUnderline: return "下划线"
        case .bookmark: return "书签"
        case .comicPin: return "画面打点"
        case .comicBox: return "区域框选"
        case .comicPageNote: return "整页备注"
        }
    }

    var systemImage: String {
        switch self {
        case .textHighlight: return "highlighter"
        case .textUnderline: return "underline"
        case .bookmark: return "bookmark.fill"
        case .comicPin: return "mappin.and.ellipse"
        case .comicBox: return "rectangle.dashed"
        case .comicPageNote: return "note.text"
        }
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

    // Location in Comic (0.0 ... 1.0 normalized on original image)
    var normalizedX: Double?
    var normalizedY: Double?
    var normalizedRect: NormalizedRect?

    var createdAt: Date
    var updatedAt: Date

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
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var locationSummary: String {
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
}
