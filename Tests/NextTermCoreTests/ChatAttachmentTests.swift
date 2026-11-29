import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NextTermCore

struct ChatAttachmentTests {
    /// A `width` × `height` image, its pixels from `pixel` (RGBA), encoded as `type`, `frames` times (a GIF's frames).
    static func encoded(_ type: UTType, width: Int, height: Int, frames: [(UInt8, UInt8, UInt8)] = [(200, 40, 40)], noise: Bool = false) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, frames.count, nil) else { return nil }
        for colour in frames {
            var bytes: [UInt8] = [UInt8](repeating: 255, count: width * height * 4)
            if noise {
                bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            } else {
                for index in stride(from: 0, to: bytes.count, by: 4) {
                    bytes[index] = colour.0
                    bytes[index + 1] = colour.1
                    bytes[index + 2] = colour.2
                    bytes[index + 3] = 255
                }
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
            let options: [CFString: Any] = type == .gif ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] : [:]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    static func decoded(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func type(_ data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    @Test func theLongEdgeIsCappedAndTheShapeKept() {
        #expect(ChatImagePrep.target(width: 6000, height: 4000) == (2000, 1333))
        #expect(ChatImagePrep.target(width: 1000, height: 3000) == (667, 2000))
        #expect(ChatImagePrep.target(width: 1200, height: 800) == (1200, 800))
        #expect(ChatImagePrep.target(width: 2000, height: 2000) == (2000, 2000))
    }

    @Test func aLargePNGIsScaledDownUnderTheLimit() throws {
        let png = try #require(Self.encoded(.png, width: 6000, height: 4000, noise: true))
        #expect(png.count > ChatAttachment.maxBytes)
        let image = try ChatImagePrep.prepare(png, name: "shot.png").get()
        #expect(max(image.width, image.height) == 2000)
        #expect(image.width == 2000 && image.height == 1333)
        #expect(image.data.count <= ChatAttachment.maxBytes)
        let decoded = try #require(Self.decoded(image.data))
        #expect(decoded.width == image.width && decoded.height == image.height)
        #expect(Self.type(image.data) == (image.format == .png ? UTType.png.identifier : UTType.jpeg.identifier))
    }

    @Test func aPNGThatFitsIsSentAsItIs() throws {
        let png = try #require(Self.encoded(.png, width: 300, height: 200))
        let image = try ChatImagePrep.prepare(png).get()
        #expect(image.data == png && image.format == .png && image.width == 300 && image.height == 200)
    }

    @Test func heicAndTIFFBecomePNG() throws {
        let tiff = try #require(Self.encoded(.tiff, width: 120, height: 80))
        let fromTIFF = try ChatImagePrep.prepare(tiff).get()
        #expect(fromTIFF.format == .png && Self.type(fromTIFF.data) == UTType.png.identifier && fromTIFF.width == 120)
        // HEIC is written only where this Mac's ImageIO can encode it; reading it is what the composer needs.
        let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(UTType.heic.identifier)
        guard writable, let heic = Self.encoded(.heic, width: 120, height: 80) else { return }
        let fromHEIC = try ChatImagePrep.prepare(heic, name: "IMG_0001.HEIC").get()
        #expect(fromHEIC.format == .png && Self.type(fromHEIC.data) == UTType.png.identifier)
        #expect(fromHEIC.width == 120 && fromHEIC.height == 80)
    }

    @Test func anAnimatedGIFBecomesItsFirstFrame() throws {
        let gif = try #require(Self.encoded(.gif, width: 40, height: 30, frames: [(250, 0, 0), (0, 0, 250)]))
        let image = try ChatImagePrep.prepare(gif, name: "spin.gif").get()
        #expect(image.format == .png && Self.type(image.data) == UTType.png.identifier)
        let decoded = try #require(Self.decoded(image.data))
        // The first frame's red, not the second's blue.
        let space = CGColorSpaceCreateDeviceRGB()
        var pixel: [UInt8] = [0, 0, 0, 0]
        let drew: Bool = pixel.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        #expect(drew && pixel[0] > 150 && pixel[2] < 100, "\(pixel)")
    }

    @Test func svgIsRefusedWithANote() {
        let svg = Data(#"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#.utf8)
        guard case .failure(let refusal) = ChatImagePrep.prepare(svg, name: "logo.svg") else {
            Issue.record("an SVG was taken")
            return
        }
        #expect(refusal.note.contains("SVG") && refusal.note.contains("logo.svg"))
        // By its content, whatever it is called.
        guard case .failure = ChatImagePrep.prepare(svg, name: nil) else {
            Issue.record("an SVG off the clipboard was taken")
            return
        }
        #expect(ChatAttachment.isImageFile("/tmp/logo.svg"), "an SVG is dropped as an image, to be refused with a note")
    }

    @Test func whatIsNoImageIsRefused() {
        guard case .failure(let refusal) = ChatImagePrep.prepare(Data("just text".utf8), name: "notes.png") else {
            Issue.record("text was taken")
            return
        }
        #expect(refusal.note.contains("could not be read"))
        #expect(!ChatAttachment.isImageFile("/tmp/notes.txt") && !ChatAttachment.isImageFile("/tmp/Makefile"))
        #expect(ChatAttachment.isImageFile("/tmp/a.PNG") && ChatAttachment.isImageFile("/tmp/b.heic") && ChatAttachment.isImageFile("/tmp/c.gif"))
    }

    @Test func theEleventhImageIsRefused() {
        for count in 0..<ChatAttachment.maxImages { #expect(ChatAttachment.refusalForMore(holding: count) == nil, "\(count)") }
        let note = ChatAttachment.refusalForMore(holding: 10)
        #expect(note?.contains("10 images") == true)
    }

    @Test func aChipIsReadyOnceItHasItsImage() {
        var chip = ChatAttachment(name: ChatAttachment.pastedName)
        #expect(!chip.isReady && chip.image == nil)
        let image = ChatImage(data: Data([1]), format: .png, width: 1, height: 1)
        chip.state = .ready(image)
        #expect(chip.isReady && chip.image == image)
        #expect(ChatImage.Format.jpeg.fileExtension == "jpg" && ChatImage.Format.png.mediaType == "image/png")
    }

    // MARK: the agent session's side channel (plan 050 U23)

    @Test func theMarkerIsStrippedAndNamesTheFolder() {
        let marked = SessionAttachments.markerLine(folder: "/tmp/p/attach-1") + "\r" + "two\nlines"
        let split = SessionAttachments.split(marked)
        #expect(split.text == "two\nlines")
        #expect(split.folders == ["/tmp/p/attach-1"])
        #expect(SessionAttachments.split(SessionAttachments.markerLine(folder: "/a") + "\n").text == "")
        #expect(SessionAttachments.split(SessionAttachments.markerLine(folder: "/a")).folders == ["/a"])
        // A message without the marker is given back unchanged, a marker past the start included.
        #expect(SessionAttachments.split("hello\r\nthere").text == "hello\r\nthere")
        #expect(SessionAttachments.split("hello\r\nthere").folders.isEmpty)
        let late = "see " + SessionAttachments.markerLine(folder: "/a")
        #expect(SessionAttachments.split(late).text == late && SessionAttachments.split(late).folders.isEmpty)
    }

    @Test func theRunnerReadsTwoFilesTheComposerWrote() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("nt-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
            .appendingPathComponent(ImagePaste.parentName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: parent.deletingLastPathComponent()) }
        let png = ChatImage(data: Data([0x89, 0x50, 0x4E, 0x47]), format: .png, width: 1, height: 1)
        let jpeg = ChatImage(data: Data([0xFF, 0xD8, 0xFF]), format: .jpeg, width: 1, height: 1)
        let folder = try SessionAttachments.write([("screen shot.png", png), (ChatAttachment.pastedName, jpeg)], in: parent)
        #expect(PrivateFolder.isPrivate(folder.path))
        let images = SessionAttachments.read(folder: folder.path)
        #expect(images.map(\.name) == ["screen-shot.png", "Pasted-image.jpg"])
        #expect(images.map(\.mediaType) == ["image/png", "image/jpeg"])
        #expect(images.map(\.data) == [png.data, jpeg.data])
        for image in images {
            let mode = (try FileManager.default.attributesOfItem(atPath: image.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o600)
        }
        #expect(SessionAttachments.promptWords("what is this", names: images.map(\.name))
                == "[Image] screen-shot.png\n[Image] Pasted-image.jpg\n\nwhat is this")
        #expect(SessionAttachments.promptWords("plain", names: []) == "plain")
    }

    @Test func aFolderTheComposerDidNotMakeGivesNothing() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nt-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // Named right but under another parent, or not private: refused.
        let stray = base.appendingPathComponent("elsewhere/attach-x", isDirectory: true)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data([1]).write(to: stray.appendingPathComponent("01-a.png"))
        #expect(SessionAttachments.read(folder: stray.path).isEmpty)
        let open = base.appendingPathComponent("\(ImagePaste.parentName)/attach-y", isDirectory: true)
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try Data([1]).write(to: open.appendingPathComponent("01-a.png"))
        #expect(SessionAttachments.read(folder: open.path).isEmpty)
        #expect(SessionAttachments.read(folder: "relative/attach-z").isEmpty)
    }

    @Test func fileNamesAreNumberedAndPlain() {
        #expect(SessionAttachments.fileName("../../etc/x y.heic", index: 0, format: .png) == "01-x-y.png")
        #expect(SessionAttachments.fileName("", index: 9, format: .jpeg) == "10-image.jpg")
        #expect(SessionAttachments.shownName("03-shot.png") == "shot.png")
        #expect(SessionAttachments.shownName("shot.png") == "shot.png")
    }
}
