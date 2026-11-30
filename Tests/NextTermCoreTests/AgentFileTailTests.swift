import Foundation
import Testing
@testable import NextTermCore

/// One session file followed as it grows, its records folded into the budget's total and the usage line (plan 050 U3).
@Suite struct AgentFileTailTests {
    private static func assistant(_ id: String, input: Int, output: Int) -> String {
        #"{"type":"assistant","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"cache_creation_input_tokens":0,"cache_read_input_tokens":100,"output_tokens":\#(output)}}}"#
    }

    private static let user = #"{"type":"user","message":{"content":"hi"}}"#

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nt-tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func tail(_ start: AgentFileTail.Start = .beginning) -> AgentFileTail {
        AgentFileTail(format: .claude, start: start, projections: [TokenSpend(kind: .claude), AgentUsage.Fold(format: .claude)])
    }

    private func spent(_ tail: AgentFileTail) -> Int? { tail.projection(TokenSpend.self)?.total }

    @Test func aLineWrittenInTwoPartsCountsOnce() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        let line = Self.assistant("m1", input: 10, output: 5)
        try Data((Self.user + "\n" + line.prefix(40)).utf8).write(to: file)
        var tail = tail()
        tail.read(path: file.path)
        #expect(spent(tail) == 0)
        try append(String(line.dropFirst(40)) + "\n", to: file)
        let read = tail.read(path: file.path)
        #expect(!read.reset && read.bytes > 0)
        #expect(spent(tail) == 15)
        #expect(tail.projection(AgentUsage.Fold.self)?.usage?.used == 110)
        // Nothing new: nothing read, nothing counted twice.
        #expect(tail.read(path: file.path).bytes == 0)
        #expect(spent(tail) == 15)
    }

    @Test func aFileCutShortStartsAgain() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        try Data((Self.assistant("m1", input: 10, output: 5) + "\n").utf8).write(to: file)
        var tail = tail()
        tail.read(path: file.path)
        #expect(spent(tail) == 15)
        // Truncated to nothing, in place: the same file, shorter than where the reading was.
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.close()
        let cut = tail.read(path: file.path)
        #expect(cut.reset && spent(tail) == 0 && tail.offset == 0)
        #expect(tail.projection(AgentUsage.Fold.self)?.usage == nil)
        try append(Self.assistant("m2", input: 3, output: 4) + "\n", to: file)
        tail.read(path: file.path)
        #expect(spent(tail) == 7)
    }

    @Test func anotherFileInItsPlaceStartsAgain() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        try Data((Self.assistant("m1", input: 10, output: 5) + "\n").utf8).write(to: file)
        var tail = tail()
        tail.read(path: file.path)
        let first = tail.identity
        #expect(spent(tail) == 15)
        // Replaced by a longer file (written aside and moved over it): another inode, so it is read from its start.
        let other = dir.appendingPathComponent("other.jsonl")
        let text = [Self.assistant("n1", input: 1, output: 1), Self.assistant("n2", input: 2, output: 2), Self.user].joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: other)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: other)
        let read = tail.read(path: file.path)
        #expect(read.reset && tail.identity != first)
        #expect(spent(tail) == 6)
        #expect(tail.offset == text.utf8.count)
    }

    @Test func catchingUpFromASavedPlaceGivesTheTotalOfAReadFromTheStart() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        let golden = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/transcripts/claude-full.jsonl"))
        let bytes = [UInt8](golden)
        let cut = bytes.count / 2
        try Data(Array(bytes[0..<cut])).write(to: file)
        var saved = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        saved.read(path: file.path)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(Array(bytes[cut...])))
        try handle.close()
        saved.read(path: file.path)
        var fresh = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        fresh.read(path: file.path)
        // The golden total (AgentRecordGoldenTests): each message once, cache reads apart.
        #expect(spent(saved) == 2410 && spent(fresh) == 2410)
    }

    @Test func aLongSessionIsReadInStepsNeverWhole() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        // About 12 MB: many readSteps, each line a message counted once, with chat-sized filler between them.
        let filler = #"{"type":"user","message":{"content":""# + String(repeating: "x", count: 3000) + #""}}"#
        var text = ""
        let count = 3500
        for index in 0..<count {
            text += Self.assistant("m\(index)", input: 2, output: 1) + "\n" + filler + "\n"
        }
        let bytes = Data(text.utf8)
        try bytes.write(to: file)
        #expect(bytes.count > 30 * AgentFileTail.readStep)
        let longest = max(filler.utf8.count, Self.assistant("m\(count)", input: 2, output: 1).utf8.count) + 1

        var whole = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        let read = whole.read(path: file.path)
        #expect(read.bytes == bytes.count && whole.offset == bytes.count)
        #expect(spent(whole) == count * 3)
        // Never more than one step and the line it ends held at once, however long the file.
        #expect(whole.peakHeld <= AgentFileTail.readStep + longest)

        // The chat's start, a fixed size before the end, reads only that much, in steps too.
        var last = AgentFileTail(format: .claude, start: .last(1_048_576), projections: [AgentUsage.Fold(format: .claude)])
        #expect(last.read(path: file.path).bytes == 1_048_576)
        #expect(last.peakHeld <= AgentFileTail.readStep + longest)

        // A tail catching up to another stops where it is told, also in steps.
        var catchUp = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        let half = bytes.count / 2
        #expect(catchUp.read(path: file.path, upTo: half).bytes == half && catchUp.offset == half)
        #expect(catchUp.peakHeld <= AgentFileTail.readStep + longest)
        catchUp.read(path: file.path)
        #expect(spent(catchUp) == count * 3)
    }

    @Test func aTailStartsAfterTheLineItsStartFallsIn() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        let early = Self.assistant("m1", input: 10, output: 5)
        let late = Self.assistant("m2", input: 20, output: 5)
        try Data((early + "\n" + late + "\n").utf8).write(to: file)
        // Starting inside the first line: it is skipped, never read in part.
        var tail = tail(.last(late.utf8.count + 10))
        tail.read(path: file.path)
        #expect(spent(tail) == 25)
        #expect(tail.projection(AgentUsage.Fold.self)?.usage?.used == 120)
    }

    @Test func linesNoProjectionCanUseAreNotDecoded() {
        var tail = AgentFileTail(format: .claude, projections: [TokenSpend(kind: .claude)])
        let lines = tail.feed(Data((Self.user + "\n" + Self.assistant("m1", input: 1, output: 1) + "\n").utf8))
        #expect(lines.count == 1 && lines.first?.offset == Self.user.utf8.count + 1)
        var all = AgentFileTail(format: .claude, projections: [Every()])
        #expect(all.feed(Data((Self.user + "\n").utf8)).count == 1)
        #expect(all.projection(Every.self)?.taken == 1)
    }

    @Test func commandCodeCountsNothing() {
        var tail = AgentFileTail(format: .commandCode, projections: [TokenSpend(kind: .commandCode), AgentUsage.Fold(format: .commandCode)])
        let line = #"{"type":"message","id":"r1","message":{"role":"assistant","content":"ok"},"usage":{"input_tokens":5,"output_tokens":5}}"#
        #expect(tail.feed(Data((line + "\n").utf8)).isEmpty)
        #expect(spent(tail) == 0 && tail.projection(AgentUsage.Fold.self)?.usage == nil)
    }

    private struct Every: AgentRecordProjection {
        var taken = 0
        var markers: [Data]? { nil }
        mutating func take(_ record: AgentRecord) { taken += 1 }
        mutating func reset() { taken = 0 }
    }
}
