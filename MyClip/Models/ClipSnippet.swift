import Foundation
import GRDB

/// 快捷回复模板模型
struct ClipSnippet: Identifiable, Codable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "snippets"

    var id: String
    var title: String
    var content: String
    var category: String?
    var sortIndex: Int
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, title, content, category
        case sortIndex = "sort_index"
        case createdAt = "created_at"
    }
}

extension ClipSnippet {
    init(title: String, content: String, category: String? = nil) {
        self.id = UUID().uuidString
        self.title = title
        self.content = content
        self.category = category
        self.sortIndex = 0
        self.createdAt = Date()
    }

    /// 单行预览（去掉换行）
    var preview: String {
        content.replacingOccurrences(of: "\n", with: " ")
    }
}
