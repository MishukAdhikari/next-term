import AppKit
import NextTermCore

/// A program picks its colours for a light or a dark background. Claude Code in its dark theme draws a diff's unchanged
/// lines in near-white, faint, which vanish on a light look. On a light terminal each cell's text is darkened just
/// enough to read (4.5:1); box drawing keeps the program's colour; on a dark terminal nothing changes. Checked on what
/// is drawn: a terminal of each look, coloured as Next Term colours its tabs, its rows' ink measured against its paper.
extension SelfTest {
    static func contrastChecks(_ c: TerminalWindowController) async {
        // Near-white text, near-white faint text, a near-white box line, then text in the colour of the paper's own text.
        let rows = [
            "\u{1B}[38;2;254;254;247mHHHHHHHH\u{1B}[0m",
            "\u{1B}[2;38;2;255;255;255mHHHHHHHH\u{1B}[0m",
            "\u{1B}[38;2;250;250;250m\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{1B}[0m",
            "\u{1B}[38;2;30;31;34mHHHHHHHH\u{1B}[0m",
        ]
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            let view = NextTermView(frame: NSRect(x: 0, y: 0, width: 720, height: 360))
            let host = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 720, height: 360), styleMask: [.titled],
                                backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.appearance = NSAppearance(named: look)
            host.contentView = view
            host.orderFront(nil)
            defer { host.orderOut(nil); host.contentView = nil }
            Theme.apply(to: view, fontSize: 40) // large, so a stroke is many pixels wide and shows its colour whole
            // A last row in the colour that is 4.5:1 on this paper, set by hand: the picture's colours are the screen's,
            // not sRGB's, so the rows are measured against it, drawn the same way, rather than against numbers.
            let target = exactly(4.5, 0xFEFEF7, on: layerHex(view.nativeBackgroundColor.cgColor) ?? 0)
            let reference = "\u{1B}[38;2;\((target >> 16) & 0xFF);\((target >> 8) & 0xFF);\(target & 0xFF)mHHHHHHHH\u{1B}[0m"
            view.feed(text: (rows + [reference]).joined(separator: "\r\n"))
            view.needsDisplay = true
            _ = await wait(1) { false }

            let paper = layerHex(view.nativeBackgroundColor.cgColor) ?? 0
            let light = name == "light"
            check(view.minimumContrastRatio == (light ? 4.5 : 1), "contrast: a \(name) terminal's text keeps \(light ? "4.5:1" : "the program's colours")",
                  "minimumContrastRatio \(view.minimumContrastRatio), paper \(String(format: "%06X", paper))")
            guard let inks = rowInks(view, rows: rows.count + 1) else {
                check(false, "contrast: the \(name) terminal draws", "no picture"); continue
            }
            let ratios = inks.map { ThemePalette.contrast($0, paper) }
            let detail = zip(inks, ratios).map { String(format: "%06X %.2f", $0, $1) }.joined(separator: ", ")
            if light {
                // As dark as text set by hand at 4.5:1, give or take a pixel's rounding.
                check(ratios[0] >= ratios[4] * 0.97, "contrast: near-white text a dark-theme program draws reads on the light paper (as 4.5:1)", detail)
                check(ratios[1] >= ratios[4] * 0.97, "contrast: near-white faint text (SGR 2) reads on the light paper (as 4.5:1)", detail)
                check(ratios[2] < 1.3, "contrast: a box-drawing line keeps the program's own colour", detail)
            } else {
                check(ratios[0] > 10, "contrast: near-white text on the dark paper is drawn as it is", detail)
                check(ratios[3] < 1.3, "contrast: dark text on the dark paper is left as the program drew it (Dark unchanged)", detail)
            }
        }
    }

    /// `rgb` darkened toward black just to `ratio` on `paper`, found by halving (`ThemePalette.readable` steps past it).
    static func exactly(_ ratio: Double, _ rgb: UInt32, on paper: UInt32) -> UInt32 {
        func darkened(_ k: Double) -> UInt32 {
            func c(_ shift: UInt32) -> UInt32 { UInt32((Double((rgb >> shift) & 0xFF) * (1 - k)).rounded()) }
            return c(16) << 16 | c(8) << 8 | c(0)
        }
        var (low, high) = (0.0, 1.0)
        for _ in 0..<30 {
            let mid = (low + high) / 2
            if ThemePalette.contrast(darkened(mid), paper) >= ratio { high = mid } else { low = mid }
        }
        return darkened(high)
    }

    /// For each of the first `rows` rows, the drawn colour farthest from the paper in its first eight cells.
    @MainActor static func rowInks(_ view: NextTermView, rows: Int) -> [UInt32]? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let cell = view.cellSize
        guard let paper = layerHex(view.nativeBackgroundColor.cgColor) else { return nil }
        return (0..<rows).map { row in
            var ink = paper
            var best = 1.0
            let top = Int(CGFloat(row) * cell.height * scale), bottom = Int(CGFloat(row + 1) * cell.height * scale)
            for y in top..<min(bottom, rep.pixelsHigh) {
                for x in 0..<min(Int(8 * cell.width * scale), rep.pixelsWide) {
                    guard let colour = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    // The paper is the layer's, not in the picture: each pixel is laid over it, as the screen shows it.
                    let a = colour.alphaComponent
                    func over(_ c: CGFloat, _ shift: UInt32) -> UInt32 {
                        UInt32((c * 255 * a + CGFloat((paper >> shift) & 0xFF) * (1 - a)).rounded())
                    }
                    let hex = over(colour.redComponent, 16) << 16 | over(colour.greenComponent, 8) << 8 | over(colour.blueComponent, 0)
                    let ratio = ThemePalette.contrast(hex, paper)
                    if ratio > best { best = ratio; ink = hex }
                }
            }
            return ink
        }
    }
}
