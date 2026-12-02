import Foundation
import NextTermCore

/// The MCP call a tool runs for, so a request waiting for the user on the Mac learns when that call's agent stops waiting:
/// MCPControlServer runs each call in `run(_:)`, and once its caller hangs up (the agent cancelled the call and the bridge
/// shut its socket, or the agent's process ended) it calls `cancel(_:)`. A tool that waits takes `current` as it starts and
/// registers what to do with `onCancel`; a cancel that came before the registration runs it at once.
@MainActor
enum MCPCallScope {
    /// The call being run now, on the main thread; nil outside a socket call (the remote door, the self-test's direct calls).
    private(set) static var current: UUID?
    private static var handlers: [UUID: [() -> Void]] = [:]
    /// Calls cancelled while still running, for a registration that comes after the cancel.
    private static var cancelled = Set<UUID>()

    static func run(_ call: UUID, _ body: () -> Void) {
        let outer = current
        current = call
        defer { current = outer }
        body()
    }

    /// Runs `body` again as `call` (a tool that went on after an asynchronous step).
    static func resume(_ call: UUID?, _ body: () -> Void) {
        guard let call else { return body() }
        run(call, body)
    }

    static func onCancel(_ call: UUID?, _ handler: @escaping () -> Void) {
        guard let call else { return }
        if cancelled.contains(call) { return handler() }
        handlers[call, default: []].append(handler)
    }

    /// The call's caller hung up.
    static func cancel(_ call: UUID) {
        cancelled.insert(call)
        let waiting = handlers.removeValue(forKey: call) ?? []
        for handler in waiting { handler() }
    }

    /// The call was answered: nothing waits on its cancel any more.
    static func end(_ call: UUID) {
        handlers[call] = nil
        cancelled.remove(call)
    }
}

/// The request that holds the one approval slot now (ApprovalSlot): a write tool's window, an import, undo or setup
/// request, or a skill request. A request asked meanwhile is refused at once with `busyText`, naming it.
///
/// A skill request has no time limit (the user may be reviewing its files), so it never blocks the write tools'
/// asks (`countingSkills: false`): a forgotten skill window would otherwise refuse every set_layout or settings_set.
@MainActor
enum ApprovalSlotHolder {
    static func current(countingSkills: Bool = true) -> ApprovalSlot.Holder? {
        if let pending = MCPWriteControl.pending { return pending.holder }
        if let open = MCPImportControl.open { return open.holder }
        if countingSkills, let skill = SkillsMCP.open { return skill.holder }
        return nil
    }

    static func busyText(countingSkills: Bool = true) -> String? {
        current(countingSkills: countingSkills).map { ApprovalSlot.busyText($0, now: Date()) }
    }
}
