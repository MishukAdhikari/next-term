import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image the user pasted or dropped into the composer (plan 050 R37, KTD10): a chip until it is sent with the text.
/// It is prepared off the main thread (downscaled, converted), and the chip shows a spinner until then.
public struct ChatAttachment: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// The file's name, or "Pasted image" for one off the clipboard.
    public let name: String
    public var state: State

    public enum State: Equatable, Sendable {
        case preparing
        case ready(ChatImage)
    }

    public init(id: UUID = UUID(), name: String, state: State = .preparing) {
        self.id = id
        self.name = name
        self.state = state
    }

    public var image: ChatImage? {
        if case .ready(let image) = state { return image }
        return nil
    }

    public var isReady: Bool { image != nil }

    /// The most images that go with one message.
    public static let maxImages = 10
    /// The longest edge an image keeps, in pixels.
    public static let maxLongEdge = 2000
    /// The most bytes an image keeps: 3.75 MB, so its base64 stays under 5 MB.
    public static let maxBytes = 3_932_160
    /// The name a clipboard image's chip shows.
    public static let pastedName = "Pasted image"

    /// Why one more image is refused when `count` are held already, or nil while there is room.
    public static func refusalForMore(holding count: Int) -> String? {
        count >= maxImages ? "Up to \(maxImages) images go with one message, so this one was left out." : nil
    }

    /// Whether a dropped file is one the composer takes as an image (SVG included, to be refused with a note).
    public static func isImageFile(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .pdf)
    }
}

/// An image ready to send: PNG or JPEG bytes, no larger than `ChatAttachment.maxBytes`, no edge longer than
/// `ChatAttachment.maxLongEdge`.
public struct ChatImage: Equatable, Sendable {
    public enum Format: String, Equatable, Sendable {
        case png, jpeg

        public var fileExtension: String { self == .png ? "png" : "jpg" }
        public var mediaType: String { self == .png ? "image/png" : "image/jpeg" }
    }

    public let data: Data
    public let format: Format
    public let width: Int
    public let height: Int

    public init(data: Data, format: Format, width: Int, height: Int) {
        self.data = data
        self.format = format
        self.width = width
        self.height = height
    }
}

/// Turns what was pasted or dropped into a `ChatImage`: the downscale and convert plan of KTD10. Slow for a large
/// image: call it off the main thread.
public enum ChatImagePrep {
    public struct Refusal: Error, Equatable, Sendable {
        public let note: String
        public init(_ note: String) { self.note = note }
    }

