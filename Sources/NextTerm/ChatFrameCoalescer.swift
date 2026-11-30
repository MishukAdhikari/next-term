import AppKit
import QuartzCore

/// Gathers a chat's changes and applies them once a display frame (plan 050 KTD8): the feed may report many reads in a
/// frame (a reply streaming, a burst of tool lines), and the chat is built and drawn once for all of them. On macOS 14
/// and later it rides the view's display link, which runs only while a change waits and pauses when none does, at 30
/// to 60 Hz. On macOS 13 it runs once the run loop has nothing else to do (a `CFRunLoopObserver` before it waits), which
/// gathers a burst the same way. Main thread.
@MainActor
final class ChatFrameCoalescer: NSObject {
    private weak var view: NSView?
    private let action: () -> Void
    /// The display link (a `CADisplayLink`, macOS 14 and later), made on first use.
    private var link: AnyObject?
    private var observer: CFRunLoopObserver?
    /// A change waits for the next frame.
    private(set) var pending = false

    init(view: NSView, action: @escaping () -> Void) {
        self.view = view
        self.action = action
    }

    /// A change came: it is applied on the next frame, with any other that comes before it.
    func mark() {
        guard !pending else { return }
        pending = true
        resume()
    }

    /// What waits, applied now (the chat shows again, or a click needs it at once).
    func flush() {
        guard pending else { return }
        pending = false
        pause()
        action()
    }

    /// Nothing is applied any more: the view left its window (the display link holds this until it is invalidated; a
    /// later `mark` makes another).
    func stop() {
        pending = false
        pause()
        if #available(macOS 14, *), let link = link as? CADisplayLink { link.invalidate() }
        link = nil
    }

    private func resume() {
        if #available(macOS 14, *), let view {
            let link: CADisplayLink
            if let made = self.link as? CADisplayLink {
                link = made
            } else {
                link = view.displayLink(target: self, selector: #selector(frame(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                self.link = link
            }
            link.isPaused = false
            return
        }
        guard observer == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    private func pause() {
        if #available(macOS 14, *), let link = link as? CADisplayLink { link.isPaused = true }
        if let observer {
            CFRunLoopObserverInvalidate(observer)
            self.observer = nil
        }
    }

    @objc private func frame(_ link: AnyObject) { tick() }

    private func tick() {
        guard pending else { return pause() }
        pending = false
        pause()
        action()
    }
}
