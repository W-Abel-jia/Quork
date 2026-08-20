import SwiftUI
import KeyboardShortcuts
import ServiceManagement

@main
struct QuorkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // 设置窗口由 AppDelegate.openSettings() 独立管理（LSUIElement app 下 Settings scene 行为不稳定）
        Settings { EmptyView() }
    }
}

/// 设置页
struct SettingsView: View {
    @EnvironmentObject var permissions: PermissionsManager
    @FocusState private var focusedField: Field?

    enum Field { case maxItems, autoCleanup }

    @AppStorage("maxItems") private var maxItems = 500
    @AppStorage("autoCleanupDays") private var autoCleanupDays = 30
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("soundEnabled") private var soundEnabled = true
    @AppStorage("soundName") private var soundName = "Tink"
    @AppStorage("trimWhitespaceOnCopy") private var trimWhitespaceOnCopy = false
    @AppStorage("preserveRichText") private var preserveRichText = false

    @State private var maxItemsInput: String = ""
    @State private var autoCleanupInput: String = ""

    var body: some View {
        Form {
            Section("快捷键") {
                HStack {
                    KeyboardShortcuts.Recorder("呼出主窗口", name: .toggleMainWindow)
                    Button("重置") {
                        KeyboardShortcuts.reset(.toggleMainWindow)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
                HStack {
                    KeyboardShortcuts.Recorder("快捷回复面板", name: .toggleSnippetPanel)
                    Button("重置") {
                        KeyboardShortcuts.reset(.toggleSnippetPanel)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
            }
            Section("存储") {
                HStack {
                    Text("最大记录数")
                    Spacer()
                    TextField("", text: $maxItemsInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .focused($focusedField, equals: .maxItems)
                        .onAppear { maxItemsInput = "\(maxItems)" }
                        .onSubmit {
                            if let v = Int(maxItemsInput), (50...5000).contains(v) {
                                maxItems = v
                            } else {
                                maxItemsInput = "\(maxItems)"
                            }
                            focusedField = nil
                        }
                    Text("条")
                        .foregroundStyle(.secondary)
                    Stepper("", value: $maxItems, in: 50...5000, step: 50)
                        .labelsHidden()
                        .onChange(of: maxItems) { v in
                            maxItemsInput = "\(v)"
                        }
                }
                HStack {
                    Text("自动清理")
                    Spacer()
                    TextField("", text: $autoCleanupInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .focused($focusedField, equals: .autoCleanup)
                        .onAppear { autoCleanupInput = autoCleanupDays == 0 ? "" : "\(autoCleanupDays)" }
                        .onSubmit {
                            if let v = Int(autoCleanupInput), (0...365).contains(v) {
                                autoCleanupDays = v
                            } else {
                                autoCleanupInput = autoCleanupDays == 0 ? "" : "\(autoCleanupDays)"
                            }
                            focusedField = nil
                        }
                    Text("天")
                        .foregroundStyle(.secondary)
                    Stepper("", value: $autoCleanupDays, in: 0...365, step: 1)
                        .labelsHidden()
                        .onChange(of: autoCleanupDays) { v in
                            autoCleanupInput = v == 0 ? "" : "\(v)"
                        }
                }
                Text(autoCleanupDays == 0 ? "不会自动清理记录" : "超过 \(autoCleanupDays) 天的非收藏记录会在启动时清理")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Section("通用") {
                Toggle("开机启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { on in
                        updateLaunchAtLogin(on)
                    }
                Toggle("复制历史时去除首尾空白", isOn: $trimWhitespaceOnCopy)
                Toggle("保留富文本格式（字体、颜色）", isOn: $preserveRichText)
                Text(preserveRichText
                     ? "已开启：复制时同时记录格式，粘贴到 Pages/Word 等会还原字体颜色；只收纯文本的应用不受影响"
                     : "默认只保存纯文本，粘贴永不携带字体/颜色等格式")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Section("声音提示") {
                Toggle("复制/剪切成功时播放提示音", isOn: $soundEnabled)
                HStack {
                    Picker("提示音", selection: $soundName) {
                        ForEach(SoundFeedback.systemSoundNames, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(!soundEnabled)
                    Spacer()
                    Button("试听") {
                        SoundFeedback.preview(soundName)
                    }
                    .disabled(!soundEnabled)
                }
                Text("使用 macOS 系统自带提示音")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Section("辅助功能权限") {
                HStack {
                    Circle()
                        .fill(permissions.hasAccessibilityPermission ? .green : .orange)
                        .frame(width: 8, height: 8)
                    Text(permissions.hasAccessibilityPermission ? "已授权" : "未授权")
                    Spacer()
                    if !permissions.hasAccessibilityPermission {
                        Button("去授权") {
                            permissions.openSystemAccessibilitySettings()
                        }
                    }
                }
                Text("用于全局热键和自动粘贴功能")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Section("关于") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("0.1.0")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("更新")
                    Spacer()
                    Button("检查更新…") {
                        AppDelegate.shared?.checkForUpdates()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 520)
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    // 点击空白区域失焦输入框
                    focusedField = nil
                    // 强制让窗口放弃第一响应者
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
        )
    }

    private func updateLaunchAtLogin(_ on: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if on {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                AppLog.app.error("开机启动设置失败: \(error.localizedDescription)")
            }
        }
    }
}