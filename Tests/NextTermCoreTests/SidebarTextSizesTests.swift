import Testing
@testable import NextTermCore

@Suite struct SidebarTextSizesTests {
    @Test func mediumIsTheSidebarAsItWasDesigned() {
        let medium = SidebarTextSizes(scale: .medium)
        #expect(medium.title == 13 && medium.name == 12.5 && medium.body == 12 && medium.detail == 11.5)
        #expect(medium.small == 11 && medium.badge == 10)
        #expect(medium.symbolLarge == 13 && medium.symbol == 12 && medium.symbolSmall == 11 && medium.symbolMini == 10)
        #expect(medium.chevron == 8 && medium.dot == 7)
        #expect(medium.row == 24 && medium.rowIcon == 15 && medium.fileIcon == 16)
        #expect(medium.bar == 28 && medium.barButton == 22 && medium.listRow == 26 && medium.noteRow == 20)
    }

    @Test func largeIsLargerAndSmallSmallerInEveryRole() {
        let small = SidebarTextSizes(scale: .small), medium = SidebarTextSizes(scale: .medium)
        let large = SidebarTextSizes(scale: .large)
        for (s, m, l) in zip3(small.all, medium.all, large.all) {
            #expect(s <= m && m < l)
        }
        #expect(small.row < medium.row && small.name < medium.name)
        #expect(small.all.min() ?? 0 >= 7)
        #expect([small.title, small.name, small.body, small.detail, small.small, small.badge].allSatisfy { $0 >= 9 })
    }

    @Test func textSizesAreHalfPointsAndLengthsWholePoints() {
        for scale in [SidebarTextScale.small, .large] {
            let sizes = SidebarTextSizes(scale: scale)
            for value in [sizes.title, sizes.name, sizes.body, sizes.detail, sizes.small, sizes.badge] {
                #expect((value * 2).rounded() == value * 2)
            }
            for value in [sizes.row, sizes.rowIcon, sizes.fileIcon, sizes.bar, sizes.barButton, sizes.listRow, sizes.noteRow] {
                #expect(value.rounded() == value)
            }
        }
    }

    @Test func asMacOSTakesTheSystemsSize() {
        #expect(SidebarTextSizes(scale: .asMacOS, system: .large) == SidebarTextSizes(scale: .large))
        #expect(SidebarTextSizes(scale: .asMacOS, system: .small) == SidebarTextSizes(scale: .small))
        #expect(SidebarTextSizes(scale: .asMacOS) == SidebarTextSizes(scale: .medium))
        // A chosen size is kept whatever the system says.
        #expect(SidebarTextSizes(scale: .medium, system: .large) == SidebarTextSizes(scale: .medium))
    }

    @Test func theSettingReadsBackAndAnUnknownValueIsAsMacOS() {
        for scale in SidebarTextScale.allCases { #expect(SidebarTextScale(stored: scale.rawValue) == scale) }
        #expect(SidebarTextScale(stored: "huge") == .asMacOS)
        #expect(SidebarTextScale(stored: nil) == .asMacOS)
        #expect(SidebarTextScale.allCases.map(\.rawValue) == ["system", "small", "medium", "large"])
        #expect(SidebarTextScale.asMacOS.title == "As macOS")
    }

    private func zip3(_ a: [Double], _ b: [Double], _ c: [Double]) -> [(Double, Double, Double)] {
        (0..<min(a.count, b.count, c.count)).map { (i: Int) -> (Double, Double, Double) in (a[i], b[i], c[i]) }
    }
}
