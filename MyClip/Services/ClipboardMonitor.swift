import AppKit
import Combine

/// 剪贴板监控：DistributedNotification 快速通道 + changeCount 轮询双保险。
///
/// `com.apple.pasteboard.changed` 是非公开通知，经常丢甚至完全不发，
/// 因此必须靠轮询 `NSPasteboard.changeCount` 兜底（changeCount 查询开销极小）。
/// 轮询间隔按用户输入活跃程度自适应：活跃 0.6s / 空闲 2.0s / 长闲置 5.0s。
///
/// 关键性能设计：通知/轮询回调只做"派发"，整个处理管道（pasteboard 读取、
/// 图片解码、PNG 编码、写盘、数据库插入）都在串行 workQueue 上执行。
/// 之前这些重活全部在主线程同步执行：源 App 惰性提供数据时读 pasteboard 会
/// 阻塞主线程数秒，而 CGEventTap 又挂在主 runloop 上，直接拖住全系统 HID
/// 事件分发——表现为"按 ⌘C 后整台电脑卡死，过一会恢复"。
final class ClipboardMonitor: ObservableObject {

    @Published private(set) var isMonitoring = false

    private let store: ClipboardStore
    private var distributedObserver: NSObjectProtocol?
    private var pollTimer: Timer?

    /// 串行处理队列：所有 pasteboard 读取/图片处理/DB 写入都在这里执行
    private let workQueue = DispatchQueue(label: "com.quork.clipboard-monitor", qos: .utility)

    /// 保护 changeCount / generation / 去重状态。
    /// 派发与 absorbChangeCount 在主线程，处理管道在 workQueue，需要同步。
    private let stateLock = NSLock()
    private var changeTracker: ClipboardChangeTracker
    private var mergeSession = MergeCopySession()

    /// provider 暂不可用时的退避重试间隔（秒），最多 3 次
    private let retryDelays: [TimeInterval] = [0.05, 0.15, 0.3]

    init(store: ClipboardStore) {
        self.store = store
        self.changeTracker = ClipboardChangeTracker(changeCount: NSPasteboard.general.changeCount)
    }

