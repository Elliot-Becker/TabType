import XCTest
@testable import TabType

final class SuggestionDisplayTests: XCTestCase {
    func testOnlyWordsToTheRightOnThisLineTriggerAutomaticBubbles() {
        let prefix = "A👍🏽é"
        let cases: [(String, CaretLine, SuggestionPresentation)] = [
            ("", .clear, .inline),
            ("  \t", .clear, .inline),
            ("\u{200B}\u{FEFF}", .clear, .inline),
            (" \r\nnext paragraph", .clear, .inline),
            ("\n\nnext paragraph", .clear, .inline),
            ("\u{2028}hello", .clear, .inline),
            (" next", .word, .bubble),
            ("“Tomorrow”", .word, .bubble),
            (" 12:00", .word, .bubble),
            (" 日本語", .word, .bubble),
            ("مرحبًا", .word, .bubble),
            ("…\nnext", .occupied, .hidden),
            (" 👍🏽", .occupied, .hidden),
            (".", .occupied, .hidden)
        ]
        for (suffix, expectedLine, expectedMode) in cases {
            let line = CaretLine(text: prefix + suffix, selection: NSRange(location: prefix.utf16.count, length: 0))
            XCTAssertEqual(line, expectedLine, suffix)
            XCTAssertEqual(SuggestionPresentation.resolve(line: line, hasCaret: true,
                hasSelection: false, style: .automatic), expectedMode, suffix)
        }
    }

    func testMissingOrInvalidCaretCannotCreateAnAutomaticBubble() {
        let text = "A👍🏽é"
        for location in [-1, 2, 3, 4, text.utf16.count + 1, NSNotFound] {
            XCTAssertEqual(CaretLine(text: text, selection: NSRange(location: location, length: 0)), .unknown,
                           "UTF-16 offset \(location)")
        }
        XCTAssertEqual(CaretLine(text: "Ae\u{301}z", selection: NSRange(location: 2, length: 0)), .unknown)
        XCTAssertEqual(CaretLine(text: text, selection: NSRange(location: 5, length: 0)), .word)
        for length in [1, -1] {
            XCTAssertEqual(CaretLine(text: text, selection: NSRange(location: 0, length: length)), .unknown)
        }
        for line in [CaretLine.unknown, .occupied, .clear] {
            XCTAssertEqual(SuggestionPresentation.resolve(line: line, hasCaret: false,
                hasSelection: false, style: .automatic), .hidden)
        }
        XCTAssertEqual(SuggestionPresentation.resolve(line: .unknown, hasCaret: true,
            hasSelection: false, style: .automatic), .hidden)
        XCTAssertEqual(SuggestionPresentation.resolve(line: .word, hasCaret: false,
            hasSelection: false, style: .automatic), .window)
    }

    func testExplicitBubbleOnlyAndMirrorAndSelection() {
        for line in [CaretLine.clear, .word, .occupied, .unknown] {
            for caret in [true, false] {
                XCTAssertEqual(SuggestionPresentation.resolve(line: line, hasCaret: caret,
                    hasSelection: false, style: .separatePreview), caret ? .bubble : .window)
                for style in SuggestionDisplayStyle.allCases {
                    XCTAssertEqual(SuggestionPresentation.resolve(line: line, hasCaret: caret,
                        hasSelection: false, style: style, mirror: true), .mirror)
                    for mirror in [true, false] {
                        XCTAssertEqual(SuggestionPresentation.resolve(line: line, hasCaret: caret,
                            hasSelection: true, style: style, mirror: mirror), .hidden)
                    }
                }
            }
        }
    }

    func testInvisibleEditorMarkersCannotCreateBlankSuggestions() {
        for text in ["", "\t ", " \u{200B}\u{FEFF}", "\u{200D}\u{FE0F}", "\u{0000}"] {
            XCTAssertFalse(SuggestionPresentation.hasVisibleText(text))
        }
        for text in ["…", "👩🏽‍💻", " café", "\u{200B}next"] {
            XCTAssertTrue(SuggestionPresentation.hasVisibleText(text))
        }
    }

    func testSettingsAndExistingDisplayValues() throws {
        XCTAssertEqual(SuggestionDisplayStyle.allCases.map(\.title), ["Automatic", "Bubble only"])
        XCTAssertEqual(SuggestionDisplayStyle(rawValue: "inline"), .automatic)
        XCTAssertEqual(SuggestionDisplayStyle(rawValue: "separate"), .separatePreview)
        XCTAssertNil(SuggestionDisplayStyle(rawValue: "unknown"))
        for style in SuggestionDisplayStyle.allCases {
            XCTAssertEqual(try JSONDecoder().decode(SuggestionDisplayStyle.self, from: JSONEncoder().encode(style)), style)
        }
    }

    func testFitTriesCompleteWordsAndPreservesLeadingSpaces() {
        var tried: [String] = []
        XCTAssertTrue(SuggestionPresentation.showFittingPrefix(of: " the next week") {
            tried.append($0)
            return $0.count <= 9
        })
        XCTAssertEqual(tried, [" the next week", " the next"])
        tried = []
        XCTAssertFalse(SuggestionPresentation.showFittingPrefix(of: "tomorrow") {
            tried.append($0)
            return false
        })
        XCTAssertEqual(tried, ["tomorrow"])
    }
}
