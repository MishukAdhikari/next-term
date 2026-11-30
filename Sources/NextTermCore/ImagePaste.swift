import Darwin
import Foundation

/// What ⌘V pastes in a terminal tab, from what the clipboard holds.
public enum PasteContent: Equatable, Sendable {
    /// Files Finder copied: their full paths, as a drop gives them.
    case files
    case text
    /// An image alone, a screenshot copied to the clipboard.
    case image
    case nothing

    /// Files when the clipboard has them and any text on it only names them (Finder writes each file's name as text
    /// beside it); else text; else an image alone. Text an app put beside a file it means to paste is pasted as text.
    public static func choose(files: [String], text: String?, image: Bool) -> PasteContent {
        let words: String = text ?? ""
        if !files.isEmpty, words.isEmpty || namesOnly(words, files) { return .files }
        if !words.isEmpty { return .text }
        return image ? .image : .nothing
    }

    /// Whether `text` only names `files`: their names or paths, one a line (Finder may part them with a return), or the
    /// whole text one name, which may hold a line break of its own.
    static func namesOnly(_ text: String, _ files: [String]) -> Bool {
        let names: [String] = files.map { ($0 as NSString).lastPathComponent }
        let lined: String = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if lined == names.joined(separator: "\n") || lined == files.joined(separator: "\n") { return true }
        let known = Set(files + names)
        let lines: [String] = lined.split(separator: "\n").map(String.init)
        return !lines.isEmpty && lines.allSatisfy { known.contains($0) }
    }
}

/// How ⌘V hands an image alone to the program in a tab.
public enum ImagePaste: Equatable, Sendable {
    /// The agent takes an image on ⌃V and reads it from the clipboard itself: the tab gets the ⌃V its own key sends.
    case controlV
    /// Kept as a PNG in a new folder only this user can read, and its quoted path pasted: a shell, an editor, an agent
    /// that takes images by path.
    case path
    /// A tab on a server: copied there first, its path there pasted (RemoteDrop).
    case copyToServer
    /// A tab logged in to another machine by hand (ssh): the image is on this Mac, so nothing is pasted.
    case elsewhere

    /// The agents that read an image from the clipboard on ⌃V, as each documents it. Copilot CLI's ⌃V pastes raw data
    /// (copilot-cli #4013), so it gets a path, as every other program does.
    public static let controlVAgents: Set<AgentKind> = [.claude, .codex, .commandCode, .gemini, .qwen, .opencode, .cursor]
    /// The composer's way for a message with images, chosen when Return is pressed (plan 050 KTD10): the same as a
    /// paste's, so an agent that reads the clipboard gets its ⌃V then, not when the image was pasted into the composer.
    public static func sendWay(remote: Bool, agent: AgentKind?, programs: [String]) -> ImagePaste {
        way(remote: remote, agent: agent, programs: programs)
    }

    /// The gap between one image's ⌃V and the next (or the text), so the agent has read the clipboard before it changes.
    public static let controlVGap: TimeInterval = 0.15
    /// The wait between the text and Return, as a prompt sent from the composer has always had.
    public static let settle: TimeInterval = 0.25

    /// One step of sending a composer message by ⌃V, and when it happens, in seconds from Return.
    public enum SendStep: Equatable, Sendable {
        /// The clipboard set to image `index`, then ⌃V.
        case image(Int)
        /// The text, as one paste.
        case text
        /// Return.
        case enter
    }

    /// The steps for `images` images and the text (none when `text` is false): each image's ⌃V `controlVGap` apart,
    /// then the text, then Return `settle` after it.
    public static func sendPlan(images: Int, text: Bool) -> [(step: SendStep, at: TimeInterval)] {
        var steps: [(step: SendStep, at: TimeInterval)] = []
        var at: TimeInterval = 0
        for index in 0..<max(0, images) {
            steps.append((.image(index), at))
            at += controlVGap
        }
        if text { steps.append((.text, at)) }
        steps.append((.enter, at + settle))
        return steps
    }

    /// What of a composer message sent by ⌃V reached the tab before it stopped taking input: the leading images whose
    /// ⌃V was pressed and the text typed. A retry sends only the rest, so nothing already in the agent's input goes twice.
    public struct ControlVProgress: Equatable, Sendable {
        /// The leading images whose ⌃V was pressed.
        public var images: Int
        /// The message's text already typed (all of it or none: the text goes as one paste).
        public var text: String

        public init(images: Int = 0, text: String = "") {
            self.images = max(0, images)
            self.text = text
        }

        /// Nothing went yet.
        public var isEmpty: Bool { images == 0 && text.isEmpty }

        /// After `step` of a send of `message` went (`message` is what that send typed, the rest on a retry).
        public mutating func record(_ step: SendStep, message: String) {
            switch step {
            case .image: images += 1
            case .text: text = message
            case .enter: break
            }
        }

