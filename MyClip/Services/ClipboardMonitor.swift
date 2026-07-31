import AppKit
import Combine

/// 剪贴板监控：DistributedNotification + Timer 轮询双保险
final class ClipboardMonitor: ObservableObject {

    @Published private(set) var isMonitoring = false

    private let store: ClipboardStore
    private var distributedObserver: NSObjectProtocol?
    private var timer: Timer?
    private var lastChangeCount: Int

    /// 智能间隔：根据活跃度切换
    private var currentInterval: TimeInterval = AppConstants.MonitorInterval.active
    private var lastActivityTime: Date = Date()
    private var activityCheckTimer: Timer?

    /// 内容去重
    private var lastHash: String = ""
    private var lastHashTime: Date = .distantPast

    /// 抑制标志：自己写入剪贴板时设为 true，避免循环监控
    private var suppressCount = 0

    init(store: ClipboardStore) {
        self.store = store
        self.lastChangeCount = NSPasteboard.general.changeCount
    }

    // MARK: - 启动 / 停止

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true

        // 1. DistributedNotification 监听剪贴板变化（主通道）
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.pasteboard.changed"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.checkClipboard() }
        }

        // 2. Timer 轮询 changeCount（兜底，通知可能丢）
        timer = Timer.scheduledTimer(withTimeInterval: currentInterval, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }

        // 3. 活跃度检测，动态调整轮询间隔
        activityCheckTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.adjustInterval()
        }

        AppLog.clipboard.info("剪贴板监控已启动")
    }

    func stop() {
        if let obs = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            distributedObserver = nil
        }
        timer?.invalidate()
        timer = nil
        activityCheckTimer?.invalidate()
        activityCheckTimer = nil
        isMonitoring = false
        AppLog.clipboard.info("剪贴板监控已停止")
    }

    // MARK: - 抑制自身写入

    /// 在往剪贴板写入内容前调用，跳过接下来的 N 次 changeCount 变化
    func suppressNextCapture() {
        suppressCount = 2
    }

    // MARK: - 核心检测逻辑

    private func checkClipboard() {
        let pb = NSPasteboard.general
        let count = pb.changeCount

        guard count != lastChangeCount else { return }

        // 自己写入的变更直接跳过，不记录
        if suppressCount > 0 {
            suppressCount -= 1
            lastChangeCount = count
            AppLog.clipboard.debug("跳过自身写入的剪贴板变化")
            return
        }

        lastChangeCount = count
        lastActivityTime = Date()

        guard let item = buildItem(from: pb) else { return }

        // 去重：0.5s 窗口内相同 hash 跳过
        let now = Date()
        if item.contentHash == lastHash
            && now.timeIntervalSince(lastHashTime) < AppConstants.dedupWindow {
            AppLog.clipboard.debug("去重跳过: \(item.contentHash)")
            return
        }
        lastHash = item.contentHash
        lastHashTime = now

        do {
            try store.insert(item)
            AppLog.clipboard.info("已记录: type=\(item.type.rawValue) 长度=\(item.content.count)字 预览=\(item.preview.prefix(40))")
        } catch {
            AppLog.clipboard.error("写入失败: \(error.localizedDescription)")
        }
    }

    // MARK: - 从 pasteboard 构造 ClipboardItem

    private func buildItem(from pb: NSPasteboard) -> ClipboardItem? {
        // 优先检查文件 URL（复制文件时剪贴板同时有文件名文本和文件 URL，必须先判 URL）
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let url = urls.first {
            let source = frontmostAppName()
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
            let source = frontmostAppName()
            return ClipboardItem(text: text, appSource: source)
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

    /// 把图片存到 AppSupport，返回带路径的 item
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
        rep?.size = size

        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep!)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current = nil

        guard let pngRep = rep,
              let png = pngRep.representation(using: .png, properties: [.compressionFactor: 0.9]) else {
            return nil
        }

        do {
            try png.write(to: fileURL)
            return ClipboardItem(
                imageDataPath: fileURL.path,
                preview: "图片 \(Int(image.size.width))x\(Int(image.size.height))",
                appSource: frontmostAppName()
            )
        } catch {
            AppLog.clipboard.error("图片存储失败: \(error.localizedDescription)")
            return nil
        }
    }

    /// 当前最前 App 名（可选元数据）
    private func frontmostAppName() -> String? {
        NSWorkspace.shared.frontmostApplication?.localizedName
    }

    // MARK: - 智能间隔调整

    private func adjustInterval() {
        let idle = Date().timeIntervalSince(lastActivityTime)

        let newInterval: TimeInterval
        if idle < 60 {
            newInterval = AppConstants.MonitorInterval.active
        } else if idle < 300 {
            newInterval = AppConstants.MonitorInterval.inactive
        } else {
            newInterval = AppConstants.MonitorInterval.sleep
        }

        guard newInterval != currentInterval else { return }
        currentInterval = newInterval

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: currentInterval, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        AppLog.clipboard.debug("轮询间隔调整为 \(self.currentInterval)s")
    }
}
