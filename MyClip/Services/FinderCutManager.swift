import AppKit
import CoreGraphics

/// 访达剪切管理器
///
/// 通过 CGEventTap 无缝接管 Finder 内的 ⌘X / ⌘V：
/// - Finder 是前台时按 ⌘X：读取当前选中文件到内存（不写入 MyClip 历史记录）
/// - Finder 是前台时按 ⌘V：若有剪切中的文件，移动到 Finder 当前打开的目录，
///   然后清空暂存；否则不拦截，正常复制粘贴
/// - 不在前台 Finder 时：不拦截任何事件
@MainActor
final class FinderCutManager {

    /// 当前剪切中的文件 URL（按 ⌘X 时写入，按 ⌘V 时消费）
    private var cutFiles: [URL] = []

    /// CGEventTap 引用（停止/重启时用）
    private var eventTap: CFMachPort?

    /// 当前 tap source
    private var runLoopSource: CFRunLoopSource?

    /// 是否已安装 event tap
    private(set) var isRunning = false

    init() {}

    // MARK: - 启停

    /// 启动 CGEventTap 监听键盘事件
    /// 需要辅助功能权限（Accessibility）
    func start() {
        guard !isRunning else { return }
        guard AXIsProcessTrusted() else {
            AppLog.app.warning("FinderCut 启动失败：缺少辅助功能权限")
            return
        }

        let eventMask = (1 << CGEventType.keyDown.rawValue)
                            | (1 << CGEventType.flagsChanged.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
            let manager = Unmanaged<FinderCutManager>.fromOpaque(userInfo).takeUnretainedValue()
            return manager.handleEvent(type: type, event: event)
        }

        let userInfo = Unmanaged.passRetained(self).toOpaque()

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: callback,
            userInfo: userInfo
        ) else {
            AppLog.app.error("FinderCut：CGEventTapCreate 失败，可能权限不足")
            return
        }

        let src = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        self.eventTap = port
        self.runLoopSource = src
        self.isRunning = true

