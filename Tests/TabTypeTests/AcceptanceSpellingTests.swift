import TabTypeKit
import XCTest
@testable import TabType

final class AcceptanceSpellingTests: XCTestCase {
    private func edit(_ before: String, _ insert: String, after: String = "") -> SpellChecker.AcceptanceEdit? {
        var index = SymSpell()
        index.load(contents: """
        different 179794224
        deferent 15777
        friend 120000
        colour 80000
        color 100000
        """)
        return SpellChecker.acceptanceEdit(before: before, insert: insert, after: after, index: index)
    }

    func testMissingLetterInTypedPart() throws {
        let change = try XCTUnwrap(edit("something dffer", "ent."))
        XCTAssertEqual(change.removed, "ffer")
        XCTAssertEqual(change.insertion, "ifferent.")
    }

    func testTwoErrorsInTypedPart() throws {
        for (typed, suffix, expected) in [
            ("dffr", "ent.", "different."),
            ("Dxfer", "ent, I think.", "Different, I think."),
            ("DIFFXX", "ENT ", "DIFFERENT ")
        ] {
            let change = try XCTUnwrap(edit(typed, suffix))
            XCTAssertEqual(String(typed.dropLast(change.removed.count)) + change.insertion, expected)
        }
    }

    func testTwoEditConfidenceGuardsAreSpecificToAcceptance() {
        for dictionary in ["different 900", "different 10000\ndiffarant 9000"] {
            var index = SymSpell()
            index.load(contents: dictionary)
            XCTAssertEqual(index.bestSuggestion("diffxrxnt"), "different")
            XCTAssertNil(index.bestSuggestion("diffxrxnt", forAcceptance: true))
        }
        var tied = SymSpell()
        tied.load(contents: "different 100000\ndeferent 1000")
        XCTAssertNil(tied.bestSuggestion("dxferent", forAcceptance: true))
        XCTAssertEqual(tied.bestSuggestion("dxferent"), "deferent")
        XCTAssertNil(edit("frxx", "nd"))
        XCTAssertNil(edit("dffer", "ant"))
        XCTAssertNil(edit("dxxfr", "ent"))
    }

    func testAcceptanceKeepsUnacceptedPunctuationAndRemainder() throws {
        for whole in [false, true] {
            var session = SuggestionSession()
            session.register("ent, I think.", isNew: true)
            let accepted = try XCTUnwrap(session.accept(whole: whole, options: .init()))
            let before = "something dffr"
            let change = try XCTUnwrap(edit(before, accepted.insert))
            let retained = String(before.dropLast(change.removed.count))
            session.didInsert(change.insertion, before: retained, after: "")
            XCTAssertEqual(retained + change.insertion, whole ? "something different, I think." : "something different")
            XCTAssertEqual(session.text, whole ? nil : ", I think.")
            XCTAssertEqual(session.isProtectingRemainder, !whole)
        }
    }

    func testWordAndPhraseAcceptancePreserveCaseAndSpacing() throws {
        for (before, insert, expected) in [
            ("Dffer", "ent ", "Different "),
            ("something difffer", "ent, I think.", "something different, I think."),
            ("my frei", "nd", "my friend"),
            ("DFFER", "ENT", "DIFFERENT")
        ] {
            let change = try XCTUnwrap(edit(before, insert))
            XCTAssertEqual(String(before.dropLast(change.removed.count)) + change.insertion, expected)
        }
    }

    func testDoesNotRewriteKnownWordsOrUnrelatedText() {
        XCTAssertNil(edit("differ", "ent"))
        XCTAssertNil(edit("colo", "ur"))
        XCTAssertNil(edit("dffer", " ent"))
        XCTAssertNil(edit("different", " today"))
        XCTAssertNil(edit("differ", "ant"))
        XCTAssertNil(edit("dfr", "ent"))
        XCTAssertNil(edit("dffer", "ent", after: "ly"))
        XCTAssertNil(edit("id_dffer", "ent"))
        XCTAssertNil(edit("@dffer", "ent"))
        XCTAssertNil(edit("dFfer", "ent"))
        XCTAssertNil(edit("dffer", "ent42"))
    }
}
