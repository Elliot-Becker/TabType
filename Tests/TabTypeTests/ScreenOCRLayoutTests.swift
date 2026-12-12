import XCTest
@testable import TabType

final class ScreenOCRLayoutTests: XCTestCase {
    private let window = CGRect(x: -1000, y: 60, width: 1000, height: 780)

    private func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat = 120,
                      confidence: Float = 0.9) -> ScreenOCRLayout.Line {
        ScreenOCRLayout.Line(text: text, bounds: CGRect(x: x, y: y, width: width, height: 16),
                             confidence: confidence)
    }

    func testRecognizesBothSidesOfComposerWithoutReadingSidebarOrDraft() {
        let field = CGRect(x: -690, y: 690, width: 660, height: 110)
        let caret = CGRect(x: -674, y: 726, width: 1, height: 16)
        let layout = ScreenOCRLayout(window: window, field: field, caret: caret, caretCropped: true)
        let result = layout.context(from: [
            line("Here's the new schedule.", x: -665, y: 590),
            line("Different conversation preview", x: -990, y: 595, width: 260),
            line("It starts at 4:30 PM.", x: -250, y: 620),
            line("Text in the focused draft", x: -665, y: 715),
            line("Low confidence OCR debris", x: -600, y: 650, confidence: 0.1),
        ], excluding: "Text in the focused draft", cap: 300)

        XCTAssertEqual(layout.region.minX, window.minX)
        XCTAssertEqual(layout.region.maxY, field.minY)
        XCTAssertEqual(result, "Here's the new schedule.\nIt starts at 4:30 PM.")
    }

    func testTallEditorPrioritizesNearestLinesAndLeavesOutCaretLine() {
        let field = CGRect(x: -720, y: 100, width: 610, height: 680)
        let caret = CGRect(x: -660, y: 590, width: 1, height: 20)
        let layout = ScreenOCRLayout(window: window, field: field, caret: caret, caretCropped: true)
        let result = layout.context(from: [
            line("Reference text farther away.", x: -660, y: 180),
            line("The nearby plan is ready.", x: -660, y: 560),
            line("I am currently editing this.", x: -660, y: 592),
            line("Review comes next.", x: -660, y: 632),
            line("Unrelated right panel content", x: -100, y: 560, width: 100),
        ], excluding: "I am currently editing this.", cap: 48)

        XCTAssertEqual(result, "The nearby plan is ready.\nReview comes next.")
    }

    func testRowsMergeNearbyFragmentsAndKeepRepeatedMessages() {
        let field = CGRect(x: -680, y: 690, width: 650, height: 100)
        let layout = ScreenOCRLayout(window: window, field: field, caret: nil, caretCropped: true)
        let result = layout.context(from: [
            line("Sounds good.", x: -500, y: 635),
            line("the photos tomorrow.", x: -559, y: 576, width: 150),
            line("Please send", x: -655, y: 579, width: 88),
            line("Sounds good.", x: -650, y: 610),
            line("Sounds goo", x: -648, y: 611, width: 93),
        ], excluding: "", cap: 300)

        XCTAssertEqual(result, "Please send the photos tomorrow.\nSounds good.\nSounds good.")
    }

    func testBriefAndMultilingualContentKeepUsefulTimesAndNumbers() {
        XCTAssertEqual(OCRCleaner.readableLine("好的。"), "好的。")
        XCTAssertEqual(OCRCleaner.readableLine("“Sounds good.”"), "“Sounds good.”")
        XCTAssertEqual(OCRCleaner.readableLine("Send 3 files at 4:30 PM."), "Send 3 files at 4:30 PM.")
        XCTAssertEqual(OCRCleaner.readableLine("It finished 2 minutes ago."), "It finished 2 minutes ago.")
        XCTAssertNil(OCRCleaner.readableLine("Today at 4:30 PM"))
        XCTAssertNil(OCRCleaner.readableLine("2 minutes ago"))
        XCTAssertEqual(OCRCleaner.suppressNearDuplicates([
            "Please send the final slides.", "Please send the final schedule.",
        ]), ["Please send the final slides.", "Please send the final schedule."])
    }

    func testClipKeepsWholeWordsAtAnExactBudgetBoundary() {
        XCTAssertEqual(OCRCleaner.clipped("tomorrow after lunch", cap: 11, takingTail: true), "after lunch")
        XCTAssertEqual(OCRCleaner.clipped("tomorrow after lunch", cap: 14, takingTail: false), "tomorrow after")
        XCTAssertEqual(OCRCleaner.recentLines("Ava: First.\n\nBo: Second.", cap: 40), "Ava: First.\n\nBo: Second.")
    }

    func testVisionBoundsUseCroppedImageCoordinatesOnSecondaryDisplay() {
        let imageRegion = CGRect(x: -1000, y: 120, width: 1000, height: 500)
        let bounds = ScreenOCRLayout.windowBounds(
            visionBounds: CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.25), imageRegion: imageRegion)
        XCTAssertEqual(bounds, CGRect(x: -800, y: 245, width: 300, height: 125))
    }

    func testFocusedOCRRequiresAnAnchorAndExcludesSidebarsBeforeRecognition() {
        let missing = ScreenOCRLayout(window: window, field: nil, caret: nil, caretCropped: true)
        XCTAssertTrue(missing.ocrRegion.isEmpty)
        XCTAssertNil(missing.context(from: [line("An unrelated open document.", x: -600, y: 250)],
                                     excluding: "", cap: 300))
        let offscreen = ScreenOCRLayout(window: window,
            field: CGRect(x: 500, y: 600, width: 400, height: 100),
            caret: CGRect(x: 560, y: 620, width: 1, height: 18), caretCropped: true)
        XCTAssertTrue(offscreen.ocrRegion.isEmpty)

        let field = CGRect(x: -690, y: 690, width: 480, height: 110)
        let layout = ScreenOCRLayout(window: window, field: field, caret: nil, caretCropped: true)
        XCTAssertGreaterThan(layout.ocrRegion.minX, -800)
        XCTAssertLessThan(layout.ocrRegion.maxX, -100)
        XCTAssertLessThan(layout.ocrRegion.minX, field.minX)
        XCTAssertGreaterThan(layout.ocrRegion.maxX, field.maxX)
        XCTAssertEqual(layout.ocrRegion.maxY, field.minY)
        let normalized = CGRect(x: 0.25, y: 0, width: 0.5, height: 0.1)
        let bounds = ScreenOCRLayout.windowBounds(visionBounds: normalized, imageRegion: layout.ocrRegion)
        XCTAssertEqual(bounds.midX, field.midX)
        XCTAssertEqual(bounds.maxY, field.minY)
    }

    func testScreenshotKeepsNearbyFactThroughTheSmallerPromptBudget() throws {
        let field = CGRect(x: -720, y: 100, width: 610, height: 680)
        let caret = CGRect(x: -660, y: 490, width: 1, height: 20)
        let layout = ScreenOCRLayout(window: window, field: field, caret: caret, caretCropped: true)
        let capture = try XCTUnwrap(layout.reading(from: [
            line("Old address in Lisbon.", x: -660, y: 180),
            line("Meet in the west lobby.", x: -660, y: 460),
            line("I'm writing my reply.", x: -660, y: 490),
            line("The side entrance is closed.", x: -660, y: 540),
            line("Related articles you might enjoy.", x: -660, y: 670),
            line("News from our other offices.", x: -660, y: 710),
        ], excluding: "I'm writing my reply.", cap: 180))
        let near = "Meet in the west lobby.\nThe side entrance is closed."
        XCTAssertGreaterThan(capture.text.count, near.count)
        // Both the first read before typing and the query-aware second read must preserve proximity.
        for typed: String? in [nil, "Thanks, I will "] {
            XCTAssertEqual(ScreenContextProvider.cut(capture.text, cap: near.count, typed: typed,
                nearestFirst: capture.nearestFirst), near)
        }
        let relevant = ScreenContextProvider.cut(capture.text, cap: near.count, typed: "Lisbon",
            nearestFirst: capture.nearestFirst)
        XCTAssertEqual(relevant, "Old address in Lisbon.\nMeet in the west lobby.")
    }

    func testCaretOnlyReadingDropsDraftAndChromeButKeepsShortReferences() {
        let caret = CGRect(x: -500, y: 590, width: 1, height: 20)
        let layout = ScreenOCRLayout(window: window, field: nil, caret: caret, caretCropped: true)
        let result = layout.context(from: [
            line("Meet at the airport.", x: -600, y: 300),
            line("Gate B22", x: -600, y: 330),
            line("Today 3:45 PM", x: -600, y: 360),
            line("Reply   Forward  Archive", x: -600, y: 390),
            line("Jump to latest", x: -600, y: 420),
            line("Type a message…", x: -600, y: 450),
            line("I'll be there soon", x: -600, y: 550),
        ], excluding: "I'll be there soon\nThanks", cap: 300)
        XCTAssertEqual(result, "Meet at the airport.\nGate B22")
        XCTAssertEqual(OCRCleaner.readableLine("Please type a message first."), "Please type a message first.")
    }
}
