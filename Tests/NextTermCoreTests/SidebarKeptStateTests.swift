import Foundation
import Testing
@testable import NextTermCore

@Suite struct SidebarKeptStateTests {
    private func entry(closed: Set<SidebarGroupID> = [], open: [String] = []) -> (inout SidebarKeptState.Entry) -> Void {
        { (entry: inout SidebarKeptState.Entry) in entry.closedGroups = closed; entry.openFolders = open }
    }

    @Test func aProjectsStateGoesToPreferencesAndBack() {
        let kept = SidebarKeptState().updating("/Users/me/app", now: 10, entry(closed: [.sessions, .databases], open: ["src", "src/app"]))
        let back = SidebarKeptState(propertyList: kept.propertyList)
        #expect(back == kept)
        #expect(back.entry(for: "/Users/me/app")?.closedGroups == [.sessions, .databases])
        #expect(back.entry(for: "/Users/me/app")?.openFolders == ["src", "src/app"])
    }

    @Test func whatIsNotStateIsLeftOutOnRead() {
        let list: [String: Any] = [
            "/a": ["closedGroups": ["sessions", "nonsense", 3], "openFolders": ["src", "/etc", "../up", "a/../b", "", 7, "ok/dir"], "setAt": 1.0],
            "/b": "not a dictionary",
            "/c": ["closedGroups": [], "openFolders": [], "setAt": 2.0],
        ]
        let kept = SidebarKeptState(propertyList: list)
        #expect(kept.entry(for: "/a")?.closedGroups == [.sessions])
        #expect(kept.entry(for: "/a")?.openFolders == ["src", "ok/dir"])
        #expect(kept.entry(for: "/b") == nil)
        #expect(kept.entry(for: "/c") == nil, "an entry with nothing closed and nothing open is not kept")
    }

    @Test func anEntryLeftEmptyGoes() {
        var kept = SidebarKeptState().updating("/a", now: 1, entry(closed: [.run]))
        kept = kept.updating("/a", now: 2, entry())
        #expect(kept.entry(for: "/a") == nil && kept.propertyList.isEmpty)
    }

    @Test func atMost50ProjectsTheLeastRecentlySetGoingFirst() {
        var kept = SidebarKeptState()
        for index in 0..<51 { kept = kept.updating("/p\(index)", now: Double(index), entry(closed: [.run])) }
        #expect(kept.entry(for: "/p0") == nil && kept.entry(for: "/p1") != nil && kept.entry(for: "/p50") != nil)
        #expect(SidebarKeptState(propertyList: kept.propertyList) == kept)
    }

    @Test func tiesGoByFolderName() {
        var kept = SidebarKeptState()
        for index in 0..<51 { kept = kept.updating(String(format: "/p%02d", index), now: 5, entry(closed: [.run])) }
        #expect(kept.entry(for: "/p00") == nil && kept.entry(for: "/p50") != nil)
    }

    @Test func atMost200OpenFoldersTheMostRecentKept() {
        let folders: [String] = (0..<201).map { (index: Int) -> String in "dir\(index)" }
        let kept = SidebarKeptState().updating("/a", now: 1, entry(open: folders))
        let open = kept.entry(for: "/a")?.openFolders ?? []
        #expect(open.count == 200 && open.first == "dir1" && open.last == "dir200")
    }

    @Test func aFolderKeyIsKeptAsGiven() {
        let kept = SidebarKeptState().updating("/Volumes/Gone/app", now: 1, entry(closed: [.services]))
        #expect(SidebarKeptState(propertyList: kept.propertyList).entry(for: "/Volumes/Gone/app")?.closedGroups == [.services])
    }

    @Test func updatingKeepsWhatTheChangeLeavesAlone() {
        var kept = SidebarKeptState().updating("/a", now: 1, entry(closed: [.run], open: ["src"]))
        kept = kept.updating("/a", now: 2) { (entry: inout SidebarKeptState.Entry) in entry.closedGroups.insert(.sessions) }
        #expect(kept.entry(for: "/a")?.closedGroups == [.run, .sessions] && kept.entry(for: "/a")?.openFolders == ["src"])
        #expect(kept.entry(for: "/a")?.setAt == 2)
    }
}
