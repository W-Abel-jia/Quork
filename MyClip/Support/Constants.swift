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

    /// 去重时间窗口（秒）
    static let dedupWindow: TimeInterval = 0.5

    /// 剪贴板轮询间隔（秒）：用户活跃 / 空闲 / 长时间无输入
    static let pollIntervalActive: TimeInterval = 0.6
    static let pollIntervalIdle: TimeInterval = 2.0
    static let pollIntervalDeepIdle: TimeInterval = 5.0

    /// 搜索防抖间隔（秒）
    static let searchDebounce: TimeInterval = 0.3

    /// 敏感 App bundle id 黑名单：这些 App 的复制内容（如密码）不记录到历史。
    /// 用 bundleIdentifier（locale 无关）判定，匹配 frontmostApplication.bundleIdentifier。
    static let sensitiveAppBundleIDs: Set<String> = [
        "com.agilebits.onepassword-osx",      // 1Password
        "com.agilebits.onepassword7",          // 1Password 7（旧版）
        "com.bitwarden.desktop",              // Bitwarden
        "com.enpass.osx",                     // Enpass
        "com.stickypassword.stickypassword",  // Sticky Password
        "mobi.lockward.app",                  // 1Password Passwords 适配变体
        "com.apple.KeychainAccess",           // 钥匙串访问
    ]

    /// 首次启动同意 UserDefaults 键
    static let clipboardConsentKey = "clipboardConsentGiven"

    /// 连续复制合并分隔符 UserDefaults 键
    static let mergeSeparatorKey = "mergeSeparator"
    static let defaultMergeSeparator = "\n"

    /// 分隔符预设选项（标签, 实际字符串）
    static let mergeSeparatorPresets: [(String, String)] = [
        ("换行", "\n"),
        ("空行", "\n\n"),
        ("空格", " "),
        ("逗号", ", "),
        ("制表符", "\t"),
    ]
}
