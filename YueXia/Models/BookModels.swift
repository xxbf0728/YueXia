import Foundation

enum BookFormat: String, Codable, CaseIterable, Identifiable {
    case txt
    case epub
    case cbz
    case zip
    case folder
    case pdf

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .txt: return "TXT"
        case .epub: return "EPUB"
        case .cbz: return "CBZ"
        case .zip: return "ZIP"
        case .folder: return "图集"
        case .pdf: return "PDF"
        }
    }

    var isNovelByDefault: Bool {
        self == .txt || self == .epub
    }

    var isComicArchive: Bool {
        self == .cbz || self == .zip || self == .folder
    }

    var isComic: Bool {
        isComicArchive
    }
}

enum BookCategory: String, Codable, CaseIterable, Identifiable {
    case all = "全部"
    case novel = "小说"
    case comic = "漫画"
    case pdf = "PDF"

    var id: String { rawValue }
}

enum PDFRenderMode: String, Codable, CaseIterable, Identifiable {
    case document
    case comic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .document: return "文档模式"
        case .comic: return "漫画模式"
        }
    }
}

enum ComicReadingDirection: String, Codable, CaseIterable, Identifiable {
    case rightToLeft
    case leftToRight
    case verticalWebtoon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightToLeft: return "日漫 (右→左)"
        case .leftToRight: return "美漫 (左→右)"
        case .verticalWebtoon: return "条漫 (上下)"
        }
    }

    var shortTitle: String {
        switch self {
        case .rightToLeft: return "日漫"
        case .leftToRight: return "美漫"
        case .verticalWebtoon: return "条漫"
        }
    }
}

enum ComicFitMode: String, Codable, CaseIterable, Identifiable {
    case fitScreen
    case fitWidth
    case fitHeight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fitScreen: return "适屏"
        case .fitWidth: return "适宽"
        case .fitHeight: return "适高"
        }
    }
}

enum PageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case slide
    case curl
    case cover
    case scroll
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slide: return "左右"
        case .curl: return "仿真"
        case .cover: return "覆盖"
        case .scroll: return "上下"
        case .none: return "无效果"
        }
    }
}

