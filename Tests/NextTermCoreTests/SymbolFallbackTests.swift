import AppKit
import CoreText
import Foundation
import Testing
@testable import NextTermCore

/// The terminal's fonts with the bundled symbols font in their cascade list, made as Theme.terminalFont makes them:
/// the prompt icons Oh My Zsh, powerlevel10k and Starship print are drawn from it, and letters from the chosen font.
@Suite struct SymbolFallbackTests {
    static let fontFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/Fonts").appendingPathComponent(SymbolFallback.fileName)

    /// The git branch, a thin separator, the git logo, an open folder, and a plane-15 Material Design icon.
    static let icons = ["\u{E0A0}", "\u{E0B1}", "\u{E0B3}", "\u{F1D3}", "\u{F07C}", "\u{F0A1A}"]

    /// The default faces (the system's SF Mono, JetBrains Mono when installed) and a chosen family.
    static func bases() -> [NSFont] {
        var fonts = [NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]
        if let menlo = NSFont(name: "Menlo-Regular", size: 13) { fonts.append(menlo) }
        if let jetBrains = NSFont(name: "JetBrainsMono-Regular", size: 13) { fonts.append(jetBrains) }
        return fonts
    }

    static var cascade: [CTFontDescriptor] { SymbolFallback.cascade(from: fontFile) }

    /// As Theme.terminalStyles: SwiftTerm's bold, italic and bold italic, made by NSFontManager.
    static func styles(_ font: CTFont) -> [CTFont] {
        let traits: [NSFontTraitMask] = [.boldFontMask, .italicFontMask, [.boldFontMask, .italicFontMask]]
        return traits.map { NSFontManager.shared.convert(font as NSFont, toHaveTrait: $0) as CTFont }
    }

    static func terminalFont(_ base: NSFont) -> CTFont { SymbolFallback.font(base as CTFont, cascade: cascade, styles: styles) }

    @Test func theBundledFileIsTheSymbolsFont() {
        #expect(FileManager.default.fileExists(atPath: Self.fontFile.path))
        let names = Self.cascade.map { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
        #expect(names == [SymbolFallback.postScriptName])
    }

    @Test func iconsResolveToTheSymbolsFontAndLettersToTheBase() {
        for base in Self.bases() {
            let font = Self.terminalFont(base)
            let own = CTFontCopyPostScriptName(base as CTFont) as String
            for icon in Self.icons {
                let range = CFRange(location: 0, length: (icon as NSString).length)
                let resolved = CTFontCopyPostScriptName(CTFontCreateForString(font, icon as CFString, range)) as String
                #expect(resolved == SymbolFallback.postScriptName, "\(own) U+\(String(icon.unicodeScalars.first!.value, radix: 16, uppercase: true))")
            }
            // ASCII keeps the chosen face, with its own size and width.
            let ascii = CTFontCopyFamilyName(CTFontCreateForString(font, "A" as CFString, CFRange(location: 0, length: 1))) as String
            #expect(ascii == CTFontCopyFamilyName(font) as String, "\(own)")
            #expect(CTFontGetSize(font) == base.pointSize)
            #expect(abs((font as NSFont).maximumAdvancement.width - base.maximumAdvancement.width) < 0.01, "\(own)")
            #expect(abs(CTFontGetAscent(font) - base.ascender) < 0.01 && abs(CTFontGetDescent(font) + base.descender) < 0.01, "\(own)")
        }
    }

    /// The terminal draws a row as one CoreText line, with bold and italic made by NSFontManager from its font: every
    /// icon cell is drawn from the symbols font, never LastResort's box, and the letters around it from the face.
    @Test func aRowDrawsIconsFromTheSymbolsFontInEveryStyle() {
        let row = "x" + Self.icons.joined(separator: "y") + "z"
        for base in Self.bases() {
            let font = Self.terminalFont(base) as NSFont
            for style in [font] + Self.styles(font as CTFont).map({ $0 as NSFont }) {
                let drawn = SymbolFallback.drawingFonts(row, in: style as CTFont)
                let characters = Array(row)
                #expect(drawn.count == characters.count, "\(style.fontName)")
                for (character, name) in zip(characters, drawn) {
                    let icon = Self.icons.contains(String(character))
                    #expect(icon ? name == SymbolFallback.postScriptName : name == style.fontName,
                            "\(style.fontName): \(String(character.unicodeScalars.first!.value, radix: 16)) drawn with \(name)")
                }
                #expect(style.familyName == font.familyName, "\(style.fontName) is the face's own family")
            }
        }
    }

    /// A font with icons of its own keeps them: the cascade is only for what it lacks.
    @Test func aFontsOwnGlyphWins() {
        // Menlo has U+2192; the symbols font's cascade must not take it over.
        guard let menlo = NSFont(name: "Menlo-Regular", size: 13) else { return }
        let font = Self.terminalFont(menlo)
        #expect(SymbolFallback.drawingFonts("\u{2192}", in: font) == ["Menlo-Regular"])
    }

    @Test func noFileLeavesTheFontAsItWas() {
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)/\(SymbolFallback.fileName)")
        #expect(SymbolFallback.cascade(from: missing).isEmpty)
        #expect(SymbolFallback.cascade(from: nil).isEmpty)
        let base = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        #expect(SymbolFallback.font(base as CTFont, cascade: []) === (base as CTFont))
    }
}
