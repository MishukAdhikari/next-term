import Foundation

/// One bridge's (`nxtrm mcp`) calls to the app in flight, so the agent's cancel reaches the app: at a
/// `notifications/cancelled` (Esc in Claude Code) the bridge shuts the call's socket down, the app sees its caller hang
/// up (MCPControlServer), and a request waiting for the user on the Mac stops waiting for that call, so its window
/// closes soon instead of holding every later approval (ApprovalWatch). A call cancelled before its socket opens never
/// opens one.
public final class MCPCallCancels: @unchecked Sendable {
    /// One call: the socket of its try in flight, and whether it was cancelled.
    public final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var socket: Int32 = -1
        private var cancelled = false

        public init() {}

        public var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        /// The try's socket, shut down if the call is cancelled while it is in use. False: cancelled already, so the
        /// try should not start.
        public func use(_ fd: Int32) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { return false }
            socket = fd
            return true
        }

        /// The try ended: its socket is about to close, and a cancel no longer touches it.
        public func release() {
            lock.lock()
            socket = -1
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            if socket >= 0 { _ = shutdown(socket, SHUT_RDWR) }
        }
    }

    private let lock = NSLock()
    private var running: [(id: MCPProgress.Token?, handle: Handle)] = []

    public init() {}

    /// A `tools/call` read: its handle, kept by its request id until `end`.
    public func begin(_ message: [String: Any]) -> Handle {
        let handle = Handle()
        let id = message["id"].flatMap { MCPProgress.Token(json: $0) }
        lock.lock()
        running.append((id: id, handle: handle))
        lock.unlock()
        return handle
    }

    public func end(_ handle: Handle) {
        lock.lock()
        running.removeAll { $0.handle === handle }
        lock.unlock()
    }

    /// `notifications/cancelled`: the call it names (`params.requestId`) is cancelled. Any other message changes nothing.
    /// True when it named a call in flight.
    @discardableResult
    public func cancel(_ message: [String: Any]) -> Bool {
        guard message["method"] as? String == "notifications/cancelled",
              let requestID = (message["params"] as? [String: Any])?["requestId"],
              let id = MCPProgress.Token(json: requestID) else { return false }
        lock.lock()
        let named = running.filter { $0.id == id }.map { $0.handle }
        lock.unlock()
        named.forEach { $0.cancel() }
        return !named.isEmpty
    }
}
