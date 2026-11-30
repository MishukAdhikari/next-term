import Foundation
import Testing
@testable import NextTermCore

/// The local attention metrics (plan 050 R23, KTD13): per-day counts and sorted times, kept by local date, with no text.
@Suite struct AttentionLogTests {
    /// A calendar in a fixed time zone, so a test's days do not depend on where it runs.
    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? calendar.timeZone
        return calendar
    }

    /// 2026-11-29 12:00 in UTC.
    static let noon = Date(timeIntervalSince1970: 1_795_953_600)

    static func log(_ zone: String = "UTC") -> AttentionLog {
        var log = AttentionLog()
        log.calendar = calendar(zone)
        return log
    }

    @Test func answerTimesGiveP50AndP90() {
        var log = Self.log()
        for (index, wait) in [2.0, 10, 60].enumerated() {
            let key = "T\(index)"
            let shown = Self.noon.addingTimeInterval(Double(index) * 100)
            log.cardShown(key, front: true, at: shown)
            log.cardAnswered(key, at: shown.addingTimeInterval(wait))
        }
        let day = log.total(last: 7, upTo: Self.noon)
        #expect(day.m1Front == [2, 10, 60])
        #expect(AttentionLog.percentile(0.5, of: day.m1Front) == 10)
        #expect(AttentionLog.percentile(0.9, of: day.m1Front) == 60)
        #expect(AttentionLog.percentile(0.5, of: []) == nil)
    }

    @Test func aCardShownBehindCountsInTheBehindSplit() {
        var log = Self.log()
        log.cardShown("T", front: false, at: Self.noon)
        log.cardShown("T", front: true, at: Self.noon.addingTimeInterval(3)) // shown again: its first time stays
        log.cardAnswered("T", at: Self.noon.addingTimeInterval(8))
        let day = log.total(last: 1, upTo: Self.noon)
        #expect(day.m1Behind == [8] && day.m1Front.isEmpty)
    }

    @Test func aQuestionOpenSixMinutesCountsOnce() {
        var log = Self.log()
        log.cardShown("T", front: true, at: Self.noon)
        log.tick(at: Self.noon.addingTimeInterval(4 * 60))
        #expect(log.total(last: 1, upTo: Self.noon).m2Long == 0)
        log.tick(at: Self.noon.addingTimeInterval(6 * 60))
        log.tick(at: Self.noon.addingTimeInterval(6 * 60 + 30))
        #expect(log.oldestOpen(at: Self.noon.addingTimeInterval(6 * 60)) == 360)
        log.cardAnswered("T", at: Self.noon.addingTimeInterval(6 * 60))
        let day = log.total(last: 1, upTo: Self.noon)
        #expect(day.m2Long == 1 && day.m2Oldest == 360)
        #expect(log.oldestOpen(at: Self.noon) == nil)
    }

    @Test func aLongQuestionAnsweredBeforeATickStillCountsOnce() {
        var log = Self.log()
        log.cardShown("T", front: true, at: Self.noon)
        log.cardAnswered("T", at: Self.noon.addingTimeInterval(7 * 60))
        #expect(log.total(last: 1, upTo: Self.noon).m2Long == 1)
    }

    @Test func twoAlertsForOnePaneInOneTurnAreOneDuplicate() {
        var log = Self.log()
        log.alertPosted("T", helper: false, at: Self.noon)
        log.alertPosted("T", helper: false, at: Self.noon.addingTimeInterval(30))
        log.alertPosted("U", helper: true, at: Self.noon.addingTimeInterval(40))
        log.turnEnded("T", at: Self.noon.addingTimeInterval(50))
        log.alertPosted("T", helper: false, at: Self.noon.addingTimeInterval(60))
        let day = log.total(last: 1, upTo: Self.noon)
        #expect(day.m4Alerts == 4 && day.m4Duplicates == 1 && day.m4Helper == 1 && day.m7Turns == 1)
    }

    @Test func anAlertIsActedOnWithinTenMinutesOfAFocusOrAnAnswer() {
        var log = Self.log()
        log.alertPosted("T", helper: false, at: Self.noon)
        log.focused("T", working: false, at: Self.noon.addingTimeInterval(9 * 60))
        log.alertPosted("U", helper: false, at: Self.noon)
        log.cardAnswered("U", at: Self.noon.addingTimeInterval(30))
        log.alertPosted("V", helper: false, at: Self.noon)
        log.tick(at: Self.noon.addingTimeInterval(11 * 60))
        log.focused("V", working: false, at: Self.noon.addingTimeInterval(11 * 60))
        let day = log.total(last: 1, upTo: Self.noon)
        #expect(day.m4Alerts == 3 && day.m4ActedOn == 2)
    }

    @Test func aGlanceAtAWorkingAgentWithNothingDoneIsAPeek() {
        var log = Self.log()
        log.focused("T", working: true, at: Self.noon)
        log.left("T", at: Self.noon.addingTimeInterval(5))
        log.focused("T", working: true, at: Self.noon.addingTimeInterval(10))
        log.acted("T", at: Self.noon.addingTimeInterval(12))
        log.left("T", at: Self.noon.addingTimeInterval(15))
        log.focused("U", working: false, at: Self.noon) // not working: no glance
        log.left("U", at: Self.noon.addingTimeInterval(5))
        #expect(log.total(last: 1, upTo: Self.noon).m7Peeks == 1)
    }

    @Test func quickApprovalsAreUnderOneAndAHalfSeconds() {
        var log = Self.log()
        log.cardShown("A", front: true, at: Self.noon)
        log.cardAnswered("A", at: Self.noon.addingTimeInterval(1.2))
        log.cardShown("B", front: true, at: Self.noon)
        log.cardAnswered("B", at: Self.noon.addingTimeInterval(1.6))
        let day = log.total(last: 1, upTo: Self.noon)
        #expect(day.m10Answers == 2 && day.m10Quick == 1)
    }

    @Test func stateTimesHeldAlertsUnreadAndStatusAddUp() {
        var log = Self.log()
        log.spent(30, blocked: true, at: Self.noon)
        log.spent(90, blocked: false, at: Self.noon)
        log.alertHeld(at: Self.noon)
        log.unread(3, oldest: 120, at: Self.noon)
        log.unread(1, oldest: 30, at: Self.noon.addingTimeInterval(60))
        log.status(cleared: 4, missed: 1, at: Self.noon)
        let day = log.total(last: 1, upTo: Self.noon)
        #expect(AttentionLog.share(day.m3Blocked, of: day.m3Blocked + day.m3Working) == 0.25)
        #expect(day.m6Held == 1 && day.m9Unread == 3 && day.m9Oldest == 120 && log.unreadNow == 1)
        #expect(day.m12Cleared == 4 && day.m12Missed == 1)
    }

    @Test func eventsAcrossLocalMidnightLandInTwoDays() {
        var log = Self.log("Asia/Dhaka") // UTC+6: noon UTC is 18:00 there
        log.alertHeld(at: Self.noon.addingTimeInterval(5 * 3600)) // 23:00 on the 29th
        log.alertHeld(at: Self.noon.addingTimeInterval(7 * 3600)) // 01:00 on the 30th
        #expect(Set(log.days.keys) == ["2026-11-29", "2026-11-30"])
    }

    @Test func aTimeZoneChangeMidDayMakesNoThirdDay() {
        var log = Self.log("Asia/Dhaka")
        log.alertHeld(at: Self.noon.addingTimeInterval(-8 * 3600)) // 10:00 on the 29th in Dhaka
        log.calendar = Self.calendar("Europe/London") // flew west: 12:00 on the 29th there
        log.alertHeld(at: Self.noon)
        log.alertHeld(at: Self.noon.addingTimeInterval(13 * 3600)) // 01:00 on the 30th in London
        #expect(Set(log.days.keys) == ["2026-11-29", "2026-11-30"])
        #expect(log.days["2026-11-29"]?.m6Held == 2)
    }

    @Test func dayThirtyOneIsPruned() {
        var log = Self.log()
        for back in 0...30 { log.alertHeld(at: Self.noon.addingTimeInterval(-Double(30 - back) * 86_400)) }
        #expect(log.days.count == AttentionLog.keptDays)
        #expect(log.days["2026-10-30"] == nil && log.days["2026-10-31"] != nil && log.days["2026-11-29"] != nil)
        #expect(log.dayKeys(last: 7, upTo: Self.noon) == ["2026-11-23", "2026-11-24", "2026-11-25", "2026-11-26", "2026-11-27", "2026-11-28", "2026-11-29"])
    }

    @Test func aFileReadsBackAndHoldsNoTextButDatesAndMetricNames() throws {
        var log = Self.log()
        log.cardShown("tab-1234/secret path", front: true, at: Self.noon)
        log.cardAnswered("tab-1234/secret path", at: Self.noon.addingTimeInterval(4))
        log.alertPosted("tab-1234/secret path", helper: true, at: Self.noon)
        log.spent(12, blocked: true, at: Self.noon)
        let data = try log.encoded()
        let back = AttentionLog.decoded(data, now: Self.noon, calendar: Self.calendar("UTC"))
        #expect(back.days == log.days)

        // Every string in the file is a key: a date, or a metric's name. No value is text.
        var keys: [String] = []
        var texts: [String] = []
        func walk(_ value: Any) {
            if let object = value as? [String: Any] {
                for (key, inner) in object { keys.append(key); walk(inner) }
            } else if let array = value as? [Any] {
                array.forEach(walk)
            } else if let text = value as? String {
                texts.append(text)
            }
        }
        walk(try JSONSerialization.jsonObject(with: data))
        #expect(texts.isEmpty)
        let names = Set(["version", "days"] + Mirror(reflecting: AttentionLog.Day()).children.compactMap(\.label))
        for key in keys {
            #expect(names.contains(key) || AttentionLog.ordinal(key) != nil, "\(key)")
        }
        #expect(String(decoding: data, as: UTF8.self).contains("tab-1234") == false)
    }

    @Test func aFileThatDoesNotReadIsEmptyAndOldDaysGo() throws {
        #expect(AttentionLog.decoded(Data("not json".utf8)).days.isEmpty)
        let old = #"{"version":1,"days":{"2026-01-01":{"m6Held":2},"2026-11-28":{"m6Held":1},"nonsense":{}}}"#
        let read = AttentionLog.decoded(Data(old.utf8), now: Self.noon, calendar: Self.calendar("UTC"))
        #expect(Array(read.days.keys) == ["2026-11-28"] && read.days["2026-11-28"]?.m6Held == 1)
    }

    @Test func resetEmptiesTheDaysAndCollectingGoesOn() {
        var log = Self.log()
        log.alertHeld(at: Self.noon)
        log.reset()
        #expect(log.days.isEmpty)
        log.alertHeld(at: Self.noon)
        #expect(log.days["2026-11-29"]?.m6Held == 1)
    }

    @Test func savingWritesAFileOnlyThisUserReads() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attention-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("attention.json")
        var log = Self.log()
        log.alertHeld(at: Date())
        try log.save(to: url)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(AttentionLog.decoded(try Data(contentsOf: url)).days == log.days)
    }
}
