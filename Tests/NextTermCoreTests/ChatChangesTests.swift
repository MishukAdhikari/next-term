import Foundation
import Testing
@testable import NextTermCore

/// The chat's Changes (plan 050 U27, R40): the files the agent changed in its last turn and in the session, from the
/// change rows of the chat's blocks.
@Suite struct ChatChangesTests {
    static let folder = "/work/app"

    func prompt(_ id: String) -> ChatBlock { ChatBlock(id: id, content: .prompt(text: "Do it")) }

    func change(_ id: String, _ path: String, added: Int = 1, removed: Int = 0) -> ChatBlock {
        ChatBlock(id: id, content: .change(ChatChange(toolID: "t-" + id, path: path, added: added, removed: removed, created: false)))
    }

    @Test func lastTurnAndSession() {
        let blocks = [
            prompt("p1"), change("c1", "/work/app/A.swift", added: 2), change("c2", "/work/app/B.swift", added: 3, removed: 1),
            prompt("p2"), change("c3", "/work/app/B.swift", added: 1, removed: 1), change("c4", "/work/app/C.swift", added: 4),
        ]
        let changes = ChatChanges.of(blocks, folder: Self.folder)
        #expect(changes.lastTurn.map(\.shown) == ["B.swift", "C.swift"])
        #expect(changes.session.map(\.shown) == ["A.swift", "B.swift", "C.swift"])
        // A file's counts are summed over its changes in the scope.
        #expect(changes.session.first { $0.shown == "B.swift" }.map { [$0.added, $0.removed] } == [4, 2])
        #expect(changes.lastTurn.first { $0.shown == "B.swift" }.map { [$0.added, $0.removed] } == [1, 1])
        #expect(ChatChanges.pill(changes.lastTurn) == "2 files +5 \u{2212}1")
        #expect(ChatChanges.pill(changes.session) == "3 files +10 \u{2212}2")
        #expect(ChatChanges.row(changes.lastTurn[1]) == "C.swift  +4 \u{2212}0")
    }

    @Test func aRevertedFileIsStillListed() {
        let blocks = [
            prompt("p1"), change("c1", "/work/app/A.swift", added: 1, removed: 1),
            change("c2", "/work/app/A.swift", added: 1, removed: 1), change("c3", "/work/app/B.swift"),
        ]
        let changes = ChatChanges.of(blocks, folder: Self.folder)
        #expect(changes.session.map(\.shown) == ["A.swift", "B.swift"])
        #expect(changes.lastTurn.map(\.shown) == ["A.swift", "B.swift"])
    }

    @Test func pathsOutsideTheFolderAreWhole() {
        let blocks = [
            prompt("p1"), change("c1", "/work/app-old/A.swift"), change("c2", "/etc/hosts"), change("c3", "Sources/rel.swift"),
            change("c4", "/work/app/src/in.swift"),
        ]
        let changes = ChatChanges.of(blocks, folder: Self.folder)
        #expect(changes.session.map(\.shown) == ["/work/app-old/A.swift", "/etc/hosts", "Sources/rel.swift", "src/in.swift"])
        // A relative path is the folder's.
        #expect(changes.session[2].path == "/work/app/Sources/rel.swift")
        // Only those inside the repository reach the Git Diff tab.
        #expect(ChatChanges.repositoryPaths(changes.session, root: Self.folder) == ["Sources/rel.swift", "src/in.swift"])
    }

    @Test func aFolderSpelledTheOtherWayIsStillTheFolder() {
        let blocks = [prompt("p1"), change("c1", "/var/folders/x/project/a.txt"), change("c2", "/private/tmp/w/b.txt")]
        #expect(ChatChanges.of(blocks, folder: "/private/var/folders/x/project").session.map(\.shown) == ["a.txt", "/private/tmp/w/b.txt"])
        #expect(ChatChanges.of(blocks, folder: "/tmp/w").session.map(\.shown) == ["/var/folders/x/project/a.txt", "b.txt"])
        #expect(ChatChanges.spellings(of: "/Users/x") == ["/Users/x"])
        #expect(ChatChanges.spellings(of: "/private/varnish") == ["/private/varnish"])
    }

    @Test func aNewPromptKeepsTheLastTurnThatChangedFiles() {
        let blocks = [prompt("p1"), change("c1", "/work/app/A.swift"), prompt("p2")]
        let changes = ChatChanges.of(blocks, folder: Self.folder)
        #expect(changes.lastTurn.map(\.shown) == ["A.swift"])
    }

    @Test func aSubagentsChangesAreItsTurns() {
        let child = change("c9", "/work/app/Sub.swift", added: 7)
        let task = ChatTool(callID: "task1", title: "Task(Tidy)", kind: "think", status: .completed, output: "", expanded: false,
                            children: [child])
        let blocks = [prompt("p1"), change("c1", "/work/app/A.swift"), prompt("p2"), ChatBlock(id: "tool:task1", content: .tool(task))]
        let changes = ChatChanges.of(blocks, folder: Self.folder)
        #expect(changes.lastTurn.map(\.shown) == ["Sub.swift"])
        #expect(changes.session.map(\.shown) == ["A.swift", "Sub.swift"])
    }

    @Test func noChangesIsNone() {
        let changes = ChatChanges.of([prompt("p1"), ChatBlock(id: "m", content: .message(markdown: "Hi", streaming: false))], folder: Self.folder)
        #expect(changes == .none)
        #expect(ChatChanges.pill(changes.lastTurn) == nil)
    }

    @Test func liveChatBlocksGiveTheirChanges() {
        // A Claude transcript's two edits in two turns, through the live chat's blocks.
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        func edit(_ id: String, _ path: String) -> [String] {
            [line(["type": "assistant", "message": ["role": "assistant", "content": [
                ["type": "tool_use", "id": id, "name": "Edit", "input": ["file_path": path, "old_string": "a", "new_string": "b"]]]]]),
             line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]]])]
        }
        let text = [line(["type": "user", "message": ["role": "user", "content": "First"]])] + edit("e1", "/work/app/A.swift")
            + [line(["type": "user", "message": ["role": "user", "content": "Second"]])] + edit("e2", "/work/app/B.swift")
        var reader = LiveChat.Reader(agent: .claude, masks: false)
        let blocks = LiveChat.blocks(reader.feed(Data(text.joined().utf8)))
        let changes = ChatChanges.of(blocks, folder: Self.folder)
        #expect(changes.lastTurn.map(\.shown) == ["B.swift"])
        #expect(changes.session.map(\.shown) == ["A.swift", "B.swift"])
    }
}
