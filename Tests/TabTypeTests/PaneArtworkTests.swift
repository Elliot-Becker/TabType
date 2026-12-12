import XCTest
@testable import TabType

final class PaneArtworkTests: XCTestCase {
    func testMotionKeepsEachIconWithinItsSlot() {
        let inset = IconStroke.width / 2
        let slot = CGRect(x: inset, y: inset, width: 24 - 2 * inset, height: 24 - 2 * inset)
        for pane in SettingsPane.allCases {
            let rest = pane.artwork()
            for frame in 0...120 {
                let time = CGFloat(frame) / 120
                let strokes = pane.artwork(progress: time)
                XCTAssertEqual(rest.count, strokes.count, pane.rawValue)
                if let fill = pane.iconHighlight(progress: time), !fill.isEmpty {
                    XCTAssertTrue(slot.contains(fill), "\(pane.rawValue) highlight at frame \(frame)")
                }
                for stroke in strokes {
                    let points: [CGPoint]
                    switch stroke {
                    case .line(let a, let b): points = [a, b]
                    case .curve(let a, let b, let c, let d): points = [a, b, c, d]
                    case .circle(let center, let radius):
                        points = [CGPoint(x: center.x - radius, y: center.y - radius),
                                  CGPoint(x: center.x + radius, y: center.y + radius)]
                    case .box(let box, _):
                        points = [box.origin, CGPoint(x: box.maxX, y: box.maxY)]
                    case .outline(let vertices): points = vertices
                    }
                    XCTAssertTrue(points.allSatisfy { slot.contains($0) }, "\(pane.rawValue) at frame \(frame)")
                }
            }
        }
    }

    func testEveryIconMovesAndSettlesOnItsMenuDrawing() {
        for pane in SettingsPane.allCases {
            let rest = pane.artwork()
            XCTAssertTrue((0.7...1).contains(pane.iconDuration))
            XCTAssertTrue((1..<20).contains { pane.artwork(progress: CGFloat($0) / 20) != rest }, pane.rawValue)
            for time: CGFloat in [-1, 0, 1, 2] {
                XCTAssertEqual(rest, pane.artwork(progress: time), pane.rawValue)
                XCTAssertTrue(pane.iconHighlight(progress: time)?.isEmpty ?? true, pane.rawValue)
            }
            for other in SettingsPane.allCases where pane != other {
                XCTAssertNotEqual(rest, other.artwork())
            }
        }
    }

    func testCogCompletesOneClockwiseRevolution() {
        var previous: CGPoint?
        var angle: CGFloat = 0
        for i in 0...120 {
            let gear = SettingsPane.general.artwork(progress: CGFloat(i) / 120)
            guard case .outline(let teeth)? = gear.first, let point = teeth.first else {
                return XCTFail("Missing gear teeth")
            }
            let vector = CGPoint(x: point.x - 12, y: point.y - 12)
            if let previous {
                let cross = previous.x * vector.y - previous.y * vector.x
                let dot = previous.x * vector.x + previous.y * vector.y
                let step = atan2(cross, dot)
                XCTAssertGreaterThan(step, 0)
                angle += step
            }
            previous = vector
        }
        XCTAssertEqual(angle, 2 * .pi, accuracy: 0.001)
    }

    func testTextCursorDragsSelectionLeftAndHoldsAcrossTheT() throws {
        let pane = SettingsPane.textTools
        var previousX: CGFloat = 24
        for i in 0...10 {
            let time = CGFloat(i) / 20
            let selection = try XCTUnwrap(pane.iconHighlight(progress: time))
            XCTAssertLessThanOrEqual(selection.minX, previousX)
            XCTAssertEqual(selection.maxX, 19.5)
            XCTAssertTrue(pane.artwork(progress: time).contains {
                if case .line(let start, let end) = $0 {
                    return start.x == selection.minX && end.x == start.x && end.y - start.y > 15
                }
                return false
            })
            previousX = selection.minX
        }
        let held = try XCTUnwrap(pane.iconHighlight(progress: 0.5))
        XCTAssertTrue(held.contains(CGRect(x: 6, y: 6, width: 10, height: 12)))
        XCTAssertEqual(held, pane.iconHighlight(progress: 0.65))
    }

    func testShortcutsPressesFourDifferentKeysThenSpace() throws {
        let pane = SettingsPane.shortcuts
        let rest = pane.artwork()
        var pressed = Set<Int>()
        for beat in 0..<5 {
            let time = CGFloat(beat) / 5 + 0.08
            let highlight = try XCTUnwrap(pane.iconHighlight(progress: time))
            let frame = pane.artwork(progress: time)
            let changed = frame.indices.filter { frame[$0] != rest[$0] }
            XCTAssertEqual(changed.count, 1)
            let index = try XCTUnwrap(changed.first)
            XCTAssertTrue(pressed.insert(index).inserted)
            guard case .line(let start, let end) = frame[index] else { return XCTFail("Expected a key") }
            XCTAssertTrue(highlight.contains(start) && highlight.contains(end))
            XCTAssertEqual(end.x - start.x > 5, beat == 4)
        }
    }
}