    /// The size an image of `width` × `height` is sent at: its long edge at most `maxLongEdge`, the shape kept.
    public static func target(width: Int, height: Int, maxLongEdge: Int = ChatAttachment.maxLongEdge) -> (width: Int, height: Int) {
        let long = max(width, height)
        guard long > maxLongEdge, long > 0 else { return (width, height) }
        let scale = Double(maxLongEdge) / Double(long)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// Whether `data` (named `name`) is an SVG, which is refused: it is a drawing to run, not a picture.
    public static func isSVG(_ data: Data, name: String?) -> Bool {
        if let name, (name as NSString).pathExtension.lowercased() == "svg" || (name as NSString).pathExtension.lowercased() == "svgz" { return true }
        let head = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
        return head.contains("<svg")
    }

    /// `data` as an image to send: SVG refused; HEIC, TIFF, PDF, GIF and the rest converted to PNG (the first frame of
    /// an animation, the first page of a PDF); larger than 2000 px on its long edge scaled down; over 3.75 MB as PNG
    /// sent as JPEG, and smaller again until it fits. A PNG that already fits is sent as it is.
    public static func prepare(_ data: Data, name: String? = nil) -> Result<ChatImage, Refusal> {
        let label = name.map { "\u{201C}\(($0 as NSString).lastPathComponent)\u{201D}" } ?? "The image"
        if isSVG(data, name: name) { return .failure(Refusal("\(label) is an SVG drawing, which agents don't take as an image. It was left out.")) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return .failure(Refusal("\(label) could not be read as an image. It was left out."))
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let type = CGImageSourceGetType(source) as String?
        let oriented = ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) != 1
        // A PNG of one frame that fits is sent byte for byte.
        if type == UTType.png.identifier, CGImageSourceGetCount(source) == 1, !oriented, width > 0, height > 0,
           max(width, height) <= ChatAttachment.maxLongEdge, data.count <= ChatAttachment.maxBytes {
            return .success(ChatImage(data: data, format: .png, width: width, height: height))
        }
        var edge = ChatAttachment.maxLongEdge
        if width > 0, height > 0 { edge = min(edge, max(width, height)) }
        for _ in 0..<6 {
            guard let image = frame(source, longEdge: edge) else { break }
            if let png = encode(image, as: UTType.png.identifier, quality: nil), png.count <= ChatAttachment.maxBytes {
                return .success(ChatImage(data: png, format: .png, width: image.width, height: image.height))
            }
            for quality in [0.85, 0.7, 0.5] {
                if let jpeg = encode(image, as: UTType.jpeg.identifier, quality: quality), jpeg.count <= ChatAttachment.maxBytes {
                    return .success(ChatImage(data: jpeg, format: .jpeg, width: image.width, height: image.height))
                }
            }
            edge = max(1, edge * 3 / 4)
        }
        return .failure(Refusal("\(label) could not be made small enough to send. It was left out."))
    }

    /// The first frame (or page) of `source`, its long edge at most `longEdge`, turned upright.
    private static func frame(_ source: CGImageSource, longEdge: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(_ image: CGImage, as type: String, quality: Double?) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, type as CFString, 1, nil) else { return nil }
        var options: [CFString: Any] = [:]
        if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}

/// An image going to an agent session's agent as the protocol's own image input (plan 050 U23): read from a file the
/// composer wrote, whose path a Codex `localImage` item or an ACP agent without image input takes.
public struct SessionImage: Equatable, Sendable {
    /// The absolute path of the 0600 file.
    public let path: String
    /// The name the chat shows ("[Image] name.png").
    public let name: String
    /// `image/png` or `image/jpeg`.
    public let mediaType: String
    public let data: Data

    public init(path: String, name: String, mediaType: String, data: Data) {
        self.path = path
        self.name = name
        self.mediaType = mediaType
        self.data = data
    }

    /// The bytes as base64, as Claude's image blocks and ACP's carry them.
    public var base64: String { data.base64EncodedString() }
}

/// The side channel that carries the composer's images to an agent session (plan 050 KTD10): the composer writes them,
/// 0600, into a private folder of its own under the pasted images' folder, and sends the text after one marker line
/// naming that folder. Only `nxtrm agent`'s runner reads the marker; it is never sent to the agent. The folder goes
/// after a day, as pasted images do.
public enum SessionAttachments {
    /// The marker line's start: the unit separator, which nothing typed holds, then a word.
    public static let marker = "\u{1F}nxtrm-attach "
    /// The folders' name prefix in `ImagePaste.parent`.
    public static let prefix = "attach-"

    /// The marker line for `folder`.
    public static func markerLine(folder: String) -> String { marker + folder }

    /// `text` without the marker lines at its start, and the folders they named, in order. Text without a marker is
    /// given back as it is.
    public static func split(_ text: String) -> (text: String, folders: [String]) {
        var rest = Substring(text)
        var folders: [String] = []
        while rest.hasPrefix(marker) {
            let line = rest.dropFirst(marker.count)
            let end = line.firstIndex { $0 == "\n" || $0 == "\r" || $0 == "\r\n" } ?? line.endIndex
            let folder = String(line[line.startIndex..<end])
            if !folder.isEmpty { folders.append(folder) }
            rest = end == line.endIndex ? line[end...] : line[line.index(after: end)...]
        }
        return (folders.isEmpty ? text : String(rest), folders)
    }

