#if DEBUG
import AppKit
import NextTermCore

/// The chat for keyboard and VoiceOver users (plan 050 U18), in the live chat self-test's own view:
/// - VoiceOver's press on the plan row scrolls the plan into view;
/// - the Messages rotor goes from one message to the next, and back;
/// - a turn's end is said once.
extension SelfTest {
    @MainActor static func liveChatAccessibilityCheck(_ chat: LiveChatView) {
        let base = chat.shownBlocks
        let plan = ChatBlock(id: "selftest-a11y-plan", content: .plan([ACPSession.PlanEntry(content: "Read the config", status: .pending),
                                                                       ACPSession.PlanEntry(content: "Fix the build", status: .inProgress)]))
        let filler = (0..<40).map { index in
            ChatBlock(id: "selftest-a11y-\(index)", content: .message(markdown: "Message \(index) of the accessibility check.", streaming: false))
        }
        chat.transcript.show(base + [plan] + filler, sizes: LiveChatView.sizes, offersTerminal: true)
        chat.layoutSubtreeIfNeeded()
        chat.transcript.scrollToEnd()

        // The plan row, pressed as VoiceOver presses it: the plan comes into view.
        let wasHidden = chat.planRow.isHidden
        chat.planRow.isHidden = false
        let pressed = chat.planRow.accessibilityPerformPress()
        chat.planRow.isHidden = wasHidden
        let textView = chat.transcript.textView
        var planShows = false
        if let range = chat.transcript.range(of: plan.id), let layout = textView.layoutManager, let container = textView.textContainer {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y
            planShows = textView.visibleRect.intersects(rect)
        }
        check(pressed && planShows, "chat: VoiceOver\u{2019}s press on the plan row scrolls the plan into view",
              "pressed \(pressed), shows \(planShows)")
        check(chat.planRow.accessibilityRole() == .button, "chat: the plan row is a button to VoiceOver")

        // The Messages rotor: from one message to the next, and from that one back.
        let rotors = textView.accessibilityCustomRotors().map(\.label)
        check(rotors == ["Messages", "Tool calls", "Errors", "Changes"], "chat: the conversation offers four rotors",
              rotors.joined(separator: ", "))
        let first = chat.transcript.range(of: filler[3].id), second = chat.transcript.range(of: filler[4].id)
        let next = chat.transcript.rotorStep(.messages, from: first, forward: true)
        let back = chat.transcript.rotorStep(.messages, from: second, forward: false)
        check(next?.range == second && back?.range == first && next?.label == "\(chat.identity.name): Message 4 of the accessibility check.",
              "chat: the Messages rotor gives the next message from one, and the one before from the next, by its agent and its words",
              "next \(String(describing: next)), back \(String(describing: back))")
        if let rotor = textView.accessibilityCustomRotors().first, let first {
            let parameters = NSAccessibilityCustomRotor.SearchParameters()
            let current = NSAccessibilityCustomRotor.ItemResult(targetElement: textView)
            current.targetRange = first
            parameters.currentItem = current
            parameters.searchDirection = .next
            let found = chat.transcript.rotor(rotor, resultFor: parameters)
            check(found?.targetRange == second, "chat: VoiceOver\u{2019}s own rotor search finds the next message",
                  String(describing: found?.targetRange))
        }

        // A turn's end: said once, at medium priority, while the window is key; a window behind keeps it to say later.
        let state = ChatViewState.of(chat.tab.id)
        let saved = (state.announcedTurn, state.lookedForTurnEnd, state.turnToSay)
        defer { (state.announcedTurn, state.lookedForTurnEnd, state.turnToSay) = saved }
        state.lookedForTurnEnd = true
        let said = LiveChatView.announcedTurns.count
        let ended = base + [ChatBlock(id: "selftest-a11y-end", content: .turnEnded(words: "Done", usage: nil, reason: .endTurn))]
        chat.noteTurnEnd(in: ended)
        chat.noteTurnEnd(in: ended)
        let key = chat.window?.isKeyWindow == true
        check(key ? LiveChatView.announcedTurns.count == said + 1 && LiveChatView.announcedTurns.last?.hasSuffix(": Done") == true
                  : state.turnToSay?.hasSuffix(": Done") == true,
              "chat: a turn\u{2019}s end is said to VoiceOver once", "key \(key), said \(LiveChatView.announcedTurns.suffix(2))")
    }
}
#endif
