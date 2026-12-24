import AppKit
import CoreGraphics
import ApplicationServices

/// 访达剪切管理器
///
/// 通过 CGEventTap 无缝接管 Finder 内的 ⌘X / ⌘V：
/// - Finder 是前台时按 ⌘X：读取当前选中文件到内存（不写入 Quork 历史记录）
/// - Finder 是前台时按 ⌘V：若有剪切中的文件，移动到 Finder 当前打开的目录，
///   然后清空暂存；否则不拦截，正常复制粘贴
/// - 不在前台 Finder 时：不拦截任何事件
///
/// 线程模型（关键）：event tap 挂在**专用后台线程的 runloop** 上，而不是主 runloop。
/// 之前 tap 在主 runloop：主线程一旦被其他工作堵住（剪贴板入库、UI、GRDB），
/// tap 回调无法执行，macOS HID 事件分发被整体拖住——表现为全系统键鼠卡死。
/// 现在回调在 tap 线程上运行，该线程只服务这一个 runloop，永远能及时返回。
/// 注意：⌘X/⌘V 的吞/放决策必须在回调返回前做出（按键放行后无法撤销），
/// 所以回调内仍会同步执行 Finder 前台判断 / AX 焦点查询 / AppleScript 选区读取；
/// 这些耗时不受主线程状态影响，最坏情况只影响 Finder 前台时的这一次按键。
final class FinderCutManager {

    /// 保护所有可变状态（回调在 tap 线程，start/stop 在主线程）
    private let lock = NSLock()

    /// 当前剪切中的文件 URL（按 ⌘X 时写入，按 ⌘V 时消费）
    private var cutFiles: [URL] = []
    private var operationInProgress = false

    /// CGEventTap 引用（停止/重启时用）
    private var eventTap: CFMachPort?

    /// 当前 tap source
    private var runLoopSource: CFRunLoopSource?

    /// tap 专用线程与其 runloop
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?

    /// 生命周期与自动重启去重
    private var lifecycleGeneration = 0
    private var restartScheduled = false
    private var timeoutCount = 0

    private let selectionScriptLock = NSLock()
    private let insertionScriptLock = NSLock()
    private var selectionScript: NSAppleScript?
    private var insertionScript: NSAppleScript?

    private var _isRunning = false

