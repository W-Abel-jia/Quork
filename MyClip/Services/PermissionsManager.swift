import AppKit
import ApplicationServices

/// 辅助功能（Accessibility）权限管理
final class PermissionsManager: ObservableObject {

    @Published private(set) var hasAccessibilityPermission: Bool = false

    private var checkTimer: Timer?

    init() {
        refresh()
    }

    /// 同步检查权限状态
    func refresh() {
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    /// 异步检查（带回调）
    func checkAsync(completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            // AXIsProcessTrustedWithOptions 传 nil 不弹窗，只检测
            let trusted = AXIsProcessTrusted()
            DispatchQueue.main.async {
                self.hasAccessibilityPermission = trusted
                completion(trusted)
            }
        }
    }

    /// 弹出系统授权引导（带提示框）
    func requestAccessibility() {
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        let trusted = AXIsProcessTrustedWithOptions(options)
        hasAccessibilityPermission = trusted

        if !trusted {
            AppLog.permission.warning("需要辅助功能权限，已弹出系统引导")
        }
    }

    /// 开始轮询监听权限变化（用户去系统设置授权后自动感知）。
    /// 已授权后立即自停——轮询只为等授权，不是常驻心跳。
    func startMonitoring() {
        checkTimer?.invalidate()
        checkTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.refresh()
            if self.hasAccessibilityPermission {
                self.stopMonitoring()
            }
        }
    }

    func stopMonitoring() {
        checkTimer?.invalidate()
        checkTimer = nil
    }

    /// 打开系统设置的辅助功能页面
    func openSystemAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    /// 清除本 App 的辅助功能授权记录。
    ///
    /// ad-hoc 签名下每次重新构建/重装，可执行文件的 cdhash 都会变，而系统里那条
    /// 授权记录绑的是旧 cdhash：系统设置里开关看着还是"已开启"，
    /// `AXIsProcessTrusted()` 却仍返回 false。手动取消勾选再勾选经常不刷新记录，
    /// 删掉旧记录重新申请才干净。（换 Developer ID 签名后签名稳定，此问题消失。）
    func resetAccessibilityGrant(completion: @escaping (Bool) -> Void) {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.quork.app"
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleID]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            var success = false
            do {
                try process.run()
                process.waitUntilExit()
                success = process.terminationStatus == 0
            } catch {
                AppLog.permission.error("tccutil 执行失败: \(error.localizedDescription)")
            }
            AppLog.permission.info("清除辅助功能授权记录: \(success ? "成功" : "失败")")
            DispatchQueue.main.async {
                self.refresh()
                completion(success)
            }
        }
    }

    /// 重启自身（清掉旧授权记录后，新进程才能拿到干净的信任状态）
    func relaunchApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: configuration) { _, error in
            if let error {
                AppLog.permission.error("重启失败: \(error.localizedDescription)")
                return
            }
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}
