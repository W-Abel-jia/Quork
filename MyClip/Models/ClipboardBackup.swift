import Foundation

/// JSON 备份文件结构（version = 1）
struct ClipboardBackupFile: Codable {
    static let formatIdentifier = "com.quork.backup"
    static let currentVersion = 1

    let format: String
    let version: Int
    let exportedAt: Date
    let items: [ClipboardBackupItem]
    /// 仅全量备份包含快捷回复；多选导出为 nil
    let snippets: [ClipSnippet]?
}

struct ClipboardBackupItem: Codable {
    let id: String
    let content: String
    let type: ClipboardItemType
    let timestamp: Date
    let preview: String
    let isFavorite: Bool
    let contentHash: String
    let appSource: String?
    let rtfDataBase64: String?
    let imageDataBase64: String?
}
