import AppKit
import ApplicationServices
import Security

/// 辅助功能（Accessibility）权限管理
final class PermissionsManager: ObservableObject {

    @Published private(set) var hasAccessibilityPermission: Bool = false

    private var checkTimer: Timer?
    private var lastPromptDate: Date = .distantPast

    private enum Keys {
        static let everGranted = "accessibilityEverGranted"
        static let requestedBefore = "accessibilityRequestedBefore"
        static let autoRepairedCDHash = "accessibilityAutoRepairedCDHash"
    }

    init() {
        refresh()
    }

    /// 同步检查权限状态
    func refresh() {
        let trusted = AXIsProcessTrusted()
        if trusted, !UserDefaults.standard.bool(forKey: Keys.everGranted) {
            UserDefaults.standard.set(true, forKey: Keys.everGranted)
        }
        if hasAccessibilityPermission != trusted { hasAccessibilityPermission = trusted }
    }

    /// 异步检查（带回调）
    func checkAsync(completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            // AXIsProcessTrustedWithOptions 传 nil 不弹窗，只检测
            let trusted = AXIsProcessTrusted()
            DispatchQueue.main.async {
                if self.hasAccessibilityPermission != trusted { self.hasAccessibilityPermission = trusted }
                completion(trusted)
            }
        }
    }

    /// 弹出系统授权引导（带提示框）。
    /// 同一轮点击只弹一次：10 秒内的重复触发会被合并，避免叠加多个系统弹窗。
    @discardableResult
    func requestAccessibility(force: Bool = false) -> Bool {
        refresh()
        guard !hasAccessibilityPermission else { return false }
        let now = Date()
        guard force || now.timeIntervalSince(lastPromptDate) >= 10 else { return false }
        lastPromptDate = now
        UserDefaults.standard.set(true, forKey: Keys.requestedBefore)

        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        let trusted = AXIsProcessTrustedWithOptions(options)
        if hasAccessibilityPermission != trusted { hasAccessibilityPermission = trusted }
        startMonitoring()
        if !trusted {
            AppLog.permission.warning("需要辅助功能权限，已弹出系统引导")
        }
        return !trusted
    }

    /// 开始轮询监听权限变化（用户去系统设置授权后自动感知）。
    /// 已授权后立即自停——轮询只为等授权，不是常驻心跳。
    func startMonitoring() {
        guard !hasAccessibilityPermission else { return }
        checkTimer?.invalidate()
        checkTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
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

    /// 安装/更新后自动修复失效授权（无「修复」按钮，也不弹额外说明框）：
    /// - 当前已授权：只记录标记，绝不重置系统里有效的授权；
    /// - 从未授权过（全新安装）：不打扰，由用户点横幅「去授权」触发唯一一次系统申请；
    /// - 曾经授权过、现在失效（重装/覆盖安装后旧 TCC 记录不匹配）且当前二进制尚未自动处理过：
    ///   自动 tccutil reset 清掉旧记录 + 弹唯一一次系统申请（会把 Quork 写进辅助功能列表）。
    ///   同一二进制只自动跑一次，失败也不会每次启动反复弹窗。
    func autoRepairStaleGrantIfNeeded(completion: @escaping (Bool) -> Void) {
        refresh()
        let defaults = UserDefaults.standard
        guard !hasAccessibilityPermission else {
            defaults.removeObject(forKey: Keys.autoRepairedCDHash)
            completion(false)
            return
        }
        guard defaults.bool(forKey: Keys.everGranted) || defaults.bool(forKey: Keys.requestedBefore) else {
            completion(false)
            return
        }
        let fingerprint = Self.currentBinaryFingerprint()
        guard defaults.string(forKey: Keys.autoRepairedCDHash) != fingerprint else {
            completion(false)
            return
        }
        defaults.set(fingerprint, forKey: Keys.autoRepairedCDHash)
        AppLog.permission.info("检测到失效的辅助功能授权，自动清除旧记录并重新申请")
        resetAccessibilityGrant { [weak self] _ in
            guard let self else { completion(false); return }
            self.requestAccessibility(force: true)
            completion(true)
        }
    }

    private static func currentBinaryFingerprint() -> String {
        var code: SecStaticCode?
        var rawInfo: CFDictionary?
        let url = Bundle.main.bundleURL as CFURL
        if SecStaticCodeCreateWithPath(url, [], &code) == errSecSuccess, let code,
           SecCodeCopySigningInformation(code, [], &rawInfo) == errSecSuccess,
           let dict = rawInfo as? [String: Any],
           let cdhash = dict[kSecCodeInfoUnique as String] as? Data {
            return cdhash.map { String(format: "%02x", $0) }.joined()
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: Bundle.main.executablePath ?? "")
        return "\(attrs?[.size] ?? 0)-\(attrs?[.modificationDate] ?? Date.distantPast)"
    }
}
