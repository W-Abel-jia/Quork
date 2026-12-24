import Foundation
import GRDB

/// 剪贴板记录模型，对应 SQLite items 表
struct ClipboardItem: Identifiable, Codable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "items"

    var id: String
    var content: String
    var type: ClipboardItemType
    var timestamp: Date
    var dataPath: String?
    var preview: String
    var isFavorite: Bool
    var contentHash: String
    var appSource: String?
    /// RTF 富文本数据（仅"保留富文本格式"开关开启且复制内容含格式时写入；随记录删除自动清理）
    var rtfData: Data? = nil

    // MARK: - GRDB 列映射

    enum Columns: String, ColumnExpression {
        case id
        case content
        case type
        case timestamp
        case dataPath = "data_path"
        case preview
        case isFavorite = "is_favorite"
        case contentHash = "hash"
        case appSource = "app_source"
        case rtfData = "rtf_data"
    }

    // MARK: - 持久化键映射（显式下划线列名）

    enum CodingKeys: String, CodingKey {
        case id, content, type, timestamp
        case dataPath = "data_path"
        case preview
        case isFavorite = "is_favorite"
        case contentHash = "hash"
        case appSource = "app_source"
        case rtfData = "rtf_data"
    }
}

// MARK: - 便利构造

extension ClipboardItem {
    /// 是否为文本类条目（文本/链接/代码）
    var isTextual: Bool {
        type == .text || type == .link || type == .code
    }

    /// 由正文生成单行预览（换行拉平为空格并截断到 200 字）
    static func makePreview(from text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\n", with: " ")
        let trimmed = normalized.trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(200))
    }

    /// 原地更新文本内容（用于连续复制合并）
    mutating func updateText(_ text: String, rtfData: Data? = nil, timestamp: Date = Date()) {
        content = text
        type = .detect(from: text)
        preview = Self.makePreview(from: text)
        contentHash = Self.hash(of: text)
        self.rtfData = rtfData
        self.timestamp = timestamp
        dataPath = nil
    }

    /// 从文本创建
    init(text: String, rtfData: Data? = nil, timestamp: Date = Date(), appSource: String? = nil) {
        // preview 把换行符拉平为空格，便于单行显示；content 保留原始换行，复制时恢复
        self.id = UUID().uuidString
        self.content = text
        self.type = .detect(from: text)
        self.timestamp = timestamp
        self.dataPath = nil
        self.preview = Self.makePreview(from: text)
        self.isFavorite = false
        self.contentHash = ClipboardItem.hash(of: text)
        self.appSource = appSource
        self.rtfData = rtfData
    }

    /// 从图片创建（dataPath 指向磁盘文件）
    init(imageDataPath: String, preview: String, timestamp: Date = Date(), appSource: String? = nil) {
        self.id = UUID().uuidString
        self.content = imageDataPath
        self.type = .image
        self.timestamp = timestamp
        self.dataPath = imageDataPath
        self.preview = preview
        self.isFavorite = false
        self.contentHash = imageDataPath
        self.appSource = appSource
    }

    /// 从文件 URL 创建（type = .file）
    init(fileURL: URL, timestamp: Date = Date(), appSource: String? = nil) {
        self.id = UUID().uuidString
        self.content = fileURL.path
        self.type = .file
        self.timestamp = timestamp
        self.dataPath = fileURL.path
        self.preview = fileURL.lastPathComponent
        self.isFavorite = false
        self.contentHash = fileURL.path
        self.appSource = appSource
    }

    /// 内容哈希（用于去重）
    static func hash(of text: String) -> String {
        // 简单哈希：截断后 SHA256 太重，用 FNV-1a 够用
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
