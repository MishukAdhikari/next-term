import Foundation
import Testing
@testable import NextTermCore

/// Whether an agent tab's pull request is ready (plan 050 R42): gh's JSON read into none, pending, ready or checks failed;
/// told only on a change; nothing run without gh.
@Suite struct PRReadinessTests {
    func json(_ checks: String, state: String = "OPEN", number: Int = 12) -> Data {
        Data("""
        {"number":\(number),"state":"\(state)","reviewDecision":"","statusCheckRollup":[\(checks)]}
        """.utf8)
    }

    let success = #"{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"}"#
    let failure = #"{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"FAILURE"}"#
    let running = #"{"__typename":"CheckRun","name":"lint","status":"IN_PROGRESS","conclusion":""}"#
    let statusError = #"{"__typename":"StatusContext","context":"ci/legacy","state":"ERROR"}"#
    let statusSuccess = #"{"__typename":"StatusContext","context":"ci/legacy","state":"SUCCESS"}"#
    let statusPending = #"{"__typename":"StatusContext","context":"ci/legacy","state":"PENDING"}"#

    @Test func everyCheckPassedOnAnOpenPullRequestIsReady() {
        #expect(PRReadiness.parse(json([success, statusSuccess].joined(separator: ","))) == .ready(number: 12))
        // Skipped and neutral checks pass; a pull request with no checks is ready.
        let skipped = #"{"status":"COMPLETED","conclusion":"SKIPPED"},{"status":"COMPLETED","conclusion":"NEUTRAL"}"#
        #expect(PRReadiness.parse(json(skipped)) == .ready(number: 12))
        #expect(PRReadiness.parse(json("")) == .ready(number: 12))
        #expect(PRReadiness.ready(number: 12).words == "PR #12 ready")
    }

    @Test func anyFailureOrErrorIsChecksFailedEvenWithOthersRunning() {
        #expect(PRReadiness.parse(json([success, failure].joined(separator: ","))) == .checksFailed(number: 12))
        #expect(PRReadiness.parse(json([statusError, success].joined(separator: ","))) == .checksFailed(number: 12))
        #expect(PRReadiness.parse(json([running, failure].joined(separator: ","))) == .checksFailed(number: 12))
        #expect(PRReadiness.checksFailed(number: 12).words == "PR #12 checks failed")
    }

    @Test func aCheckStillRunningIsPending() {
        #expect(PRReadiness.parse(json([success, running].joined(separator: ","))) == .pending(number: 12))
        #expect(PRReadiness.parse(json(statusPending)) == .pending(number: 12))
        #expect(!PRReadiness.pending(number: 12).tells)
    }

    @Test func noPullRequestMalformedOrClosedIsNone() {
        // gh exits non-zero with "no pull requests found": the runner gives nil.
        #expect(PRReadiness.parse(nil) == .none)
        #expect(PRReadiness.parse(Data("no pull requests found for branch \"x\"".utf8)) == .none)
        #expect(PRReadiness.parse(Data("{\"number\": ".utf8)) == .none)
        #expect(PRReadiness.parse(Data("[]".utf8)) == .none)
        #expect(PRReadiness.parse(json(success, state: "MERGED")) == .none)
        #expect(PRReadiness.parse(json(success, state: "CLOSED")) == .none)
        #expect(PRReadiness.none.words == nil)
    }

    /// Records what was run, for the runner's stand-in.
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String]] = []
        func add(_ call: [String]) { lock.lock(); list.append(call); lock.unlock() }
        var all: [[String]] { lock.lock(); defer { lock.unlock() }; return list }
    }

    @Test func withoutGHNothingRuns() {
        let calls = Calls()
        let run: PRReadiness.Runner = { (program: String, arguments: [String], _: String) -> Data? in
            calls.add([program] + arguments)
            return nil
        }
        #expect(PRReadiness.check(folder: "/tmp/project", gh: nil, git: "/usr/bin/git", run: run) == .none)
        #expect(calls.all.isEmpty)
    }

    @Test func aFolderWithNoRemoteRunsNoGH() {
        let calls = Calls()
        let ready = json(success)
        let run: PRReadiness.Runner = { (program: String, arguments: [String], _: String) -> Data? in
            calls.add([program] + arguments)
            return program == "git" ? Data("\n".utf8) : ready
        }
        #expect(PRReadiness.check(folder: "/tmp/project", gh: "gh", git: "git", run: run) == .none)
        #expect(calls.all == [["git", "-C", "/tmp/project", "remote"]])
    }

    @Test func ghRunsInTheFolderWithTheJSONFields() {
        let calls = Calls()
        let ready = json(success)
        let run: PRReadiness.Runner = { (program: String, arguments: [String], folder: String) -> Data? in
            calls.add([program, folder] + arguments)
            return program == "git" ? Data("origin\n".utf8) : ready
        }
        #expect(PRReadiness.check(folder: "/tmp/project", gh: "gh", git: "git", run: run) == .ready(number: 12))
        #expect(calls.all.last == ["gh", "/tmp/project", "pr", "view", "--json", "number,state,reviewDecision,statusCheckRollup"])
    }

    @Test func ghIsFoundAlongThePath() {
        let found = PRReadiness.locateGH(path: ["relative", "/usr/bin", "/opt/tools"]) { $0 == "/opt/tools/gh" }
        #expect(found == "/opt/tools/gh")
        #expect(PRReadiness.locateGH(path: ["/usr/bin"]) { _ in false } == nil)
    }

    @Test func onlyAChangeIsToldPendingThenReadyOnce() {
        var watch = PRWatch()
        #expect(watch.isDue(now: 0, turnEnded: true))
        #expect(!watch.isDue(now: 0, turnEnded: false))
        watch.began(at: 0)
        #expect(!watch.isDue(now: 1, turnEnded: true)) // one at a time
        #expect(watch.found(.pending(number: 12)) == nil)
        // Checks running: read again after 5 minutes, not before.
        #expect(!watch.isDue(now: 299, turnEnded: false))
        #expect(watch.isDue(now: 300, turnEnded: false))
        watch.began(at: 300)
        #expect(watch.found(.ready(number: 12)) == .ready(number: 12))
        // Ready is settled: no more reads until the next turn ends, and the same state is not told again.
        #expect(!watch.isDue(now: 900, turnEnded: false))
        watch.began(at: 900)
        #expect(watch.found(.ready(number: 12)) == nil)
        watch.began(at: 950)
        #expect(watch.found(.checksFailed(number: 12)) == .checksFailed(number: 12))
        watch.began(at: 990)
        #expect(watch.found(.none) == nil)
        #expect(watch.state == .none)
    }
}
