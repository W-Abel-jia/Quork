import AppKit
import SwiftUI
import KeyboardShortcuts
import CoreGraphics
import ApplicationServices
import Sparkle

/// 应用代理：状态栏、窗口管理、依赖注入
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {

    /// 单例引用（供 SwiftUI 视图访问）
    static var shared: AppDelegate?

    // MARK: - 依赖（依赖注入，非单例）

    /// permissions 不依赖 store，提前初始化避免启动顺序问题
    private(set) var permissions = PermissionsManager()
    private(set) var store: ClipboardStore!
    private(set) var monitor: ClipboardMonitor!
    private(set) var hotkeyManager: HotkeyManager!
    private(set) var historyVM: HistoryViewModel!
    private(set) var snippetVM: SnippetViewModel!
    private(set) var finderCut: FinderCutManager!

    // MARK: - UI 组件

    private var statusItem: NSStatusItem!
    /// Sparkle 自动更新控制器（菜单"检查更新"和设置页按钮都走它）
    private var updaterController: SPUStandardUpdaterController!
    // panel / settingsWindow / previousApp 供 AppDelegate+Panel.swift / +Keyboard.swift
    // 扩展访问（private 是文件级作用域，跨文件扩展需 internal）
    var panel: NSPanel!
    var settingsWindow: NSWindow?
    var previousApp: NSRunningApplication?

    /// 打开外部窗口（系统设置等）时设为 true，跳过一次失焦自动隐藏
    var suppressAutoHide = false

    /// 面板最近一次弹出的时间：弹出后极短时间内的失焦不算"用户切走"，
    /// 用于防止密码框/安全输入等场景把刚显示的面板立刻收掉
    var panelShownAt: Date = .distantPast

    /// 截图取景模式（QUORK_DEMO_PANEL）：面板不因失焦自动隐藏，方便抓图
    var isDemoMode = false

    /// 失焦自动隐藏的延迟任务（可取消，焦点争夺场景防堆积）
    var autoHideWorkItem: DispatchWorkItem?

    // MARK: - 生命周期

    /// 数据库降级原因（nil = 正常）。供设置页/横幅展示
    private(set) var storeDegradationReason: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // 截图取景模式：面板不自动隐藏、不启动剪贴板监控（免得把当前剪贴板写进示例库）
        isDemoMode = ProcessInfo.processInfo.environment["QUORK_DEMO_PANEL"] != nil
        do {
            store = try ClipboardStore()
        } catch {
            // 不 fatalError：降级到内存库，本次会话功能可用但历史不落盘，
            // 用户起码还能用 Finder 剪切/快捷回复，并被明确告知发生了什么
            AppLog.app.fault("数据库初始化失败，进入降级模式: \(error.localizedDescription)")
            store = ClipboardStore.makeDegradedStore()
            storeDegradationReason = error.localizedDescription
        }

        monitor = ClipboardMonitor(store: store)
        historyVM = HistoryViewModel(store: store, monitor: monitor)
        snippetVM = SnippetViewModel(store: store)
        hotkeyManager = HotkeyManager()
        finderCut = FinderCutManager()
        // Sparkle：startingUpdater 开启后台定期检查（默认每天一次）
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        permissions.refresh()

        // 启动时按设置清理过期记录
        store.performStartupCleanup()
        // 运行期维护（每 6h / 每 1000 次插入）：菜单栏应用常年不重启，
        // 清理回收只在启动跑一次会让库随时间缓慢膨胀
        store.startPeriodicMaintenance()

        setupStatusBar()
        setupPanel()
        setupHotkey()

        // 数据库降级：启动完成后弹窗告知（runModal 会阻塞，放在 UI 就绪之后）
        if let reason = storeDegradationReason {
            showStoreDegradedAlert(reason: reason)
        }

        // 首次启动需取得"记录剪贴板"同意；拒绝则不启动监控（仍可用 Finder 剪切/热键等其余功能）
        if requestConsentIfNeeded() && !isDemoMode {
            startMonitoring()
        } else {
            AppLog.app.info("未启动剪贴板监控（未同意或处于截图模式）")
        }
        // 启动 Finder 剪切接管（需要 Accessibility 权限）
        // 权限可能尚未授予，监听权限变化自动启动
        startFinderCutWhenPermitted()

        // 右键"复制"：仅隐藏面板，回切焦点
        historyVM.onItemCopied = { [weak self] in
            DispatchQueue.main.async {
                self?.hidePanel()
            }
        }
        // 双击：隐藏面板 + 自动模拟 Cmd+V 粘贴到目标 App
        historyVM.onPasteRequested = { [weak self] in
            DispatchQueue.main.async {
                self?.hidePanelAndPaste()
            }
        }
        // 快捷回复：写入剪贴板 + 隐藏 + 自动粘贴
        snippetVM.onPasteRequested = { [weak self] content in
            guard let self = self else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(content, forType: .string)
                // 写完后对齐监控 lastChangeCount，避免误记（替代旧的 suppressNextCapture）
                self.monitor.absorbChangeCount()
                self.hidePanelAndPaste()
            }
        }

        historyVM.loadAll()

        // 常驻诊断：内存 footprint 周期上报 + 主线程看门狗，
        // 给"用久了变卡"留现场线索（截图模式不启动，保持日志干净）
        if !isDemoMode {
            RuntimeDiagnostics.start()
        }

        AppLog.app.info("Quork 启动完成")

        presentDemoStateIfRequested()
    }

    /// 官网/文档截图用的取景钩子：只在设置了 QUORK_DEMO_PANEL 环境变量时生效，
    /// 让 scripts/capture_screenshots.sh 能重复截出同样构图的图，不必手工摆窗口。
    /// 取值 history / snippets / preview / settings。
    private func presentDemoStateIfRequested() {
        guard let mode = ProcessInfo.processInfo.environment["QUORK_DEMO_PANEL"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            switch mode {
            case "settings":
                self.openSettings()
            case "snippets":
                self.showPanel(tab: .snippets)
            case "preview":
                self.showPanel(tab: .history)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.historyVM.selectedIndex = 0
                    self.historyVM.togglePreview()
                }
            default:
                self.showPanel(tab: .history)
            }
            // 截图要构图稳定：把窗口放到主屏幕中央，而不是跟着鼠标
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let screen = NSScreen.main else { return }
                for window in [self.panel as NSWindow?, self.settingsWindow].compactMap({ $0 })
                where window.isVisible {
                    let size = window.frame.size
                    window.setFrameOrigin(NSPoint(
                        x: screen.frame.midX - size.width / 2,
                        y: screen.frame.midY - size.height / 2))
                }
            }
        }
    }

    // MARK: - 首次启动同意

    /// LSUIElement 下 runModal 弹窗可能藏在其他 App 窗口后面：
    /// 先激活自己再把弹窗层级提到 modalPanel，保证用户看得见
    private func runModalForLSUIElement(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .modalPanel
        return alert.runModal()
    }

    /// 数据库初始化失败（已降级内存库）的告知弹窗
    private func showStoreDegradedAlert(reason: String) {
        let alert = NSAlert()
        alert.messageText = "历史数据库无法打开"
        alert.informativeText = """
        错误信息：\(reason)

        Quork 已进入临时模式：本次会话的复制记录、快捷回复都能正常使用，但不会保存到磁盘，重启后丢失。

        请重启 App 重试。若反复出现，数据库文件可能已损坏（位于 ~/Library/Application Support/MyClip/），可将其移走后重启。
        """
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "退出")
        alert.alertStyle = .critical

        let response = runModalForLSUIElement(alert)
        if response == .alertSecondButtonReturn {
            NSApp.terminate(nil)
        }
    }

    /// 首次启动请求"记录剪贴板"同意。已同意/已拒绝过则按 UserDefaults 直接返回。
    @discardableResult
    private func requestConsentIfNeeded() -> Bool {
        let key = AppConstants.clipboardConsentKey
        let alreadyGiven = UserDefaults.standard.bool(forKey: key)
        if alreadyGiven { return true }

        let alert = NSAlert()
        alert.messageText = "Quork 想记录你复制的内容"
        alert.informativeText = "Quork 将把你的复制/剪切内容（包括可能的敏感内容）保存到本地历史。\n\n敏感 App（如 1Password、Bitwarden、Enpass、钥匙串）与系统标记的机密内容会被自动跳过，不写入历史。\n\n你随时可以在「设置 → 声音提示」所在的设置页关闭或重新同意。确定开启记录？"
        alert.addButton(withTitle: "开启记录")
        alert.addButton(withTitle: "暂不开启")
        alert.alertStyle = .informational

        let response = runModalForLSUIElement(alert)
        let accepted = response == .alertFirstButtonReturn
        UserDefaults.standard.set(accepted, forKey: key)
        return accepted
    }

    func applicationWillTerminate(_ notification: Notification) {
        finderCut?.stop()
        finderCutRetryTimer?.invalidate()
        finderCutRetryTimer = nil
        monitor.stop()
        permissions.stopMonitoring()
    }

    // MARK: - 状态栏

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "doc.on.clipboard",
                accessibilityDescription: "Quork"
            )
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "打开 Quork", action: #selector(togglePanelAction), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Quork", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }

    /// 修复"系统设置里开关是开的，App 仍说没授权"：
    /// ad-hoc 签名重装后 cdhash 变了，旧授权记录对不上新副本。
    /// 删掉旧记录 → 重新弹系统申请 → 打开设置页 → 提示重启生效。
    @objc func repairAccessibilityPermission() {
        // 打开系统设置和弹窗期间不要让面板自动隐藏
        suppressAutoHide = true
        permissions.resetAccessibilityGrant { [weak self] _ in
            guard let self else { return }
            self.permissions.requestAccessibility()
            self.permissions.openSystemAccessibilitySettings()

            let alert = NSAlert()
            alert.messageText = "已清除旧的授权记录"
            alert.informativeText = """
            重装或更新后，系统里那条旧记录对应的是上一个版本的签名，所以开关看着是开的、App 仍然拿不到权限。

            请在刚打开的「隐私与安全性 → 辅助功能」列表里：
            1. 如果还能看到 Quork，先选中它按 − 删除；
            2. 再点 + 添加「应用程序」里的 Quork，并确认开关打开。

            完成后重启 Quork 即可生效。
            """
            alert.addButton(withTitle: "重启 Quork")
            alert.addButton(withTitle: "稍后手动重启")
            alert.alertStyle = .informational
            if self.runModalForLSUIElement(alert) == .alertFirstButtonReturn {
                self.permissions.relaunchApp()
            }
        }
    }

    @objc func openSettings() {
        // 打开设置时隐藏主面板（不需要 suppressAutoHide 了，因为主动隐藏）
        if panel.isVisible {
            hidePanel()
        }

        // 已存在则直接激活
        if let window = settingsWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // 创建独立设置窗口
        let hostingView = NSHostingView(
            rootView: SettingsView()
                .environmentObject(permissions)
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Quork 设置"
        window.titlebarAppearsTransparent = false
        window.contentView = hostingView
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        self.settingsWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 热键

    private func setupHotkey() {
        hotkeyManager.registerToggle { [weak self] in
            DispatchQueue.main.async { self?.togglePanel(tab: .history) }
        }
        // 快捷回复热键：打开主面板并切到快捷回复 Tab（独立面板已并入主面板）
        hotkeyManager.registerSnippetToggle { [weak self] in
            DispatchQueue.main.async { self?.togglePanel(tab: .snippets) }
        }
    }

    // MARK: - 监控启动

    private func startMonitoring() {
        monitor.start()
        permissions.startMonitoring()
        // 不自动弹系统授权框，由 MainWindow banner 引导用户主动点击
    }

    /// 权限拿到后自动启动 FinderCut
    private var finderCutRetryTimer: Timer?
    private var finderCutRetryCount = 0

    private func startFinderCutWhenPermitted() {
        if finderCut.isRunning { return }
        if AXIsProcessTrusted() {
            finderCut.start()
            finderCutRetryTimer?.invalidate()
            finderCutRetryTimer = nil
            return
        }

        // 首次启动时主动弹一次系统授权引导（不会重复弹）
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options)

        // 未授权期间退避轮询（3s → 6s → 12s → …60s 封顶），授权成功即停。
        // 旧实现固定 3 秒轮询且永远不停，与应用生命周期等长
        finderCutRetryCount = 0
        scheduleFinderCutRetry(interval: 3.0)
    }

    private func scheduleFinderCutRetry(interval: TimeInterval) {
        finderCutRetryTimer?.invalidate()
        finderCutRetryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXIsProcessTrusted() {
                    self.finderCut.start()
                    self.finderCutRetryTimer = nil
                    AppLog.app.info("FinderCut 已在权限授予后自动启动")
                } else {
                    self.finderCutRetryCount += 1
                    let next = min(3.0 * pow(2.0, Double(self.finderCutRetryCount)), 60.0)
                    self.scheduleFinderCutRetry(interval: next)
                }
            }
        }
    }
}
