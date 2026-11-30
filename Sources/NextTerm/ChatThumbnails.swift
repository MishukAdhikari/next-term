import AppKit
import ImageIO
import NextTermCore
import Quartz

/// The chat's thumbnails (plan 050 U26, KTD18): each picture decoded off the main thread, once, to at most 96 pixels
/// tall (48 points at 2×) and 192 wide, and kept by its key in a cache of the last 200 used. A picture that can't be
/// decoded is remembered as such, and its row says "[Image]". When one is ready, `ready` is posted with its key, and
/// the transcripts showing it draw its block again. Its state is behind a lock, so the renderer reads it on any thread;
/// Quick Look is the main thread's.
final class ChatThumbnails: @unchecked Sendable {
    static let shared = ChatThumbnails()
    /// Posted on the main thread when a thumbnail is ready (or known not to be): `userInfo["key"]` is its picture's key.
    static let ready = Notification.Name("NextTermChatThumbnailReady")

    /// The tallest a thumbnail is drawn, in points, and the widest.
    static let height: CGFloat = 48
    static let width: CGFloat = 96
    /// How many are kept.
    static let capacity = 200

    enum State {
        case loading
        case image(NSImage)
        case failed
    }

    private let lock = NSLock()
    private var states: [String: State] = [:]
    /// The keys by last use, oldest first.
    private var order: [String] = []
    private let queue = DispatchQueue(label: "next-term.chat-thumbnails", qos: .userInitiated, attributes: .concurrent)

    /// `picture`'s thumbnail when it is ready; else nil, and it is decoded now unless it already is being. `failed`
    /// says it can't be.
    func thumbnail(_ picture: ChatPicture) -> (image: NSImage?, failed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        switch states[picture.key] {
        case .image(let image)?:
            touch(picture.key)
            return (image, false)
        case .failed?: return (nil, true)
        case .loading?: return (nil, false)
        case nil:
            load(picture)
            return (nil, false)
        }
    }

    /// Whether `key`'s thumbnail is ready or known to fail: what a self-test waits on.
    func settled(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch states[key] {
        case .image?, .failed?: return true
        default: return false
        }
    }

    /// Under the lock.
    private func load(_ picture: ChatPicture) {
        states[picture.key] = .loading
        let key = picture.key, path = picture.path
        queue.async { [self] in
            let image = Self.decode(path)
            lock.lock()
            if let image {
                states[key] = .image(NSImage(cgImage: image, size: Self.size(of: image)))
                touch(key)
            } else {
                states[key] = .failed
            }
            lock.unlock()
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.ready, object: nil, userInfo: ["key": key]) }
        }
    }

    /// Under the lock.
    private func touch(_ key: String) {
        if let at = order.lastIndex(of: key) { order.remove(at: at) }
        order.append(key)
        while order.count > Self.capacity {
            let gone = order.removeFirst()
            if case .image? = states[gone] { states[gone] = nil }
        }
    }

    /// The first frame of the picture at `path`, at most 96 pixels tall and 192 wide; nil when it is not one.
    static func decode(_ path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        let scale = min(1, 2 * Double(Self.height) / height, 2 * Double(Self.width) / width)
        let longest = max(1, Int((max(width, height) * scale).rounded(.down)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The points a thumbnail is drawn at: half its pixels, inside 96 by 48.
    static func size(of image: CGImage) -> NSSize {
        let width = CGFloat(image.width) / 2, height = CGFloat(image.height) / 2
        let scale = min(1, Self.width / max(width, 1), Self.height / max(height, 1))
        return NSSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
    }

    // MARK: Quick Look

    /// The pictures Quick Look shows, and the one it opens at.
    private let preview = PreviewSource()

    /// Opens `pictures` in Quick Look at `index`.
    @MainActor func showPreview(_ pictures: [ChatPicture], at index: Int) {
        guard !pictures.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        preview.urls = pictures.map { URL(fileURLWithPath: $0.path) }
        panel.dataSource = preview
        panel.reloadData()
        panel.currentPreviewItemIndex = max(0, min(index, pictures.count - 1))
        panel.makeKeyAndOrderFront(nil)
    }

    /// The files Quick Look shows (QLPreviewPanel's data source).
    final class PreviewSource: NSObject, QLPreviewPanelDataSource {
        var urls: [URL] = []

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            urls.indices.contains(index) ? urls[index] as NSURL : nil
        }
    }
}
