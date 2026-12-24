import AppKit
import ImageIO

/// 图片/文件图标缓存：避免 SwiftUI body 每次重渲染都同步读盘解码。
///
/// HistoryListRow 的 body 在 hover、选中、翻页时都会重算，之前在 body 里直接
/// NSImage(contentsOfFile:) + 缩放绘制，等于每次渲染都读盘解码一次，是面板
/// 滑动/hover 卡顿的直接来源。现在 body 只查内存缓存，读盘解码全部放后台。
///
/// 拆成三个 NSCache 而不是一个：全尺寸图动辄几十 MB，和缩略图共用一个
/// `countLimit = 200` 的缓存时，翻几页图片记录就能堆到几百 MB，内存压力
/// 反过来让整个 App 卡顿，还会把廉价的缩略图挤出缓存导致反复重解码。
/// 现在按用途分池并用 totalCostLimit（按像素字节计价）封顶。
/// @unchecked Sendable：NSCache 自身线程安全，无其他可变状态。
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    /// 列表行 100px 缩略图：便宜、命中率高，可以多存
    private let thumbCache = NSCache<NSString, NSImage>()
    /// 预览面板用的全尺寸图：贵，严格限量
    private let fullCache = NSCache<NSString, NSImage>()
    /// 文件图标 / App 图标：固定小尺寸
    private let iconCache = NSCache<NSString, NSImage>()
    /// 查不到图标的 bundle id 负缓存：避免每次滚动都对无效来源重复调 LaunchServices
    private let missingAppIcons = NSCache<NSString, NSNumber>()

    private init() {
        thumbCache.countLimit = 400
        thumbCache.totalCostLimit = 32 * 1024 * 1024
        fullCache.countLimit = 4
        fullCache.totalCostLimit = 128 * 1024 * 1024
        iconCache.countLimit = 200
    }

    /// 估算位图占用（宽×高×4 字节），给 NSCache 计价用
    private func cost(of image: NSImage) -> Int {
        let size = image.size
        return max(1, Int(size.width * size.height * 4))
    }

    // MARK: - 同步缓存查询（body/主线程只允许用这些，绝不触发 I/O）

    func cachedImage(forPath path: String) -> NSImage? {
        fullCache.object(forKey: path as NSString)
    }

    func cachedThumbnail(forPath path: String) -> NSImage? {
        thumbCache.object(forKey: path as NSString)
    }

    func cachedIcon(forPath path: String) -> NSImage? {
        iconCache.object(forKey: "icon:\(path)" as NSString)
    }

    func cachedAppIcon(forBundleID id: String) -> NSImage? {
        iconCache.object(forKey: "appicon:\(id)" as NSString)
    }

    func storeImage(_ image: NSImage, forPath path: String) {
        fullCache.setObject(image, forKey: path as NSString, cost: cost(of: image))
    }

    // MARK: - 后台加载（async，挂起点自动回到调用方 actor）

    /// 后台生成列表缩略图。
    /// 走 ImageIO 的 thumbnail 接口直接解码出小图——原来是先把整张原图
    /// （可能是 4K 截图）解码进内存再缩到 100px，光解码就是几十 MB 的分配。
    func loadThumbnail(forPath path: String) async -> NSImage? {
        if let cached = cachedThumbnail(forPath: path) { return cached }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let thumbnail = Self.makeDownsampledImage(path: path, maxPixel: 200)
                if let thumbnail {
                    self.thumbCache.setObject(thumbnail, forKey: path as NSString,
                                              cost: self.cost(of: thumbnail))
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
                self.iconCache.setObject(icon, forKey: "icon:\(path)" as NSString)
                continuation.resume(returning: icon)
            }
        }
    }

    /// 后台读盘解码全尺寸图（预览面板用；缩略图请用 loadThumbnail）。
    /// 只有用户真的打开预览才会进这个池，复制该图时可直接复用免二次解码。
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
        let key = "appicon:\(id)"
        if let cached = iconCache.object(forKey: key as NSString) { return cached }
        if missingAppIcons.object(forKey: id as NSString) != nil { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var icon: NSImage?
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    icon = NSWorkspace.shared.icon(forFile: url.path)
                }
                if let icon {
                    self.iconCache.setObject(icon, forKey: key as NSString)
                } else {
                    self.missingAppIcons.setObject(NSNumber(value: true), forKey: id as NSString)
                }
                continuation.resume(returning: icon)
            }
        }
    }

    // MARK: - 内部

    /// 用 ImageIO 直接解码出不超过 maxPixel 的缩略图（不经过全图解码）
    private static func makeDownsampledImage(path: String, maxPixel: CGFloat) -> NSImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage,
                       size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
