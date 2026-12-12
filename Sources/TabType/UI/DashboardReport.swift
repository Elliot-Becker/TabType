import Foundation

/// Daily counts have a different start date from the older all-time counters.
struct DashboardReport {
    enum Metric: String, CaseIterable, Identifiable {
        case words = "Words completed"
        case shown = "Suggestions shown"
        case accepts = "Accepts"

        var id: String { rawValue }

        func count(_ day: WritingActivity.Day) -> Int {
            switch self {
            case .words: day.words
            case .shown: day.shown
            case .accepts: day.accepted
            }
        }
    }

    let days: [WritingActivity.Day]
    let metric: Metric

    var trackedCount: Int { days.filter(\.isTracked).count }

    func total(_ metric: Metric) -> Int {
        days.reduce(0) { $0 + metric.count($1) }
    }

    /// Three equal grid intervals, rounded up so the highest bar always fits.
    var step: Int {
        let peak = days.map(metric.count).max() ?? 0
        let minimum = max(1, Int(ceil(Double(peak) / 3)))
        let magnitude = pow(10.0, floor(log10(Double(minimum))))
        let factor = [1.0, 2, 2.5, 5, 10].first { $0 * magnitude >= Double(minimum) } ?? 10
        return Int(ceil(factor * magnitude))
    }

    func selected(_ date: Date?) -> WritingActivity.Day? {
        days.first { $0.date == date } ?? days.last
    }

    static func greeting(name: String, hour: Int) -> String {
        let greeting = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        guard let firstName = name.split(whereSeparator: \.isWhitespace).first else { return greeting }
        return "\(greeting), \(firstName)"
    }
}
