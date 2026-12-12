import Foundation
import XCTest
@testable import TabType

final class DashboardReportTests: XCTestCase {
    func testHomeAndSettingsAreSeparateDestinations() {
        XCTAssertEqual(SettingsPane.results(for: "").first?.1.first, .dashboard)
        XCTAssertEqual(SettingsPane.destination(for: "activity"), .dashboard)
        XCTAssertEqual(SettingsPane.destination(for: "home"), .dashboard)
        XCTAssertEqual(SettingsPane.preference(for: "Dashboard"), .general)
        XCTAssertEqual(SettingsPane.preference(for: "Emoji"), .emoji)
        XCTAssertEqual(SettingsPane.preference(for: nil), .general)
        XCTAssertEqual(SettingsPane.preference(for: "removed"), .general)
    }

    func testOpeningDashboardPreservesExistingCommandCommaDestination() throws {
        let key = "dashboard-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        defaults.set("Personalization", forKey: "settings.lastPane")
        SettingsPane.migratePreference(in: defaults)
        defaults.set("Dashboard", forKey: "settings.lastPane")
        SettingsPane.migratePreference(in: defaults)
        XCTAssertEqual(SettingsPane.preference(for: defaults.string(forKey: "settings.lastPreference")), .personalization)
    }

    func testGreetingHandlesAnEmptyProfileAndUsesOnlyTheFirstName() {
        XCTAssertEqual(DashboardReport.greeting(name: "", hour: 9), "Good morning")
        XCTAssertEqual(DashboardReport.greeting(name: "   Sam Lee", hour: 12), "Good afternoon, Sam")
        XCTAssertEqual(DashboardReport.greeting(name: "\n", hour: 18), "Good evening")
    }

    func testPeriodTotalsAndSelection() throws {
        let date = Date()
        var activity = WritingActivity()
        let before = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -10, to: date))
        activity.record(.shown, at: before)
        activity.record(.accepted(words: 40), at: before)
        activity.record(.shown, at: date)
        activity.record(.accepted(words: 2), at: date)
        activity.record(.accepted(words: 1), at: date)
        let week = DashboardReport(days: activity.days(ending: date, count: 7), metric: .words)
        let month = DashboardReport(days: activity.days(ending: date, count: 30), metric: .words)
        XCTAssertEqual(week.total(.words), 3)
        XCTAssertEqual(week.total(.shown), 1)
        XCTAssertEqual(week.total(.accepts), 2)
        XCTAssertEqual(month.total(.words), 43)
        XCTAssertEqual(month.trackedCount, 11)
        XCTAssertEqual(week.selected(nil), week.days.last)
        XCTAssertEqual(week.selected(week.days.first?.date), week.days.first)
        XCTAssertEqual(week.selected(before), week.days.last)
        XCTAssertEqual(month.selected(month.days.first?.date)?.isTracked, false)
    }

    func testChartScaleTracksTheSelectedMetricAndNeverDividesByZero() {
        let none = DashboardReport(days: [], metric: .words)
        XCTAssertEqual(none.step, 1)
        XCTAssertNil(none.selected(nil))
        for words in [0, 1, 2, 100, 258, 2099, 74003] {
            let day = WritingActivity.Day(date: .now, words: words, shown: 3, accepted: 2, isTracked: true)
            let report = DashboardReport(days: [day], metric: .words)
            XCTAssertGreaterThanOrEqual(3 * report.step, words)
            XCTAssertEqual(DashboardReport(days: [day], metric: .shown).step, 1)
        }
    }
}
