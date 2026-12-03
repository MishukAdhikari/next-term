import Testing
@testable import NextTermCore

/// ⇧↩ and ⌥↩ reach an agent in a terminal tab as a new line.
@Suite struct AgentNewlineKeyTests {
    func bytes(shift: Bool = false, option: Bool = false, command: Bool = false, control: Bool = false, kitty: Bool = false,
               agent: Bool = true, isReturn: Bool = true) -> [UInt8]? {
        AgentNewlineKey.bytes(isReturn: isReturn, shift: shift, option: option, command: command, control: control,
                              kittyKeyboard: kitty, agentInFront: agent)
    }

    @Test func shiftOrOptionReturnIsEscReturnForAnAgent() {
        #expect(bytes(shift: true) == [0x1B, 0x0D])
        #expect(bytes(option: true) == [0x1B, 0x0D])
    }

    @Test func everythingElseGoesAsItWould() {
        #expect(bytes() == nil) // Return sends the prompt
        #expect(bytes(shift: true, agent: false) == nil) // a shell, or another program
        #expect(bytes(shift: true, kitty: true) == nil) // the terminal encodes it in the kitty protocol
        #expect(bytes(shift: true, option: true) == nil)
        #expect(bytes(shift: true, command: true) == nil) // ⇧⌘↩ is Maximize Pane
        #expect(bytes(option: true, control: true) == nil)
        #expect(bytes(shift: true, isReturn: false) == nil)
    }
}