    // MARK: - 启动 / 停止

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        stateLock.lock()
        changeTracker.advanceGeneration()
        stateLock.unlock()

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.pasteboard.changed"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.enqueueCheck()
        }

        scheduleNextPoll()

        AppLog.clipboard.info("剪贴板监控已启动（通知 + 轮询，后台处理）")
    }

    func stop() {
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedObserver = nil
        }
        pollTimer?.invalidate()
        pollTimer = nil
        stateLock.lock()
        changeTracker.advanceGeneration()   // 使已排队/重试中的任务失效
        mergeSession.stop()
        let mergeSnapshot = mergeSession.snapshot
        stateLock.unlock()
        isMonitoring = false
        postMergeSnapshot(mergeSnapshot)
        AppLog.clipboard.info("剪贴板监控已停止")
    }

    // MARK: - 连续复制合并控制

    func mergeCopySnapshot() -> MergeCopySnapshot {
        stateLock.lock(); defer { stateLock.unlock() }
        return mergeSession.snapshot
    }

    func toggleMergeMode() {
        stateLock.lock()
        if mergeSession.isActive {
            mergeSession.stop()
        } else {
            mergeSession.start()
        }
        let snapshot = mergeSession.snapshot
        stateLock.unlock()
        postMergeSnapshot(snapshot)
    }

    func resetMergeBuffer() {
        stateLock.lock()
        mergeSession.resetBuffer()
        let snapshot = mergeSession.snapshot
        stateLock.unlock()
        postMergeSnapshot(snapshot)
    }

    // MARK: - 轮询

    /// 每次触发后按当前活跃度重新调度下一轮，实现自适应间隔。
    /// Timer 回调只做 enqueueCheck（纳秒级），不做任何 pasteboard 读取。
    private func scheduleNextPoll() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: currentPollInterval(), repeats: false) { [weak self] _ in
            guard let self, self.isMonitoring else { return }
            self.enqueueCheck()
            self.scheduleNextPoll()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    /// 根据距上次用户输入的秒数选择轮询间隔。
    /// 注意：不能用 kCGAnyInputEventType(~0)，新版 macOS 上会在 CoreGraphics
    /// 内部做 -1→UInt32 转换时 fatal error，只能逐个查询具体事件类型取最小值。
    private func currentPollInterval() -> TimeInterval {
        let eventTypes: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]
        let idle = eventTypes
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? 0
        switch idle {
        case ..<300: return AppConstants.pollIntervalActive
        case ..<1800: return AppConstants.pollIntervalIdle
        default: return AppConstants.pollIntervalDeepIdle
        }
    }

    // MARK: - 抑制自身写入

    /// 在往剪贴板写入完成后调用，把 lastChangeCount 对齐到当前 changeCount，
    /// 避免 Quork 自己的写入（历史回填/快捷回复）被误记为历史。
    /// 主线程调用，必须同步生效——若改成异步入队，已排队的检查任务可能先跑、
    /// 把自身写入抢记为历史。
    func absorbChangeCount() {
        stateLock.lock()
        changeTracker.absorb(changeCount: NSPasteboard.general.changeCount)
        stateLock.unlock()
    }

    // MARK: - 派发与处理

    private func enqueueCheck() {
        stateLock.lock()
        let gen = changeTracker.generation
        stateLock.unlock()
        workQueue.async { [weak self] in
            self?.processPasteboard(retryAttempt: 0, generation: gen)
        }
    }

    /// 在 workQueue 上执行：读取当前 pasteboard，构造 item 并入库。
    /// 读取本身可能因源 App 惰性提供数据而耗时，这正是要移出主线程的原因。
    private func processPasteboard(retryAttempt: Int, generation gen: Int) {
        let pb = NSPasteboard.general
        let count = pb.changeCount

        stateLock.lock()
        let stale = changeTracker.isStale(changeCount: count, generation: gen)
        stateLock.unlock()
        guard !stale else { return }

        guard let item = buildItem(from: pb) else {
            // provider 暂不可用（通知先于数据到达）→ 后台队列上有界退避重试。
            // 明确忽略（机密内容/敏感 App/不支持类型）也会走到这里，多查几次
            // types 代价很低，且都在后台，不影响任何 UI。
            guard retryAttempt < retryDelays.count else {
                stateLock.lock()
                changeTracker.markHandled(changeCount: count, generation: gen)
                stateLock.unlock()
                AppLog.clipboard.debug("重试 \(retryAttempt) 次后仍无可用内容，放弃 changeCount=\(count)")
                return
            }
            let delay = retryDelays[retryAttempt]
            workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.processPasteboard(retryAttempt: retryAttempt + 1, generation: gen)
            }
            return
        }

        // 状态提交（去重判定 + lastChangeCount 对齐）在锁内原子完成，
        // 避免两个相同 changeCount 的排队任务重复入库。
        stateLock.lock()
        let shouldInsert = changeTracker.shouldInsert(
            hash: item.contentHash,
            changeCount: count,
            generation: gen,
            now: Date(),
            dedupWindow: AppConstants.dedupWindow
        )
        stateLock.unlock()
        guard shouldInsert else {
            AppLog.clipboard.debug("去重跳过: \(item.contentHash)")
            return
        }

        let mergeAction: MergeIngestAction
        if item.isTextual {
            let separator = UserDefaults.standard.string(forKey: AppConstants.mergeSeparatorKey)
                ?? AppConstants.defaultMergeSeparator
            stateLock.lock()
            mergeAction = mergeSession.ingest(text: item.content, separator: separator)
            stateLock.unlock()
        } else {
            // 图片/文件正常入库，但不打断文本合并会话
            mergeAction = .passThrough
        }

        do {
            switch mergeAction {
            case .passThrough, .insertFirst:
                try commitNewItem(item)
                if case .insertFirst = mergeAction {
                    stateLock.lock()
                    mergeSession.bind(itemID: item.id, text: item.content, count: 1)
                    let snapshot = mergeSession.snapshot
                    stateLock.unlock()
                    postMergeSnapshot(snapshot)
                }
            case .append(let combinedText, let targetID):
                try commitMergedText(combinedText, targetID: targetID, pasteboard: pb)
            }
        } catch {
            AppLog.clipboard.error("写入失败: \(error.localizedDescription)")
        }
    }

    private func commitNewItem(_ item: ClipboardItem) throws {
        let count = try store.insert(item)
        AppLog.clipboard.info("已记录: type=\(item.type.rawValue) 长度=\(item.content.count)字 预览=\(item.preview.prefix(40))")
        // SoundFeedback 内部会切回主线程播放
        SoundFeedback.playSuccess()
        // 通知 HistoryViewModel 头部插入一行（携带最新总条数，满库淘汰后 count 不变）
        NotificationCenter.default.post(
            name: .clipboardItemInserted,
            object: nil,
            userInfo: ["item": item, "count": count]
        )
    }

    private func commitMergedText(_ combinedText: String, targetID: String, pasteboard pb: NSPasteboard) throws {
        var merged = (try? store.loadFullItem(id: targetID)) ?? ClipboardItem(text: combinedText)
        merged.id = targetID
        merged.updateText(combinedText, rtfData: nil, timestamp: Date())

        let updated = try store.updateFullItem(merged)
        if !updated {
            _ = try store.insert(merged)
        }

        // 把拼接结果同步到系统剪贴板，并立即对齐 changeCount 防止监控自触发
        pb.clearContents()
        pb.setString(combinedText, forType: .string)
        absorbChangeCount()

        stateLock.lock()
        let newCount = mergeSession.snapshot.mergedCount + 1
        mergeSession.bind(itemID: targetID, text: combinedText, count: newCount)
        let snapshot = mergeSession.snapshot
        stateLock.unlock()

        SoundFeedback.playSuccess()
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .clipboardItemUpdated,
                object: nil,
                userInfo: ["item": merged]
            )
        }
        postMergeSnapshot(snapshot)
    }

    private func postMergeSnapshot(_ snapshot: MergeCopySnapshot) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .clipboardMergeStateChanged,
                object: nil,
                userInfo: ["snapshot": snapshot]
            )
        }
    }

    // MARK: - 从 pasteboard 构造 ClipboardItem（workQueue 上调用）

    private func buildItem(from pb: NSPasteboard) -> ClipboardItem? {
        // 隐私过滤：跳过系统标记的机密内容及敏感 App 的复制内容。
        let pbTypes = pb.types ?? []
        if pbTypes.contains(where: { $0.rawValue == "org.nspasteboard.ConcealedType"
                              || $0.rawValue == "com.apple.security.passwords" }) {
            AppLog.clipboard.debug("跳过机密内容（ConcealedType）")
            return nil
        }
        if let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           AppConstants.sensitiveAppBundleIDs.contains(bundleID) {
            AppLog.clipboard.debug("跳过敏感 App 复制: \(bundleID)")
            return nil
        }

        // 优先检查文件 URL（复制文件时剪贴板同时有文件名文本和文件 URL，必须先判 URL）
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let url = urls.first {
            let source = frontmostAppBundleID()
            let ext = url.pathExtension.lowercased()

            // 图片文件 → 按图片处理（读文件内容存缩略图，preview 用文件名）
            if ["png", "jpg", "jpeg", "gif", "bmp", "tiff", "heic"].contains(ext),
               let imageData = try? Data(contentsOf: url) {
                var item = saveImage(tiffData: imageData)
                item?.preview = url.lastPathComponent
                item?.appSource = source
                return item
            }

            // 其他文件（包括 .dmg 等所有格式）→ 按 file 类型处理
            return ClipboardItem(fileURL: url, appSource: source)
        }

        // 读文本
        if let text = pb.string(forType: .string), !text.isEmpty {
            // "保留富文本格式"开关开启时，同时抓取 RTF 表示（字体/颜色）
            let rtf = UserDefaults.standard.bool(forKey: "preserveRichText")
                ? pb.data(forType: .rtf)
                : nil
            return ClipboardItem(text: text, rtfData: rtf, appSource: frontmostAppBundleID())
        }

        // 读图片（截图等直接放入剪贴板的图片数据）
        if let tiffData = pb.data(forType: .tiff), !tiffData.isEmpty {
            return saveImage(tiffData: tiffData)
        }
        if let pngData = pb.data(forType: .png), !pngData.isEmpty {
            return saveImage(tiffData: pngData)
        }

        return nil
    }

    /// 把图片存到 AppSupport，返回带路径的 item（workQueue 上调用）
    private func saveImage(tiffData: Data) -> ClipboardItem? {
        guard tiffData.count <= AppConstants.maxImageBytes else {
            AppLog.clipboard.warning("图片过大，跳过: \(tiffData.count) bytes")
            return nil
        }

        let dataDir = store.dataDirectory.appendingPathComponent(AppConstants.dataFolderName)
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let fileName = "\(UUID().uuidString).png"
        let fileURL = dataDir.appendingPathComponent(fileName)

        // 将输入数据统一转为 NSImage 再输出 PNG
        guard let image = NSImage(data: tiffData) else { return nil }

        // 压缩到最大宽度 2000px（大图自动缩小，省存储）
        let maxDimension: CGFloat = 2000
        var size = image.size
        if max(size.width, size.height) > maxDimension {
            let scale = maxDimension / max(size.width, size.height)
            size = CGSize(width: size.width * scale, height: size.height * scale)
        }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        // 尺寸为 0/负（malformed TIFF / 某些截图 App 产出 CGSizeMake(0,0)）时构造会返回 nil，
        // guard 后用安全可选链，不强解包。
        guard let rep else {
            AppLog.clipboard.warning("图片位图构造失败，跳过: \(String(describing: size))")
            return nil
        }
        rep.size = size

        // NSGraphicsContext.current 是线程局部变量，后台队列上绘制安全
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current = nil

        // PNG 无有损压缩参数，.compressionFactor 是 JPEG-only property
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }

        do {
            try png.write(to: fileURL)
            return ClipboardItem(
                imageDataPath: fileURL.path,
                preview: "图片 \(Int(image.size.width))x\(Int(image.size.height))",
                appSource: frontmostAppBundleID()
            )
        } catch {
            AppLog.clipboard.error("图片存储失败: \(error.localizedDescription)")
            return nil
        }
    }

    /// 来源 App 的 bundle id（存 appSource 字段，UI 据此反查图标展示）。
    /// 历史数据存的是 localizedName，UI 层用"是否含 ."区分新旧格式做兼容。
    private func frontmostAppBundleID() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }
}

extension Notification.Name {
    /// 剪贴板监控写入新记录（userInfo: item / count）
    static let clipboardItemInserted = Notification.Name("com.quork.clipboardItemInserted")
    /// 已有记录被原地更新（userInfo: item）
    static let clipboardItemUpdated = Notification.Name("com.quork.clipboardItemUpdated")
    /// 连续复制合并模式状态变化（userInfo: snapshot）
    static let clipboardMergeStateChanged = Notification.Name("com.quork.clipboardMergeStateChanged")
}
