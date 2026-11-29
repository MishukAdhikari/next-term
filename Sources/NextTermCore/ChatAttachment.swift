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
