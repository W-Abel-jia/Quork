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

    /// 开始轮询监听权限变化（用户去系统设置授权后自动感知）
    func startMonitoring() {
        checkTimer?.invalidate()
        checkTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.refresh()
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
}
