import XCTest
@testable import TabType

final class ShortcutHintTests: XCTestCase {
    func testDefaultHintsPreserveBindings() {
        XCTAssertEqual(KeyBinding.tab.hint, "Tab")
        XCTAssertEqual(KeyBinding.shiftTab.hint, "⇧Tab")
        XCTAssertEqual(KeyBinding.tab.displayString, "⇥")
        XCTAssertEqual(KeyBinding.acceptHint(word: .tab, all: .shiftTab, tabDisabled: false), "Tab")
    }

    func testNoTabHintForAppsThatReserveTab() {
        XCTAssertNil(KeyBinding.acceptHint(word: .tab, all: .shiftTab, tabDisabled: true))
        XCTAssertEqual(KeyBinding.acceptHint(word: .tab, all: .controlOptionSpace, tabDisabled: true), "⌃⌥space")
        XCTAssertEqual(KeyBinding.acceptHint(word: .controlOptionSpace, all: .tab, tabDisabled: true), "⌃⌥space")
        XCTAssertNil(KeyBinding.acceptHint(word: .unset, all: .unset, tabDisabled: false))
    }
}
