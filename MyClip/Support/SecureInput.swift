import Carbon.HIToolbox

/// 安全输入（Secure Event Input）状态查询。
///
/// 密码框、API Key 等敏感输入框获得焦点时，App 会调用 `EnableSecureEventInput()`，
/// 此时系统把键盘事件直接路由给该进程，并**拒绝投递合成按键**——这正是
/// "面板在密码/API Key 输入框里用不了"的根因：
///   1. 自动粘贴（合成 ⌘V）被系统丢弃，必须让用户手动 ⌘V；
///   2. 键盘焦点仍被密码框持有，面板拿不到 key window，
///      失焦自动隐藏会把刚弹出的面板立刻收掉（表象是"弹不出来"）。
/// 这是 macOS 的安全设计，不可绕过，只能识别并降级提示。
enum SecureInput {
    static var isEnabled: Bool {
        IsSecureEventInputEnabled()
    }
}
