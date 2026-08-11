import AppKit

/// 复制/剪切成功提示音（使用 macOS 系统自带音效）
///
/// 通过 `UserDefaults` 持久化开关与音效名称，与项目现有设置存储方式一致。
/// `NSSound` 实例在这里强引用缓存：直接对临时 `NSSound(named:)` 调 `play()` 时，
/// ARC 会立即释放实例导致播放被截断（无声）；复用实例时上次未播完又会触发
/// "Already playing" 并丢弃本次播放。因此缓存实例 + 播前 stop 重来。
enum SoundFeedback {
    static let enabledKey = "soundEnabled"
    static let soundNameKey = "soundName"
    static let defaultSound = "Tink"

    /// macOS 系统自带提示音名称（/System/Library/Sounds）
    static let systemSoundNames: [String] = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass",
        "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    /// 已加载的音效实例缓存（仅在主线程访问）
    private static var cache: [String: NSSound] = [:]

    /// 按 UserDefaults 设置播放成功提示音。
    /// 未写入过开关时默认开启；未写入过音效名时默认 Tink。
    static func playSuccess() {
        let d = UserDefaults.standard
        let enabled = (d.object(forKey: enabledKey) as? Bool) ?? true
        guard enabled else { return }
        play(d.string(forKey: soundNameKey) ?? defaultSound)
    }

    /// 试听指定音效（设置页预览用，不受开关影响）。
    static func preview(_ name: String) {
        play(name)
    }

    // MARK: - 内部

    /// NSSound 非线程安全，统一切到主线程播放
    private static func play(_ name: String) {
        if Thread.isMainThread {
            performPlay(name)
        } else {
            DispatchQueue.main.async { performPlay(name) }
        }
    }

    private static func performPlay(_ name: String) {
        let sound: NSSound?
        if let cached = cache[name] {
            sound = cached
        } else {
            sound = NSSound(named: name) ?? NSSound(named: defaultSound)
            if let sound { cache[name] = sound }
        }
        guard let sound else { return }

        // 高频复制时上次可能未播完：stop 后重播，保证本次触发一定有声音，
        // 同时避免 "Already playing" 警告刷屏
        if sound.isPlaying { sound.stop() }
        sound.play()
    }
}
