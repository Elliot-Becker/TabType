import XCTest
@testable import TabType

final class SettingsPaneTests: XCTestCase {
    private func search(_ query: String) -> [SettingsPane] {
        SettingsPane.results(for: query).flatMap(\.1)
    }

    func testEveryPaneHasOneDestinationAndIsFindableByTitle() {
        let panes = search("   ")
        XCTAssertEqual(panes.count, SettingsPane.allCases.count)
        XCTAssertEqual(Set(panes), Set(SettingsPane.allCases))
        for pane in panes {
            XCTAssertTrue(search(pane.rawValue).contains(pane))
            XCTAssertFalse(pane.summary.isEmpty)
            XCTAssertFalse(pane.artwork().isEmpty)
        }
    }

    func testReturnPrefersPaneNamesToIncidentalMatches() {
        for pane in SettingsPane.allCases {
            XCTAssertEqual(SettingsPane.destination(for: pane.rawValue.lowercased()), pane)
        }
        XCTAssertEqual(SettingsPane.destination(for: " MODEl "), .engine)
        XCTAssertEqual(SettingsPane.destination(for: "completion length"), .general)
        XCTAssertNil(SettingsPane.destination(for: "   "))
        XCTAssertNil(SettingsPane.destination(for: "unrelatedsetting"))
    }

    func testFindsSettingsUsingWordsInAnyOrder() {
        XCTAssertEqual(search("   history  ERASE "), [.personalization])
        XCTAssertEqual(search("ghost opacity"), [.general])
        XCTAssertEqual(search("domain privacy"), [.apps])
        XCTAssertEqual(search("recording screen"), [.setup, .context])
        XCTAssertTrue(search("unrelatedsetting").isEmpty)
    }
}
