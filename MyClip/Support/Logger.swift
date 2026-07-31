import Foundation
import os

/// 统一日志入口，基于 os.Logger
enum AppLog {
    private static let subsystem = "com.myclip.app"

    static let clipboard = Logger(subsystem: subsystem, category: "clipboard")
    static let store = Logger(subsystem: subsystem, category: "store")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let permission = Logger(subsystem: subsystem, category: "permission")
    static let ui = Logger(subsystem: subsystem, category: "ui")
    static let app = Logger(subsystem: subsystem, category: "app")
}
