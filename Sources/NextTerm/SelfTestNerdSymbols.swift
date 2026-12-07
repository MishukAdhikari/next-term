import AppKit
import NextTermCore
import NextTermScreen
import SwiftTerm

#if DEBUG
/// Prompt icons in a local zsh tab: the glyphs Oh My Zsh, powerlevel10k and Starship print (the git branch U+E0A0,
/// the thin separators U+E0B1 and U+E0B3, Nerd Font icons U+F1D3, U+F07C and U+F0A1A) printed by a real command, and
/// each of those cells drawn from the bundled symbols font, plain and bold, never macOS's LastResort box; the letters
/// beside them from the terminal's own face.
extension SelfTest {
    static func nerdSymbolsChecks(_ c: TerminalWindowController, proj: URL) async {
        let tab = c.addTab(directory: proj.path)
        guard await wait(20, { tab.status.integrated }) else { return check(false, "nerd symbols: a zsh tab starts") }
        let view = tab.view
        let icons: [Character] = ["\u{E0A0}", "\u{E0B1}", "\u{E0B3}", "\u{F1D3}", "\u{F07C}", "\u{F0A1A}"]
        view.send(txt: "echo $'NERD \\ue0a0 \\ue0b1 \\ue0b3 \\uf1d3 \\uf07c \\U000f0a1a END'; echo $'\\e[1mBOLD \\ue0a0 \\uf1d3 \\U000f0a1a END\\e[0m'\r")
        let terminal = view.getTerminal()
        func row(_ start: String) -> Int? {
            (0..<terminal.rows).first { terminal.getLine(row: $0)?.screenText(in: terminal).hasPrefix(start + " ") == true }
        }
        guard await wait(10, { row("NERD") != nil && row("BOLD") != nil }) else {
            return check(false, "nerd symbols: the icons are printed", tab.screenTail(8).joined(separator: " | "))
        }
        let plainRow = row("NERD") ?? 0
        let boldRow = row("BOLD") ?? 0
        // The row's cells as SwiftTerm draws them: a character outside its compact codes (U+F0A1A) is in the terminal's
        // own table, which a cell alone doesn't reach.
        func text(_ row: Int) -> String {
            terminal.getLine(row: row)?.translateToString(trimRight: true) { terminal.getCharacter(for: $0) } ?? ""
        }
        let plainText = text(plainRow)
        let cells = plainText.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
        check(plainText == "NERD " + icons.map(String.init).joined(separator: " ") + " END",
              "nerd symbols: each icon takes one cell, as the shell printed it", cells)
        await screenshot(c, suffix: "nerd-symbols")

        let font = view.font
        check(font.familyName == Theme.terminalFont(size: font.pointSize).familyName,
              "nerd symbols: the tab's face is the terminal font", font.fontName)
        // As SwiftTerm draws: a row is one CoreText line in the cell's font; bold is NSFontManager's bold of the face.
        let bold = NSFontManager.shared.convert(font, toHaveTrait: [.boldFontMask])
        let boldCell = terminal.getLine(row: boldRow).map { $0[5].attribute.style.contains(.bold) } ?? false
        check(boldCell, "nerd symbols: the second line's cells are bold")
        for (name, text, face) in [("plain", plainText, font), ("bold", text(boldRow), bold)] {
            let drawn = SymbolFallback.drawingFonts(text, in: face as CTFont)
            let pairs = Array(zip(Array(text), drawn))
            let iconFonts = pairs.filter { icons.contains($0.0) }.map(\.1)
            check(!iconFonts.isEmpty && iconFonts.allSatisfy { $0 == SymbolFallback.postScriptName },
                  "nerd symbols: \(name) icon cells are drawn from the symbols font, not LastResort", iconFonts.joined(separator: ", "))
            let letterFonts = Set(pairs.filter { $0.0.isLetter }.map(\.1))
            check(letterFonts == [face.fontName], "nerd symbols: \(name) letters keep the face", letterFonts.sorted().joined(separator: ", "))
        }
        note("nerd symbols: face \(font.fontName) (\(font.familyName ?? "?")), bold \(bold.fontName), file \(Theme.symbolsFontURL?.path ?? "none")")
        c.remove(tab)
    }
}
#endif