        /// The images still to send, in order.
        public func remainingImages<Element>(_ all: [Element]) -> [Element] {
            Array(all.dropFirst(min(images, all.count)))
        }

        /// The text still to type: what follows the part already typed. A message the user changed before the typed
        /// part ends goes whole, as they now wrote it.
        public func remainingText(_ message: String) -> String {
            guard !text.isEmpty, message.hasPrefix(text) else { return message }
            return String(message.dropFirst(text.count))
        }

        /// This progress followed by `later`, what a retry of `message` sent (only its rest, by `remainingText`): the
        /// images add up, and the text joins, unless the message no longer began with the typed part and went whole.
        public func then(_ later: ControlVProgress, of message: String) -> ControlVProgress {
            let resumed: Bool = !text.isEmpty && message.hasPrefix(text)
            return ControlVProgress(images: images + later.images, text: resumed ? text + later.text : later.text)
        }

        /// The note for a send of `total` images that stopped here.
        public func note(total: Int) -> String {
            let went: String
            if isEmpty {
                return "This tab stopped taking input before anything was sent. Check the terminal, then press Return to send."
            } else if images < total {
                went = "after \(images) of \(total) image\(total == 1 ? "" : "s")"
            } else if !text.isEmpty {
                went = "after the text, before Return"
            } else {
                went = "after the images"
            }
            return "This tab stopped taking input \(went). Check the terminal; Return sends only the rest."
        }
    }

    /// A message for a program that takes images by path: each path quoted, then the text.
    public static func textWithPaths(_ paths: [String], _ text: String) -> String {
        guard !paths.isEmpty else { return text }
        return paths.map(ShellQuote.quote).joined(separator: " ") + " " + text
    }

    /// Programs that log in to another machine: a path on this Mac means nothing there.
    public static let remoteLogins: Set<String> = ["ssh", "mosh", "mosh-client", "autossh", "et"]

    /// The way for a tab: on a server, or local with `agent` running, or `programs` in front (the name typed and the one
    /// it runs, as an alias names ssh; none at the prompt).
    public static func way(remote: Bool, agent: AgentKind?, programs: [String]) -> ImagePaste {
        if remote { return .copyToServer }
        if let agent, controlVAgents.contains(agent) { return .controlV }
        if loggedInElsewhere(programs) { return .elsewhere }
        return .path
    }

    /// Whether one of `programs` logs in to another machine: what is on this Mac (an image, a file's path) means nothing
    /// there.
    public static func loggedInElsewhere(_ programs: [String]) -> Bool {
        programs.contains { remoteLogins.contains(($0 as NSString).lastPathComponent) }
    }

    /// Where pasted images are kept, in the temporary folder: one private folder each, named `prefix` and more.
    public static let parentName = "next-term-paste"
    public static var parent: URL { FileManager.default.temporaryDirectory.appendingPathComponent(parentName, isDirectory: true) }
    public static let prefix = "image-"
    /// How long a kept image stays: the next paste or launch after this removes it.
    public static let kept: TimeInterval = 24 * 60 * 60

    /// `png` written as `pasted-<time>.png` (or the extension given, for a JPEG) in a new private folder in `parent`: the file made 0600, never over a file or
    /// through a link already at its name. `parent` itself must be a folder only this user can enter, not a link to
    /// one elsewhere. A write that fails leaves nothing behind.
    public static func keep(_ png: Data, in parent: URL, at date: Date, fileExtension: String = "png") throws -> URL {
        let folder = try PrivateFolder.make(in: parent, prefix: prefix)
        do {
            guard PrivateFolder.isPrivate(parent.path) else { throw PrivateFolder.NotPrivate(path: parent.path) }
            let name: String = RemoteUpload.imageName(at: date)
            let file = folder.url.appendingPathComponent(fileExtension == "png" ? name : (name as NSString).deletingPathExtension + "." + fileExtension)
            let descriptor: Int32 = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: png)
            try handle.close()
            return file
        } catch {
            folder.remove()
            throw error
        }
    }

    /// The pasted images kept longer than `kept`: removed as Next Term starts and before each paste, so none outlives a
    /// day while Next Term stays open. Nothing in a `parent` that is not a private folder (a link to one elsewhere).
    public static func removeOld(in parent: URL, now: Date) {
        guard PrivateFolder.isPrivate(parent.path) else { return }
        for folder in PrivateFolder.leftovers(in: parent, prefix: prefix, madeBefore: now.addingTimeInterval(-kept)) { folder.remove() }
        // The composer's images for an agent session (SessionAttachments) go after a day too.
        for folder in PrivateFolder.leftovers(in: parent, prefix: SessionAttachments.prefix, madeBefore: now.addingTimeInterval(-kept)) { folder.remove() }
        // So do the chat's pictures (ChatPictureStore): a run that outlives a day writes them again in a new folder.
        for folder in PrivateFolder.leftovers(in: parent, prefix: ChatPictureStore.prefix, madeBefore: now.addingTimeInterval(-kept)) { folder.remove() }
    }
}
