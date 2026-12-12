import Foundation
import XCTest
@testable import TabType

final class WritingActivityTests: XCTestCase {
    private let calendar: Calendar = {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "America/Chicago")!
        return local
    }()

    private func date(_ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    func testHistoryBeginsWithFirstEventAndDistinguishesAnInactiveDay() {
        var activity = WritingActivity()
        let today = date(12, 11)
        XCTAssertTrue(activity.days(ending: today, count: 7).allSatisfy { !$0.isTracked })
        XCTAssertTrue(activity.days(ending: today, count: -1).isEmpty)
        activity.record(.shown, at: date(12, 9), calendar: calendar)
        activity.record(.accepted(words: 1), at: date(12, 9), calendar: calendar)
        activity.record(.accepted(words: 3), at: date(12, 9), calendar: calendar)
        activity.record(.shown, at: today, calendar: calendar)
        let days = activity.days(ending: today, count: 4, calendar: calendar)
        XCTAssertEqual(days.map(\.isTracked), [false, true, true, true])
        XCTAssertEqual(days.map(\.shown), [0, 1, 0, 1])
        XCTAssertEqual(days.map(\.accepted), [0, 2, 0, 0])
        XCTAssertEqual(days.map(\.words), [0, 4, 0, 0])
    }

    func testClockChangesKeepOneBucketPerLocalDay() {
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            var activity = WritingActivity()
            let midnight = date(month, day, hour: 0)
            let tomorrow = date(month, day + 1, hour: 0)
            activity.record(.shown, at: midnight.addingTimeInterval(-1), calendar: calendar)
            activity.record(.shown, at: midnight, calendar: calendar)
            activity.record(.shown, at: tomorrow.addingTimeInterval(-1), calendar: calendar)
            activity.record(.accepted(words: 2), at: tomorrow, calendar: calendar)
            let days = activity.days(ending: tomorrow, count: 3, calendar: calendar)
            XCTAssertEqual(days.map(\.shown), [1, 2, 0])
            XCTAssertEqual(days.map(\.words), [0, 0, 2])
            XCTAssertEqual(days[2].date.timeIntervalSince(days[1].date), TimeInterval(hours * 3600))
        }
    }

    func testTravelKeepsCountsOnTheirOriginalCalendarDate() {
        var activity = WritingActivity()
        activity.record(.accepted(words: 5), at: date(8, 8, hour: 23), calendar: calendar)
        var inTokyo = Calendar(identifier: .gregorian)
        inTokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let days = activity.days(ending: date(8, 8, hour: 23), count: 2, calendar: inTokyo)
        XCTAssertEqual(days.map(\.words), [5, 0])
    }

    func testRestartWhenLocalCalendarMovesBackwardsPreservesBothDays() throws {
        let suite = "TabType.ActivityTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var activity = WritingActivity()
        activity.record(.accepted(words: 2), at: date(3, 5), calendar: calendar, defaults: defaults)
        var reopened = WritingActivity(defaults: defaults, now: date(3, 4), calendar: calendar)
        reopened.record(.accepted(words: 3), at: date(3, 4), calendar: calendar, defaults: defaults)
        let restored = WritingActivity(defaults: defaults, now: date(3, 5), calendar: calendar)
        XCTAssertEqual(restored.days(ending: date(3, 5), count: 2, calendar: calendar).map(\.words), [3, 2])
    }

    func testRollingStoragePersistsAndResetClearsOnlyDailyCounts() throws {
        let suite = "TabType.ActivityTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(2_000, forKey: "stat_wordsCompleted")
        let today = date(6, 30)
        var activity = WritingActivity(defaults: defaults, now: today, calendar: calendar)
        XCTAssertTrue(activity.days(ending: today, count: 30).allSatisfy { !$0.isTracked })
        for offset in (-35...0) {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: today))
            activity.record(.accepted(words: offset + 36), at: day, calendar: calendar, defaults: defaults)
        }
        let restored = WritingActivity(defaults: defaults, now: today, calendar: calendar)
        let days = restored.days(ending: today, count: 90, calendar: calendar)
        XCTAssertEqual(days.map(\.words), Array(7...36))
        XCTAssertEqual(days, activity.days(ending: today, count: 30, calendar: calendar))
        XCTAssertEqual(restored.days(ending: date(5, 31), count: 1, calendar: calendar).first?.isTracked, false)

        activity.reset(defaults: defaults)
        let cleared = WritingActivity(defaults: defaults, now: today, calendar: calendar)
        XCTAssertTrue(cleared.days(ending: today, count: 30).allSatisfy { !$0.isTracked && $0.words == 0 })
        XCTAssertEqual(defaults.integer(forKey: "stat_wordsCompleted"), 2_000)
    }

    func testOldHistoryExpiresAfterALongBreak() throws {
        let suite = "TabType.ActivityTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var activity = WritingActivity()
        activity.record(.shown, at: date(1, 2), calendar: calendar, defaults: defaults)
        let today = date(4, 23)
        let restored = WritingActivity(defaults: defaults, now: today, calendar: calendar)
        XCTAssertTrue(restored.days(ending: today, count: 30, calendar: calendar).allSatisfy {
            $0.isTracked && $0.shown == 0
        })
        XCTAssertTrue(restored.days(ending: date(1, 2), count: 1, calendar: calendar).allSatisfy {
            !$0.isTracked && $0.shown == 0
        })
    }

    #if canImport(Combine)
    @MainActor
    func testStatisticsKeepsOldTotalsSeparateAndClearsBothOnReset() async throws {
        let suite = "TabType.ActivityTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(125, forKey: "stat_wordsCompleted")
        let stats = Statistics(defaults: defaults)
        stats.recordShown()
        stats.recordAccepted(wordCount: 2)

        let restored = Statistics(defaults: defaults)
        XCTAssertEqual(restored.wordsCompleted, 127)
        let days = restored.activity.days(ending: Date(), count: 7)
        XCTAssertEqual(days.reduce(0) { $0 + $1.words }, 2)
        XCTAssertEqual(days.reduce(0) { $0 + $1.shown }, 1)
        XCTAssertEqual(days.reduce(0) { $0 + $1.accepted }, 1)
        restored.reset()
        let cleared = Statistics(defaults: defaults)
        XCTAssertEqual(cleared.wordsCompleted, 0)
        XCTAssertTrue(cleared.activity.days(ending: Date(), count: 7).allSatisfy { !$0.isTracked })
    }
    #endif
}