struct BookSeries: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var tags: [String]
    var note: String
    var coverImageName: String?
    var bookIds: [UUID]
    var defaultComicDirection: ComicReadingDirection?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        tags: [String] = [],
        note: String = "",
        coverImageName: String? = nil,
        bookIds: [UUID] = [],
        defaultComicDirection: ComicReadingDirection? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.tags = tags
        self.note = note
        self.coverImageName = coverImageName
        self.bookIds = bookIds
        self.defaultComicDirection = defaultComicDirection
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct BookItem: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var author: String
    var originalTitle: String? = nil
    var format: BookFormat
    var relativePath: String
    var coverImageName: String?
    var chaptersRelativePath: String?
    var tags: [String]
    var note: String
    var seriesId: UUID?
    var seriesOrder: Int
    var fileSize: Int64
    var addedAt: Date
    var lastOpenedAt: Date?
    var isFavorite: Bool
    var isPinned: Bool = false

    // Reading progress
    var progress: Double // 0.0 ... 1.0
    var currentChapterIndex: Int
    var currentCharOffset: Int
    var currentPageIndex: Int
    var totalUnits: Int // chapters or pages

    // Per-book overrides
    var txtEncodingRaw: UInt?
    var txtRuleConfig: TxtChapterRuleConfig?
    var pdfMode: PDFRenderMode
    var comicDirection: ComicReadingDirection?
    var comicFitMode: ComicFitMode?
    var comicAutoCrop: Bool?
    var comicSplitDoublePage: Bool?

    init(
        id: UUID = UUID(),
        title: String,
        author: String = "",
        originalTitle: String? = nil,
        format: BookFormat,
        relativePath: String,
        coverImageName: String? = nil,
        chaptersRelativePath: String? = nil,
        tags: [String] = [],
        note: String = "",
        seriesId: UUID? = nil,
        seriesOrder: Int = 0,
        fileSize: Int64 = 0,
        addedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        isFavorite: Bool = false,
        isPinned: Bool = false,
        progress: Double = 0,
        currentChapterIndex: Int = 0,
        currentCharOffset: Int = 0,
        currentPageIndex: Int = 0,
        totalUnits: Int = 0,
        txtEncodingRaw: UInt? = nil,
        txtRuleConfig: TxtChapterRuleConfig? = nil,
        pdfMode: PDFRenderMode = .document,
        comicDirection: ComicReadingDirection? = nil,
        comicFitMode: ComicFitMode? = nil,
        comicAutoCrop: Bool? = nil,
        comicSplitDoublePage: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.originalTitle = originalTitle
        self.format = format
        self.relativePath = relativePath
        self.coverImageName = coverImageName
        self.chaptersRelativePath = chaptersRelativePath
        self.tags = tags
        self.note = note
        self.seriesId = seriesId
        self.seriesOrder = seriesOrder
        self.fileSize = fileSize
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.isFavorite = isFavorite
        self.isPinned = isPinned
        self.progress = progress
        self.currentChapterIndex = currentChapterIndex
        self.currentCharOffset = currentCharOffset
        self.currentPageIndex = currentPageIndex
        self.totalUnits = totalUnits
        self.txtEncodingRaw = txtEncodingRaw
        self.txtRuleConfig = txtRuleConfig
        self.pdfMode = pdfMode
        self.comicDirection = comicDirection
        self.comicFitMode = comicFitMode
        self.comicAutoCrop = comicAutoCrop
        self.comicSplitDoublePage = comicSplitDoublePage
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case author
        case originalTitle
        case format
        case relativePath
        case coverImageName
        case chaptersRelativePath
        case tags
        case note
        case seriesId
        case seriesOrder
        case fileSize
        case addedAt
        case lastOpenedAt
        case isFavorite
        case isPinned
        case progress
        case currentChapterIndex
        case currentCharOffset
        case currentPageIndex
        case totalUnits
        case txtEncodingRaw
        case txtRuleConfig
        case pdfMode
        case comicDirection
        case comicFitMode
        case comicAutoCrop
        case comicSplitDoublePage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        format = try c.decode(BookFormat.self, forKey: .format)
        relativePath = try c.decode(String.self, forKey: .relativePath)
        coverImageName = try c.decodeIfPresent(String.self, forKey: .coverImageName)
        chaptersRelativePath = try c.decodeIfPresent(String.self, forKey: .chaptersRelativePath)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        seriesId = try c.decodeIfPresent(UUID.self, forKey: .seriesId)
        seriesOrder = try c.decodeIfPresent(Int.self, forKey: .seriesOrder) ?? 0
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        currentChapterIndex = try c.decodeIfPresent(Int.self, forKey: .currentChapterIndex) ?? 0
        currentCharOffset = try c.decodeIfPresent(Int.self, forKey: .currentCharOffset) ?? 0
        currentPageIndex = try c.decodeIfPresent(Int.self, forKey: .currentPageIndex) ?? 0
        totalUnits = try c.decodeIfPresent(Int.self, forKey: .totalUnits) ?? 0
        txtEncodingRaw = try c.decodeIfPresent(UInt.self, forKey: .txtEncodingRaw)
        txtRuleConfig = try c.decodeIfPresent(TxtChapterRuleConfig.self, forKey: .txtRuleConfig)
        pdfMode = try c.decodeIfPresent(PDFRenderMode.self, forKey: .pdfMode) ?? .document
        comicDirection = try c.decodeIfPresent(ComicReadingDirection.self, forKey: .comicDirection)
        comicFitMode = try c.decodeIfPresent(ComicFitMode.self, forKey: .comicFitMode)
        comicAutoCrop = try c.decodeIfPresent(Bool.self, forKey: .comicAutoCrop)
        comicSplitDoublePage = try c.decodeIfPresent(Bool.self, forKey: .comicSplitDoublePage)
    }

    var formattedProgress: String {
        let clamped = max(0.0, min(1.0, progress)) * 100.0
        return String(format: "%.2f%%", clamped)
    }

    var isComicExperience: Bool {
        format.isComicArchive || (format == .pdf && pdfMode == .comic)
    }

    var effectiveCategory: BookCategory {
        if format == .pdf {
            return .pdf
        }
        return format.isComicArchive ? .comic : .novel
    }

    var formatDisplayBadge: String {
        if format == .pdf {
            return pdfMode == .comic ? "PDF漫" : "PDF"
        }
        return format.displayName
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}
