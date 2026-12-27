import XCTest
@testable import TabType

@MainActor
final class MacroResultTests: XCTestCase {
    private var macro = MacroEngine()

    func testSmallConversionsKeepTheirValue() {
        XCTAssertEqual(macro.evaluate("5m->km"), "0.005 km")
        XCTAssertEqual(macro.evaluate("1g -> kg"), "0.001 kg")
        XCTAssertEqual(macro.evaluate("1mg->g"), "0.001 g")
        XCTAssertEqual(macro.evaluate("100m->mi"), "0.0621 mi")
        XCTAssertEqual(macro.evaluate("-5m->km"), "-0.005 km")
        XCTAssertEqual(macro.evaluate("1mm->mi"), "0.000000621 mi")
        XCTAssertEqual(macro.evaluate("0.00000000001234m->km"), "0.0000000000000123 km")
        // The longest a command can get is 40 characters.
        XCTAssertEqual(macro.evaluate("0." + String(repeating: "0", count: 31) + "1mm->mi"),
                       "0." + String(repeating: "0", count: 38) + "621 mi")
    }

    func testRoundingUpToOne() {
        XCTAssertEqual(macro.evaluate("999.4m->km"), "0.999 km")
        XCTAssertEqual(macro.evaluate("999.9m->km"), "1 km")
        XCTAssertEqual(macro.evaluate("-999.9m->km"), "-1 km")
    }

    func testOrdinaryConversionsStayTheSame() {
        XCTAssertEqual(macro.evaluate("10km->mi"), "6.21 mi")
        XCTAssertEqual(macro.evaluate("500g->kg"), "0.5 kg")
        XCTAssertEqual(macro.evaluate("0m->km"), "0 km")
        XCTAssertEqual(macro.evaluate("32f->c"), "0 c")
        XCTAssertEqual(macro.evaluate("273.2k->c"), "0.05 c")
        XCTAssertEqual(macro.evaluate("999.999m->km"), "1 km")
    }

    func testArithmeticHidesFloatingPointNoise() {
        XCTAssertEqual(macro.evaluate("0.1+0.2-0.3"), "0")
        XCTAssertEqual(macro.evaluate("0.1+0.2"), "0.3")
        XCTAssertEqual(macro.evaluate("1/3"), "0.333333")
        XCTAssertEqual(macro.evaluate("1/100000"), "0.00001")
        XCTAssertEqual(macro.evaluate("-1/100000"), "-0.00001")
        XCTAssertEqual(macro.evaluate("-1/10000000"), "0")
    }

    func testRandomTakesOnlyAWholeNumber() {
        var asked: [ClosedRange<Int>] = []
        macro.randomInt = { asked.append($0); return $0.upperBound }
        XCTAssertEqual(macro.evaluate("random"), "100")
        XCTAssertEqual(macro.evaluate("random 20"), "20")
        XCTAssertEqual(macro.evaluate("random20"), "20")
        XCTAssertEqual(macro.evaluate("random 0"), "0")
        XCTAssertEqual(macro.evaluate("random \(Int.max)"), String(Int.max))
        XCTAssertNil(macro.evaluate("random 9223372036854775808"))
        XCTAssertNil(macro.evaluate("random 2.5"))
        XCTAssertNil(macro.evaluate("randomly"))
        XCTAssertNil(macro.evaluate("random thoughts"))
        XCTAssertNil(macro.evaluate("random -5"))
        XCTAssertEqual(asked, [0...100, 0...20, 0...20, 0...0, 0...Int.max])
    }

    func testDeletingAMistakeKeepsTheCommandAlive() {
        var streak = UnmatchedStreak()
        XCTAssertFalse(streak.typed(isDead: true))
        XCTAssertFalse(streak.typed(isDead: true))
        streak.reset()   // Backspace
        XCTAssertFalse(streak.typed(isDead: true))
        XCTAssertFalse(streak.typed(isDead: true))
        XCTAssertTrue(streak.typed(isDead: true))
    }

    func testAMatchStartsTheCountAgain() {
        var streak = UnmatchedStreak()
        _ = streak.typed(isDead: true)
        _ = streak.typed(isDead: true)
        XCTAssertFalse(streak.typed(isDead: false))
        XCTAssertFalse(streak.typed(isDead: true))
    }

    func testOrdinaryTextAfterAKeywordStopsMatching() {
        for text in ["now what", "date night", "today I", "daybreak", "random thoughts", "randomly"] {
            XCTAssertFalse(MacroEngine.couldMatch(text), text)
        }
        for text in ["", "da", "date", "datet", "rand", "random", "random ", "random 2", "random20", "10km", "10km->", "(1+"] {
            XCTAssertTrue(MacroEngine.couldMatch(text), text)
        }
    }
}
