import Foundation

/// 剪贴板内容类型
enum ClipboardItemType: String, Codable, CaseIterable {
    case text
    case image
    case file
    case link
    case code

    /// SF Symbol 图标
    var iconName: String {
        switch self {
        case .text:  return "doc.text"
        case .image: return "photo"
        case .file:  return "doc"
        case .link:  return "link"
        case .code:  return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// 侧栏显示名
    var displayName: String {
        switch self {
        case .text:  return "文本"
        case .image: return "图片"
        case .file:  return "文件"
        case .link:  return "链接"
        case .code:  return "代码"
        }
    }

    /// 简单判断是否为链接
    static func detect(from content: String) -> ClipboardItemType {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return .link
        }
        return .text
    }
}
