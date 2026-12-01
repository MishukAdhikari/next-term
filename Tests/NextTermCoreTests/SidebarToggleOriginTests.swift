import Testing
@testable import NextTermCore

@Suite struct SidebarToggleOriginTests {
    @Test func anOpenNextTermAnnouncedIsNotThePersons() {
        var origin = SidebarToggleOrigin()
        origin.announce("/p/src")
        let first = origin.isPersons("/p/src"), second = origin.isPersons("/p/src")
        #expect(!first)
        #expect(second, "the next open of the same folder is the person's")
    }

    @Test func eachAnnouncementCoversOneChange() {
        var origin = SidebarToggleOrigin()
        origin.announce("/p/src")
        origin.announce("/p/src")
        let answers = [origin.isPersons("/p/src"), origin.isPersons("/p/src"), origin.isPersons("/p/src")]
        #expect(answers == [false, false, true])
    }

    @Test func aChangeNobodyAnnouncedIsThePersons() {
        var origin = SidebarToggleOrigin()
        origin.announce("/p/src")
        let other = origin.isPersons("/p/docs"), announced = origin.isPersons("/p/src")
        #expect(other && !announced)
    }

    @Test func aGroupClosingWithItsProjectFolderIsNotThePersons() {
        var origin = SidebarToggleOrigin()
        let withFolder = origin.isPersons("sessions", closingWithParent: true), byHand = origin.isPersons("sessions")
        #expect(!withFolder && byHand)
    }

    @Test func aNewProjectDropsWhatWasAnnouncedForTheLastOne() {
        var origin = SidebarToggleOrigin()
        origin.announce("/p/build") // a folder that then failed to load: no change ever came
        origin.reset()
        let opened = origin.isPersons("/p/build")
        #expect(opened, "a stale announcement never swallows the person's own open")
    }
}