    /// 是否已安装 event tap（线程安全读取）
    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isRunning
    }

    init() {}

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - 启停（主线程调用）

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

        // AppDelegate 持有 manager 整个生命周期，不需要 retain
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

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

        // 起专用线程跑 runloop：tap 回调在该线程执行，与主线程解耦
        let ready = DispatchSemaphore(value: 0)
        var threadRunLoop: CFRunLoop?
        let thread = Thread {
            threadRunLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "com.quork.finder-cut-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()

        guard let rl = threadRunLoop, let src else {
            AppLog.app.error("FinderCut：tap 线程启动失败")
            CFMachPortInvalidate(port)
            return
        }

        CFRunLoopAddSource(rl, src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        withLock {
            self.eventTap = port
            self.runLoopSource = src
            self.tapThread = thread
            self.tapRunLoop = rl
            self._isRunning = true
        }

        AppLog.app.info("FinderCut 已启动（后台 tap 线程）：Finder 内 ⌘X 剪切 / ⌘V 粘贴为移动")
    }

    /// 停止监听
    func stop() {
        let (source, rl, tap) = withLock {
            lifecycleGeneration += 1
            restartScheduled = false
            timeoutCount = 0
            _isRunning = false
            operationInProgress = false
            cutFiles.removeAll()
            let s = runLoopSource
            let r = tapRunLoop
            let t = eventTap
            runLoopSource = nil
            tapRunLoop = nil
            tapThread = nil
            eventTap = nil
            return (s, r, t)
        }

        if let source, let rl {
            CFRunLoopRemoveSource(rl, source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl {
            CFRunLoopStop(rl)   // tap 线程随 runloop 退出而结束
        }
    }

    // MARK: - 事件处理（tap 线程上调用）

    /// CGEventTap 回调（运行在 tap 线程的 run loop 上）
    nonisolated func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // tap 被系统暂停时 (timeout / 用户输入切换) 延迟恢复，避免日志风暴
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            scheduleTapReenable(reason: type == .tapDisabledByTimeout ? "timeout" : "userInput")
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags

        // 只关心 Cmd 组合
        guard flags.contains(.maskCommand) else {
            return Unmanaged.passUnretained(event)
        }

        // X (keyCode=7) 和 V (keyCode=9)
        let isXKey = keyCode == 7
        let isVKey = keyCode == 9
        guard isXKey || isVKey else {
            return Unmanaged.passUnretained(event)
        }

        // 吞/放决策必须同步做出；processFinderEvent 内部全部走锁，线程安全
        let shouldSwallow = processFinderEvent(isX: isXKey)
        return shouldSwallow ? nil : Unmanaged.passUnretained(event)
    }

    /// tap 暂停后的延迟自动恢复（去重 + 退避 + 生命周期校验）
    private func scheduleTapReenable(reason: String) {
        let count = withLock { () -> Int? in
            guard _isRunning, !restartScheduled else { return nil }
            restartScheduled = true
            timeoutCount += 1
            return timeoutCount
        }
        guard let count else { return }

        let delay = min(Double(count), 5.0)
        AppLog.app.warning("FinderCut: tap 被系统暂停（\(reason)），将在 \(Int(delay)) 秒后恢复")
        enqueueReenableAttempt(after: delay)
    }

    /// 执行恢复（可递归推迟：安全输入期间系统会立刻再禁用 tap，硬 enable 只会形成
    /// "禁用→退避→启用→再禁用"的空转循环，还每次把 timeoutCount 再 +1 让退避永久饱和）
    private func enqueueReenableAttempt(after delay: TimeInterval) {
        let gen = withLock { lifecycleGeneration }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            // 安全输入（密码框/API Key）期间不做 enable，固定 2s 后再看。
            // 推迟不加计数、不动 restartScheduled，退出循环要靠安全输入结束
            if SecureInput.isEnabled {
                self.enqueueReenableAttempt(after: 2.0)
                return
            }
            let tap = self.withLock { () -> CFMachPort? in
                guard self._isRunning, self.lifecycleGeneration == gen else { return nil }
                self.restartScheduled = false
                return self.eventTap
            }
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                // 恢复成功即清零退避计数，避免 delay 永久饱和在 5 秒上限
                self.withLock { self.timeoutCount = 0 }
                AppLog.app.info("FinderCut: tap 已恢复")
            }
        }
    }

    // MARK: - 业务逻辑（tap 线程上调用，状态访问全部走锁）

    private func processFinderEvent(isX: Bool) -> Bool {
        // 仅 Finder 是前台时介入
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == "com.apple.finder" else {
            // 离开 Finder 时清空暂存
            if !isX {
                withLock { cutFiles.removeAll() }
            }
            return false
        }

        // Finder 的重命名、搜索、前往文件夹等文本输入框也会让 Finder 前台。
        // 这些场景必须放行原生 Cmd+X/Cmd+V，不能误触发文件移动。
        if isFinderTextInputFocused() {
            return false
        }

        return isX ? handleCut() : handlePaste()
    }

    private func isFinderTextInputFocused() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        ) == .success,
              let focusedElement = focused else {
            return false
        }

        // AXUIElement 是 CoreFoundation 类型，AXUIElementCopyAttributeValue 成功时
        // 返回的一定是 AXUIElement，此处转换恒成功；AX API 本身线程安全。
        let focusedAXElement = focusedElement as! AXUIElement
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedAXElement,
            kAXRoleAttribute as CFString,
            &role
        ) == .success,
              let role = role as? String else {
            return false
        }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
    }

    /// ⌘X：收集 Finder 选中的文件
    private func handleCut() -> Bool {
        let files = readFinderSelection()
        if files.isEmpty {
            AppLog.app.debug("FinderCut: 没有选中文件，忽略 ⌘X")
            withLock { cutFiles.removeAll() }
            return false
        }
        withLock { cutFiles = files }
        AppLog.app.info("FinderCut: 已切下 \(files.count) 个文件")
        SoundFeedback.playSuccess()
        return true  // 吞掉 Finder 默认行为
    }

    /// ⌘V：若有剪切中的文件 → 移动到当前 Finder 目录，否则放行
    private func handlePaste() -> Bool {
        let decision = withLock { () -> [URL]? in
            guard !cutFiles.isEmpty else { return nil }       // 非剪切状态，放行
            guard !operationInProgress else { return [] }     // 移动进行中，吞掉防重复
            operationInProgress = true
            let files = cutFiles
            cutFiles.removeAll()
            return files
        }

        guard let filesToMove = decision else { return false }
        if filesToMove.isEmpty { return true }

        // 目标目录读取和文件移动放后台，回调里只保留"是否吞掉"的同步决策
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                guard let destDir = self.readFinderInsertionLocation() else {
                    throw NSError(domain: "FinderCut", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "无法读取 Finder 当前目录"])
                }
                let result = try self.moveFiles(filesToMove, to: destDir)
                self.withLock { self.operationInProgress = false }
                if result.failed.isEmpty {
                    AppLog.app.info("FinderCut: 已移动 \(result.succeeded.count) 个文件到 \(destDir.path)")
                } else {
                    AppLog.app.error("FinderCut: 移动完成但有 \(result.failed.count) 个文件失败")
                }
            } catch {
                self.withLock {
                    self.cutFiles = filesToMove
                    self.operationInProgress = false
                }
                AppLog.app.error("FinderCut: 移动失败 \(error.localizedDescription)，保留剪切状态")
            }
        }
        return true
    }

    // MARK: - AppleScript 读取 Finder 状态

    /// 读取 Finder 当前选中的文件 URL 列表
    private func readFinderSelection() -> [URL] {
        selectionScriptLock.lock()
        defer { selectionScriptLock.unlock() }
        if selectionScript == nil {
            selectionScript = NSAppleScript(source: """
            tell application "Finder"
                set theItems to selection
                set theList to {}
                repeat with anItem in theItems
                    set theList to theList & (get POSIX path of (anItem as alias))
                end repeat
                return theList
            end tell
            """)
        }
        guard let script = selectionScript else { return [] }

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
        insertionScriptLock.lock()
        defer { insertionScriptLock.unlock() }
        if insertionScript == nil {
            insertionScript = NSAppleScript(source: """
            tell application "Finder"
                try
                    return POSIX path of ((insertion location) as alias)
                on error
                    return POSIX path of ((target of front window) as alias)
                end try
            end tell
            """)
        }
        guard let script = insertionScript else { return nil }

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

    /// 用 FileManager 移动文件到目标目录，返回成功/失败汇总
    private func moveFiles(_ files: [URL], to destDir: URL) throws -> (succeeded: [URL], failed: [URL]) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: destDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSError(domain: "FinderCut", code: 1, userInfo: [NSLocalizedDescriptionKey: "目标不是目录"])
        }

        var succeeded: [URL] = []
        var failed: [URL] = []
        for file in files {
            if file.deletingLastPathComponent() == destDir {
                succeeded.append(file)
                continue
            }
            let destPath = uniqueDestPath(for: file, in: destDir)
            do {
                try fm.moveItem(at: file, to: destPath)
                succeeded.append(file)
            } catch {
                failed.append(file)
                AppLog.app.warning("FinderCut: 移动 \(file.lastPathComponent) 失败: \(error.localizedDescription)")
            }
        }
        return (succeeded, failed)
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
