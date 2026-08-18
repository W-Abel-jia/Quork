import AppKit

/// 图片/文件图标缓存：避免 SwiftUI body 每次重渲染都同步读盘解码。
///
/// HistoryListRow 的 body 在 hover、选中、翻页时都会重算，之前在 body 里直接
/// NSImage(contentsOfFile:) + 缩放绘制，等于每次渲染都读盘解码一次，是面板
/// 滑动/hover 卡顿的直接来源。现在 body 只查内存缓存，读盘解码全部放后台。
/// @unchecked Sendable：NSCache 自身线程安全，无其他可变状态。
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    /// key 前缀：img: 全尺寸图 / thumb: 100px 缩略图 / icon: 文件图标
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 200
    }

    // MARK: - 同步缓存查询（body/主线程只允许用这些，绝不触发 I/O）

    func cachedImage(forPath path: String) -> NSImage? {
        cache.object(forKey: "img:\(path)" as NSString)
    }

    func cachedThumbnail(forPath path: String) -> NSImage? {
        cache.object(forKey: "thumb:\(path)" as NSString)
    }

    func cachedIcon(forPath path: String) -> NSImage? {
        cache.object(forKey: "icon:\(path)" as NSString)
    }

    func cachedAppIcon(forBundleID id: String) -> NSImage? {
        cache.object(forKey: "appicon:\(id)" as NSString)
    }

    func storeImage(_ image: NSImage, forPath path: String) {
        cache.setObject(image, forKey: "img:\(path)" as NSString)
    }

    // MARK: - 后台加载（async，挂起点自动回到调用方 actor）

    /// 后台读盘解码全尺寸图并派生 100px 缩略图。
    /// 全尺寸图同时入 img: 缓存，供复制回剪贴板时免解码复用。
    func loadThumbnail(forPath path: String) async -> NSImage? {
        if let cached = cachedThumbnail(forPath: path) { return cached }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var thumbnail: NSImage?
                if let image = NSImage(contentsOfFile: path) {
                    self.storeImage(image, forPath: path)
                    thumbnail = Self.makeThumbnail(from: image)
                    if let thumbnail {
                        self.cache.setObject(thumbnail, forKey: "thumb:\(path)" as NSString)
                    }
                }
                continuation.resume(returning: thumbnail)
            }
        }
    }

    /// 后台取文件图标
    func loadIcon(forPath path: String) async -> NSImage? {
        if let cached = cachedIcon(forPath: path) { return cached }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let icon = NSWorkspace.shared.icon(forFile: path)
                self.cache.setObject(icon, forKey: "icon:\(path)" as NSString)
                continuation.resume(returning: icon)
            }
        }
    }

    /// 后台读盘解码全尺寸图（预览面板用；缩略图请用 loadThumbnail）
    func loadImage(forPath path: String) async -> NSImage? {
        if let cached = cachedImage(forPath: path) { return cached }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let image = NSImage(contentsOfFile: path)
                if let image {
                    self.storeImage(image, forPath: path)
                }
                continuation.resume(returning: image)
            }
        }
    }

    /// 后台按 bundle id 反查 App 图标
    func loadAppIcon(forBundleID id: String) async -> NSImage? {
        if let cached = cachedAppIcon(forBundleID: id) { return cached }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var icon: NSImage?
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    icon = NSWorkspace.shared.icon(forFile: url.path)
                }
                if let icon {
                    self.cache.setObject(icon, forKey: "appicon:\(id)" as NSString)
                }
                continuation.resume(returning: icon)
            }
        }
    }

    // MARK: - 内部

    private static func makeThumbnail(from image: NSImage) -> NSImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(100 / size.width, 100 / size.height, 1)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        return NSImage(size: newSize, flipped: false) { rect in
            image.draw(in: rect, from: NSRect(origin: .zero, size: size),
                       operation: .copy, fraction: 1)
            return true
        }
    }
}
