import Foundation

enum FeedbackCategory: String, Codable, CaseIterable, Identifiable {
    case bookshelf = "书架"
    case novel = "小说"
    case comic = "漫画"
    case other = "其他"

    var id: String { rawValue }
}

struct UserFeedbackItem: Identifiable, Codable, Hashable {
    let id: UUID
    var category: FeedbackCategory
    var content: String
    var isResolved: Bool
    var createdAt: Date

    init(
        id: UUID = UUID(),
        category: FeedbackCategory = .other,
        content: String,
        isResolved: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.content = content
        self.isResolved = isResolved
        self.createdAt = createdAt
    }
}