        AppLog.app.info("FinderCut 已启动：Finder 内 ⌘X 剪切 / ⌘V 粘贴为移动")
    }

    /// 停止监听
    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        isRunning = false
        cutFiles.removeAll()
    }

    // MARK: - 事件处理

    /// CGEventTap 回调（运行在 main run loop 上）
    nonisolated func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // tap 被系统暂停时 (timeout / 用户输入切换) 自动重启
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            AppLog.app.warning("FinderCut: tap 被系统暂停，自动重启")
            DispatchQueue.main.async { [weak self] in
                guard let self, let tap = self.eventTap else { return }
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passRetained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passRetained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags

        // 只关心 Cmd 组合
        guard flags.contains(.maskCommand) else {
            return Unmanaged.passRetained(event)
        }

        // X (keyCode=7) 和 V (keyCode=9)
        let isXKey = keyCode == 7
        let isVKey = keyCode == 9
        guard isXKey || isVKey else {
            return Unmanaged.passRetained(event)
        }

        // CGEventTap 在 main run loop 上回调，可以安全访问 MainActor
        return MainActor.assumeIsolated {
            let shouldSwallow = self.processFinderEvent(isX: isXKey)
            return shouldSwallow ? nil : Unmanaged.passRetained(event)
        }
    }

    // MARK: - 业务逻辑

    private func processFinderEvent(isX: Bool) -> Bool {
        // 仅 Finder 是前台时介入
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == "com.apple.finder" else {
            // 离开 Finder 时清空暂存
            if !isX { cutFiles.removeAll() }
            return false
        }

        return isX ? handleCut() : handlePaste()
    }

    /// ⌘X：收集 Finder 选中的文件
    private func handleCut() -> Bool {
        let files = readFinderSelection()
        if files.isEmpty {
            AppLog.app.debug("FinderCut: 没有选中文件，忽略 ⌘X")
            cutFiles.removeAll()
            return false
        }
        cutFiles = files
        AppLog.app.info("FinderCut: 已切下 \(files.count) 个文件")
        return true  // 吞掉 Finder 默认行为
    }

    /// ⌘V：若有剪切中的文件 → 移动到当前 Finder 目录，否则放行
    private func handlePaste() -> Bool {
        guard !cutFiles.isEmpty else {
            return false  // 不是剪切状态，正常粘贴
        }

        let filesToMove = cutFiles
        cutFiles.removeAll()

        guard let destDir = readFinderInsertionLocation() else {
            AppLog.app.error("FinderCut: 无法读取 Finder 当前目录")
            return true
        }

        do {
            try moveFiles(filesToMove, to: destDir)
            AppLog.app.info("FinderCut: 已移动 \(filesToMove.count) 个文件到 \(destDir.path)")
        } catch {
            AppLog.app.error("FinderCut: 移动失败 \(error.localizedDescription)")
        }
        return true
    }

    // MARK: - AppleScript 读取 Finder 状态

    /// 读取 Finder 当前选中的文件 URL 列表
    private func readFinderSelection() -> [URL] {
        let scriptSource = """
        tell application "Finder"
            set theItems to selection
            set theList to {}
            repeat with anItem in theItems
                set theList to theList & (get POSIX path of (anItem as alias))
            end repeat
            return theList
        end tell
        """

        guard let script = NSAppleScript(source: scriptSource) else { return [] }

        var errorInfo: NSDictionary?
        let result: NSAppleEventDescriptor? = script.executeAndReturnError(&errorInfo)

        if let error = errorInfo {
            AppLog.app.error("FinderCut selection 读取失败: \(error)")
            return []
        }

        let count = result?.numberOfItems ?? 0
        var urls: [URL] = []
        if count > 0 {
            for i in 1...count {
                let itemDesc: NSAppleEventDescriptor? = result?.atIndex(i)
                if let path = itemDesc?.stringValue {
                    urls.append(URL(fileURLWithPath: path))
                }
            }
        }
        return urls
    }

    /// 读取 Finder 前置窗口的插入位置（粘贴目标目录）
    private func readFinderInsertionLocation() -> URL? {
        let scriptSource = """
        tell application "Finder"
            try
                return POSIX path of ((insertion location) as alias)
            on error
                return POSIX path of ((target of front window) as alias)
            end try
        end tell
        """

        guard let script = NSAppleScript(source: scriptSource) else { return nil }

        var errorInfo: NSDictionary?
        let result: NSAppleEventDescriptor? = script.executeAndReturnError(&errorInfo)
        if let error = errorInfo {
            AppLog.app.error("FinderCut insertion location 读取失败: \(error)")
            return nil
        }
        guard let path = result?.stringValue else { return nil }
        return URL(fileURLWithPath: path)
    }

    // MARK: - 文件移动

    /// 用 FileManager 移动文件到目标目录
    private func moveFiles(_ files: [URL], to destDir: URL) throws {
        let fm = FileManager.default

        // 确保目标存在
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: destDir.path, isDirectory: &isDir) || !isDir.boolValue {
            AppLog.app.error("FinderCut: 目标不是目录 \(destDir.path)")
            return
        }

        for file in files {
            // 如果源就在目标目录内（同目录剪切再粘贴），跳过
            if file.deletingLastPathComponent() == destDir {
                continue
            }

            let destPath = uniqueDestPath(for: file, in: destDir)
            do {
                try fm.moveItem(at: file, to: destPath)
            } catch {
                AppLog.app.warning("FinderCut: 移动 \(file.lastPathComponent) 失败: \(error.localizedDescription)")
            }
        }
    }

    /// 在目标目录内为文件生成不冲突的目标路径
    private func uniqueDestPath(for file: URL, in destDir: URL) -> URL {
        let fm = FileManager.default
        let baseName = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension.isEmpty ? "" : "." + file.pathExtension

        var candidate = destDir.appendingPathComponent(file.lastPathComponent)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        var i = 2
        repeat {
            candidate = destDir.appendingPathComponent("\(baseName) \(i)\(ext)")
            i += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }
}