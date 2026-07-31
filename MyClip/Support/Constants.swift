import Foundation

enum AppConstants {
    /// 主窗口快捷键名
    static let toggleHotkeyName = "toggleMainWindow"

    /// 数据库文件名
    static let dbFileName = "myclip.sqlite"

    /// 图片/文件存储子目录
    static let dataFolderName = "data"

    /// 历史记录最大条数
    static let maxItems = 500

    /// 单条图片最大字节数（10MB）
    static let maxImageBytes = 10 * 1024 * 1024

    /// 监控间隔（秒）——按活跃度分档
    enum MonitorInterval {
        static let active: TimeInterval = 0.6
        static let inactive: TimeInterval = 2.0
        static let sleep: TimeInterval = 5.0
    }

    /// 去重时间窗口（秒）
    static let dedupWindow: TimeInterval = 0.5

    /// 搜索防抖间隔（秒）
    static let searchDebounce: TimeInterval = 0.3
}