    /// A file's name for the image named `name` (a dropped file's, or "Pasted image"), the `index`th of the message:
    /// numbered first so the folder lists them in order, nothing but letters, digits, `-`, `_` and `.` kept.
    public static func fileName(_ name: String, index: Int, format: ChatImage.Format) -> String {
        let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        var kept = String(base.map { allowed.contains($0) ? $0 : "-" }.prefix(60))
        while kept.hasPrefix(".") || kept.hasPrefix("-") { kept.removeFirst() }
        if kept.isEmpty { kept = "image" }
        return String(format: "%02d-", index + 1) + kept + "." + format.fileExtension
    }

    /// The name the chat shows for a file written by `fileName`: its number gone.
    public static func shownName(_ fileName: String) -> String {
        let parts = fileName.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 2, parts[0].allSatisfy(\.isNumber) else { return fileName }
        return String(parts[1])
    }

    /// `images` with their names written 0600 into a new private folder in `parent`, made 0700 if not there (off the
    /// main thread). A write that fails leaves nothing behind.
    public static func write(_ images: [(name: String, image: ChatImage)], in parent: URL) throws -> URL {
        let folder = try PrivateFolder.make(in: parent, prefix: prefix)
        do {
            guard PrivateFolder.isPrivate(parent.path) else { throw PrivateFolder.NotPrivate(path: parent.path) }
            for (index, item) in images.enumerated() {
                let file = folder.url.appendingPathComponent(fileName(item.name, index: index, format: item.image.format))
                let descriptor: Int32 = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                try handle.write(contentsOf: item.image.data)
                try handle.close()
            }
            return folder.url
        } catch {
            folder.remove()
            throw error
        }
    }

    /// The images in `folder`, in order: only a private folder of this user's named `prefix…` in a folder named
    /// `parentName`, and in it only this user's own PNG and JPEG files, at most `ChatAttachment.maxImages` of them, none
    /// larger than `ChatAttachment.maxBytes`. Anything else named by a marker gives nothing.
    public static func read(folder: String, parentName: String = ImagePaste.parentName) -> [SessionImage] {
        let url = URL(fileURLWithPath: folder).standardizedFileURL
        guard folder.hasPrefix("/"), url.lastPathComponent.hasPrefix(prefix),
              url.deletingLastPathComponent().lastPathComponent == parentName, PrivateFolder.isPrivate(url.path) else { return [] }
        let names: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        var images: [SessionImage] = []
        for name in names where images.count < ChatAttachment.maxImages {
            let ext = (name as NSString).pathExtension.lowercased()
            let type: String
            switch ext {
            case "png": type = ChatImage.Format.png.mediaType
            case "jpg", "jpeg": type = ChatImage.Format.jpeg.mediaType
            default: continue
            }
            let path = url.appendingPathComponent(name).path
            guard PrivateFolder.isOwnFile(path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = (attributes[.size] as? NSNumber)?.intValue, size > 0, size <= ChatAttachment.maxBytes,
                  let data = FileManager.default.contents(atPath: path) else { continue }
            images.append(SessionImage(path: path, name: shownName(name), mediaType: type, data: data))
        }
        return images
    }

    /// The prompt as the session's chat and journal record it: "[Image] name" a line for each image, then the text.
    public static func promptWords(_ text: String, names: [String]) -> String {
        guard !names.isEmpty else { return text }
        let lines: String = names.map { "[Image] " + $0 }.joined(separator: "\n")
        return text.isEmpty ? lines : lines + "\n\n" + text
    }

    /// The text for an agent that takes no image input: the images' paths after it, one a line.
    public static func textWithPaths(_ text: String, _ images: [SessionImage]) -> String {
        guard !images.isEmpty else { return text }
        let paths: String = images.map(\.path).joined(separator: "\n")
        return text.isEmpty ? paths : text + "\n\n" + paths
    }
}
