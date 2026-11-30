import Foundation
import Testing
@testable import NextTermCore

/// The chat's colours read on its paper in every bundled theme, light and dark (plan 050 R35): text at 4.5:1, the
/// change counts and the failed mark at 3:1; more with Increase Contrast.
@Suite struct ChatContrastTests {
    @Test func everyThemeReads() {
        for palette in ThemePalette.builtIn {
            for ink in ChatInk.allCases {
                let ratio = ThemePalette.contrast(palette.chat(ink), palette.background)
                #expect(ratio >= ink.ratio(), "\(palette.name) \(ink): \(ratio)")
            }
        }
    }

    @Test func theDimTextAndTheMarksMeetWCAG() {
        for palette in ThemePalette.builtIn {
            let background = palette.background
            #expect(ThemePalette.contrast(palette.chat(.dim), background) >= 4.5, "\(palette.name) dim")
            #expect(ThemePalette.contrast(palette.chat(.quiet), background) >= 4.5, "\(palette.name) quiet")
            for ink in [ChatInk.added, .removed, .failed] {
                #expect(ThemePalette.contrast(palette.chat(ink), background) >= 3, "\(palette.name) \(ink)")
            }
            // A failure's words are text: they read as text does.
            #expect(ThemePalette.contrast(palette.chat(.failed), background) >= 4.5, "\(palette.name) failed words")
        }
    }

    @Test func increaseContrastAsksMore() {
        for palette in ThemePalette.builtIn {
            #expect(ThemePalette.contrast(palette.chat(.dim, increaseContrast: true), palette.background) >= 7, "\(palette.name)")
            #expect(ThemePalette.contrast(palette.chat(.added, increaseContrast: true), palette.background) >= 4.5, "\(palette.name)")
        }
    }

    /// A colour that reads already is left as the theme made it.
    @Test func aReadableTokenIsKept() {
        let dark = ThemePalette.nextDark
        #expect(dark.chat(.text) == dark.text)
        #expect(dark.chat(.dim) == dark.textDim)
        // The quiet marks are lifted, not replaced: a light theme's stays darker than its text.
        let light = ThemePalette.nextLight
        #expect(ThemePalette.luminance(light.chat(.faint)) > ThemePalette.luminance(light.text))
    }

    @Test func marksAndTextAreTold() {
        #expect(ChatInk.dim.isText && ChatInk.failed.isText && ChatInk.link.isText)
        #expect(!ChatInk.added.isText && !ChatInk.removed.isText && !ChatInk.faint.isText)
        #expect(ChatInk.dim.ratio() == 4.5 && ChatInk.added.ratio() == 3)
    }
}
