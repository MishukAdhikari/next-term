import CoreText
import Foundation

/// Prompt glyphs for every terminal font: the Powerline and Nerd Font icons that Oh My Zsh, powerlevel10k,
/// Starship and the like print (the git branch U+E0A0, the thin separators U+E0B1 and U+E0B3, folder and
/// logo icons) sit in Unicode's Private Use Area, which most fonts leave empty, so macOS draws its LastResort box.
/// Next Term carries the symbols-only Nerd Font (Resources/Fonts) and puts it at the end of the terminal font's
/// cascade list: CoreText turns to it only for a character the chosen font has no glyph for, so a font with its
/// own icons (a full Nerd Font) keeps them.
///
/// Nothing is registered with the system or the process, and nothing is read at launch: the file is opened the
/// first time a terminal font is made, once, and CoreText maps it lazily. A missing or unreadable file leaves the
/// terminal font as it was.
public enum SymbolFallback {
    /// The bundled file's name, in Resources/Fonts.
    public static let fileName = "SymbolsNerdFontMono-Regular.ttf"
    /// Its PostScript name, which CoreText reports for a glyph drawn from it.
    public static let postScriptName = "SymbolsNFM"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: [URL: [CTFontDescriptor]] = [:]

    /// The font's descriptors, read from `url` the first time and kept; none when there is no file or it is no font.
    public static func cascade(from url: URL?) -> [CTFontDescriptor] {
        guard let url else { return [] }
        lock.lock()
        defer { lock.unlock() }
        if let known = loaded[url] { return known }
        let found: [CTFontDescriptor] = FileManager.default.fileExists(atPath: url.path)
            ? (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]) ?? []
            : []
        loaded[url] = found
        return found
    }

    /// `base` with `cascade` after its own cascade list, for the glyphs it lacks.
    ///
    /// The system's monospaced face (SF Mono, as `monospacedSystemFont` gives it) is a UI font: CoreText's line
    /// layout sends Private Use Area characters in it to the system's own fallback and never reaches a cascade list.
    /// So that face is made again from the same outlines and variation (same name, metrics and widths), which does
    /// take one. Only when `styles` (the bold, italic and bold italic the terminal will make from it, as AppKit's
    /// NSFontManager makes them) are still faces of its family with its width: CoreText's own trait copy of such a
    /// face is Times, so a check that fails leaves the face as it was. No `styles`, no rebuild.
    public static func font(_ base: CTFont, cascade: [CTFontDescriptor], styles: ((CTFont) -> [CTFont])? = nil) -> CTFont {
        guard !cascade.isEmpty else { return base }
        let own: [CTFontDescriptor] = (CTFontCopyAttribute(base, kCTFontCascadeListAttribute) as? [CTFontDescriptor]) ?? []
        let attributes: [CFString: Any] = [kCTFontCascadeListAttribute: own + cascade]
        let extra = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        if let styles, isSystemUIFont(base) {
            let rebuilt = CTFontCreateWithGraphicsFont(CTFontCopyGraphicsFont(base, nil), CTFontGetSize(base), nil, extra)
            if sameCells(rebuilt, base, styles: styles(rebuilt)) { return rebuilt }
        }
        return CTFontCreateCopyWithAttributes(base, 0, nil, extra)
    }

    /// A system UI face: its descriptor names a UI usage, or its PostScript name is a hidden one (a leading dot).
    static func isSystemUIFont(_ font: CTFont) -> Bool {
        let usage = CTFontDescriptorCopyAttribute(CTFontCopyFontDescriptor(font), "NSCTFontUIUsageAttribute" as CFString)
        return usage != nil || (CTFontCopyPostScriptName(font) as String).hasPrefix(".")
    }

    /// The rebuilt face draws the same cells as the system's: width, ascent and descent, and styles of its own family
    /// and width.
    private static func sameCells(_ rebuilt: CTFont, _ base: CTFont, styles: [CTFont]) -> Bool {
        func width(_ font: CTFont) -> Double {
            var glyph = CGGlyph(0)
            var character = UniChar(0x4D) // M
            guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) else { return -1 }
            return CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
        }
        guard abs(width(rebuilt) - width(base)) < 0.01,
              abs(CTFontGetAscent(rebuilt) - CTFontGetAscent(base)) < 0.01,
              abs(CTFontGetDescent(rebuilt) - CTFontGetDescent(base)) < 0.01, !styles.isEmpty else { return false }
        let family = CTFontCopyFamilyName(rebuilt) as String
        return styles.allSatisfy { CTFontCopyFamilyName($0) as String == family && abs(width($0) - width(base)) < 0.01 }
    }

    /// The PostScript name of the font CoreText's line layout draws each character of `text` with, in `font`, as the
    /// terminal draws a row.
    public static func drawingFonts(_ text: String, in font: CTFont) -> [String] {
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attributed)
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        var names: [String] = []
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let name = attributes[kCTFontAttributeName as String].map { CTFontCopyPostScriptName($0 as! CTFont) as String } ?? "?"
            let range = CTRunGetStringRange(run)
            let characters = (text as NSString).substring(with: NSRange(location: range.location, length: range.length)).count
            names.append(contentsOf: Array(repeating: name, count: characters))
        }
        return names
    }
}
