import Foundation

/// Shared 24-point artwork for the sidebar and template menu images.
enum IconStroke: Equatable, Sendable {
    case line(CGPoint, CGPoint)
    case curve(CGPoint, CGPoint, CGPoint, CGPoint)
    case circle(CGPoint, CGFloat)
    case box(CGRect, CGFloat)
    case outline([CGPoint])

    static let width: CGFloat = 1.85
}

/// A single forward clock lets a gear turn all the way around and a keyboard
/// play several beats. Every icon ends on the exact drawing used by the menu.
private struct Motion {
    let time: CGFloat

    init(_ progress: CGFloat) {
        time = min(1, max(0, progress))
    }

    /// Smooth start and finish, with a stationary hold outside the interval.
    func move(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let t = min(1, max(0, (time - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    func pulse(_ start: CGFloat, _ peak: CGFloat, _ end: CGFloat) -> CGFloat {
        move(start, peak) - move(peak, end)
    }

    var cursor: CGFloat {
        19.5 - 16 * (move(0.04, 0.45) - move(0.67, 1))
    }

    /// Alternate hands, then strike the spacebar. The same timing drives the
    /// depression of each key and the brief wash of ink behind it.
    var keyPress: (index: Int, depth: CGFloat) {
        let sequence = [1, 6, 3, 4, 8]
        let beat = min(Int(time * 5), sequence.count - 1)
        let start = CGFloat(beat) / 5
        return (sequence[beat], pulse(start, start + 0.08, start + 0.2))
    }

    static func keyCenter(_ index: Int) -> CGPoint {
        if index == 8 { return CGPoint(x: 12, y: 16) }
        return CGPoint(x: 6 + 4 * (index % 4), y: index < 4 ? 8 : 12)
    }
}

extension SettingsPane {
    var iconDuration: TimeInterval {
        switch self {
        case .textTools, .shortcuts: return 1.0
        case .general: return 0.94
        case .dashboard, .context, .advanced, .statistics: return 0.86
        case .engine, .personalization, .apps, .emoji: return 0.8
        case .setup, .about: return 0.72
        }
    }

    /// Translucent foreground behind the glyph. The selected row's foreground
    /// is already adapted to the system accent and appearance.
    func iconHighlight(progress: CGFloat) -> CGRect? {
        let motion = Motion(progress)
        switch self {
        case .textTools:
            return CGRect(x: motion.cursor, y: 3.5, width: 19.5 - motion.cursor, height: 17)
        case .shortcuts:
            let (index, depth) = motion.keyPress
            let center = Motion.keyCenter(index)
            let w = depth * (index == 8 ? 13 : 4)
            return CGRect(x: center.x - w / 2, y: center.y - 1.3 * depth, width: w, height: 4 * depth)
        case .engine:
            let r = 4 * motion.pulse(0.2, 0.52, 0.86)
            return CGRect(x: 12 - r, y: 12 - r, width: 2 * r, height: 2 * r)
        default:
            return nil
        }
    }

    func artwork(progress: CGFloat = 0) -> [IconStroke] {
        let motion = Motion(progress)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) -> IconStroke {
            .line(point(x, y), point(endX, endY))
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> IconStroke {
            .box(CGRect(x: x, y: y, width: w, height: h), r)
        }

        let ring = IconStroke.circle(point(12, 12), 9.5)
        switch self {
        case .dashboard:
            // The four tiles rearrange like a small split view.
            let top = 12 + 3 * motion.pulse(0, 0.32, 0.78)
            let bottom = 12 - 3 * motion.pulse(0.22, 0.6, 1)
            let row = 12 + 2 * motion.pulse(0.1, 0.46, 0.9)
            return [box(2.5, 2.5, top - 4, row - 4, 1.8),
                    box(top + 1.5, 2.5, 20 - top, row - 4, 1.8),
                    box(2.5, row + 1.5, bottom - 4, 20 - row, 1.8),
                    box(bottom + 1.5, row + 1.5, 20 - bottom, 20 - row, 1.8)]
        case .setup:
            let draw = 1 - motion.pulse(0, 0.27, 0.73)
            let elbow = min(3 * draw, 1), tip = max((3 * draw - 1) / 2, 0)
            let x = 7.5 + 3 * elbow, y = 12 + 3 * elbow
            let bounce = motion.pulse(0.54, 0.75, 1) - motion.pulse(0, 0.26, 0.5)
            return [.circle(point(12, 12), 9.5 + 0.75 * bounce),
                    line(7.5, 12, x, y), line(x, y, x + 6 * tip, y - 6 * tip)]
        case .general:
            let turn = motion.time == 1 ? 0 : motion.move(0, 1) * 2 * CGFloat.pi
            var gear: [CGPoint] = []
            for tooth in 0..<8 {
                let angle = CGFloat(tooth) * .pi / 4 + turn
                for (offset, radius) in [(-0.30, 8.0), (-0.17, 10.0), (0.17, 10.0), (0.30, 8.0)] {
                    let a = angle + CGFloat(offset)
                    gear.append(point(12 + cos(a) * CGFloat(radius), 12 + sin(a) * CGFloat(radius)))
                }
            }
            return [.outline(gear), .circle(point(12, 12), 3.35)]
        case .engine:
            let r = 3 + motion.pulse(0.22, 0.52, 1) - motion.pulse(0, 0.2, 0.4)
            var chip = [box(5, 5, 14, 14, 3), box(12 - r, 12 - r, 2 * r, 2 * r, 1.2)]
            for i in 0..<3 {
                let pin = CGFloat(8 + 4 * i), start = CGFloat(i) * 0.1
                let end = 2 + 2 * motion.pulse(start, start + 0.18, start + 0.5)
                chip += [line(pin, end, pin, 5), line(24 - pin, 19, 24 - pin, 24 - end),
                         line(end, 24 - pin, 5, 24 - pin), line(19, pin, 24 - end, pin)]
            }
            return chip
        case .personalization:
            let turn = motion.pulse(0, 0.3, 0.95)
            let nod = motion.pulse(0.22, 0.47, 0.74)
            let shoulder = 13 + nod - turn
            return [ring, .circle(point(12 + 2 * turn, 9 - turn + 2 * nod), 3),
                    .curve(point(5.7, 19), point(6.5 + 2 * turn, shoulder),
                           point(17.5 + turn, shoulder), point(18.3, 19))]
        case .textTools:
            let x = motion.cursor
            return [line(6, 6, 16, 6), line(6, 6, 6, 8), line(16, 6, 16, 8),
                    line(11, 6, 11, 18), line(8.5, 18, 13.5, 18), line(x, 4, x, 20),
                    line(x - 2, 3.5, x + 2, 3.5), line(x - 2, 20.5, x + 2, 20.5)]
        case .emoji:
            let grin = motion.pulse(0, 0.45, 1)
            let wink = motion.move(0.14, 0.35) - motion.move(0.58, 0.8)
            let y = 9.5 - grin
            return [ring, line(8.5, y - 0.5, 8.5, y + 0.5),
                    .curve(point(15.5 - 1.8 * wink, y - 0.5 + wink), point(15.5 - wink, y - wink),
                           point(15.5 + wink, y - wink), point(15.5 + 1.8 * wink, y + 0.5)),
                    .curve(point(8 - grin, 14 - grin), point(10 - 2 * grin, 17 + 2 * grin),
                           point(14 + 2 * grin, 17 + 2 * grin), point(16 + grin, 14 - grin))]
        case .shortcuts:
            let press = motion.keyPress
            var keys = [box(1.75, 4, 20.5, 16, 3)]
            for i in 0...8 {
                let key = Motion.keyCenter(i)
                let depth = press.index == i ? press.depth : 0
                let r = (i == 8 ? 4.0 : 0.08) + 0.87 * depth
                let y = key.y + 0.85 * depth
                keys.append(line(key.x - r, y, key.x + r, y))
            }
            return keys
        case .context:
            // Scan the page from right to left, tipping the lens as it moves.
            let scan = motion.pulse(0, 0.44, 1)
            let x = 15 - 4.5 * scan
            let y = 14 - 1.2 * motion.pulse(0.12, 0.52, 0.94)
            let angle = CGFloat.pi / 4 - 0.38 * scan
            let dx = cos(angle), dy = sin(angle)
            return [line(10, 21.5, 6, 21.5),
                    .curve(point(6, 21.5), point(4.3, 21.5), point(3, 20.2), point(3, 18.5)),
                    line(3, 18.5, 3, 5.5),
                    .curve(point(3, 5.5), point(3, 3.8), point(4.3, 2.5), point(6, 2.5)),
                    line(6, 2.5, 15, 2.5),
                    .curve(point(15, 2.5), point(16.7, 2.5), point(18, 3.8), point(18, 5.5)),
                    line(18, 5.5, 18, 7), line(7, 7, 12, 7),
                    .circle(point(x, y), 3.75),
                    line(x + 3.75 * dx, y + 3.75 * dy, x + 9.5 * dx, y + 9.5 * dy)]
        case .apps:
            let shrink = motion.pulse(0, 0.38, 0.79) - 0.08 * motion.pulse(0.65, 0.8, 1)
            let x = 2.5 + 4 * shrink, y = 3 + 7 * shrink
            let dock = 2 * motion.pulse(0.1, 0.45, 0.9)
            return [box(x, y, 24 - 2 * x, 13 - 6 * shrink, 3 - shrink),
                    line(x + 0.5, y + 4 - shrink, 23.5 - x, y + 4 - shrink),
                    line(7 - dock, 20, 17 + dock, 20)]
        case .advanced:
            var tracks: [IconStroke] = []
            for i in 0...2 {
                let start = CGFloat(i) * 0.13
                let slide = 8 * motion.pulse(start, start + 0.32, start + 0.74)
                let x = i == 1 ? 16 - slide : CGFloat(8 + i / 2) + slide
                let y = CGFloat(5 + 7 * i)
                tracks += [line(2.5, y, x - 2.25, y), .circle(point(x, y), 2.25), line(x + 2.25, y, 21.5, y)]
            }
            return tracks
        case .statistics:
            var bars = [line(2.5, 21, 21.5, 21)]
            for (i, height) in [CGFloat(5), 13, 8].enumerated() {
                let x = CGFloat(5 + 7 * i), start = CGFloat(i) * 0.13
                let dip = motion.pulse(start, start + 0.18, start + 0.42)
                let rise = motion.pulse(start + 0.24, start + 0.46, start + 0.74)
                let value = height * (1 - 0.72 * dip) + (14 - height) * rise
                bars.append(line(x, 17, x, 17 - value))
            }
            return bars
        case .about:
            let squash = motion.pulse(0, 0.13, 0.28) + motion.pulse(0.54, 0.72, 1)
            let leap = motion.pulse(0.13, 0.38, 0.7)
            let y = 7.6 + 2 * squash - 2.5 * leap
            let stem = 11.5 + 1.7 * squash
            return [ring, line(12, y - 0.2, 12, y + 0.2), line(10.5, stem, 12, stem),
                    line(12, stem, 12, 16.5), line(10.5, 16.5, 13.5, 16.5)]
        }
    }
}
