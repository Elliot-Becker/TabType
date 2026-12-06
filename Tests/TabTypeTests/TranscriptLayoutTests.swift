import Foundation
import XCTest
@testable import TabType

final class TranscriptLayoutTests: XCTestCase {
    private func line(_ text: String, x: CGFloat = 250, y: CGFloat) -> TranscriptLayout.Line {
        .init(text: text, frame: CGRect(x: x, y: y, width: 120, height: 20))
    }

    func testConversationRegionExcludesSidebarCollapsedComposerAndOlderScrolledText() throws {
        let window = CGRect(x: 0, y: 0, width: 900, height: 700)
        let composer = CGRect(x: 250, y: 600, width: 610, height: 48)
        let column = try XCTUnwrap(TranscriptLayout.region(window: window, composer: composer))
        let viewport = column.intersection(CGRect(x: 200, y: 120, width: 700, height: 480))
        XCTAssertTrue(TranscriptLayout.visible(line("A visible message", y: 580).frame, in: viewport))
        XCTAssertFalse(TranscriptLayout.visible(line("A sidebar preview", x: 30, y: 540).frame, in: viewport))
        XCTAssertFalse(TranscriptLayout.visible(line("An offscreen message", y: 90).frame, in: viewport))
        XCTAssertFalse(TranscriptLayout.visible(line("Inside the composer", y: 606).frame, in: viewport))
        XCTAssertNil(TranscriptLayout.region(window: window, composer: nil))
        XCTAssertNil(TranscriptLayout.region(window: window, composer: CGRect(x: 800, y: 650, width: 20, height: 30)))
    }

    func testKeepsBriefRepliesAndRemovesOnlyOverlaidDuplicates() {
        let lines = [line("👍", y: 540), line("Search", y: 40), line("Yes", y: 420),
                     line("Yes", x: 251, y: 421), line("3 minutes ago", y: 440), line("Yes", y: 500)]
        XCTAssertEqual(TranscriptLayout.assemble(lines: lines, budget: 100), "Yes\nYes\n👍")
        XCTAssertEqual(TranscriptLayout.assemble(lines: [line("好的，明天见", y: 570)], budget: 100), "好的，明天见")
        XCTAssertNil(TranscriptLayout.assemble(lines: [line("Search", y: 40), line("3:34 PM", y: 140)], budget: 100))
    }

    func testNewestWholeMessagesAndMeaningfulTimesWinTheBudget() {
        let newest = "Meet at 3:15 PM by the gate."
        let lines = [line(newest, y: 520), line("longer older message", y: 200), line("Ready?", y: 400)]
        XCTAssertEqual(TranscriptLayout.assemble(lines: lines, budget: newest.count + 7), "Ready?\n" + newest)
        XCTAssertEqual(TranscriptLayout.assemble(lines: lines, budget: newest.count + 6), newest)
        XCTAssertEqual(TranscriptLayout.text("The incident was abcdef-a1 an hour ago."),
                       "The incident was abcdef-a1 an hour ago.")
        XCTAssertNil(TranscriptLayout.text("Draggable item meeting was dropped over droppable area"))
    }
}
