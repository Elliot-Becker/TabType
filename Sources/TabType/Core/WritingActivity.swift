import Foundation

/// Local calendar days only. Neither the source app nor the text is recorded.
struct WritingActivity: Sendable {
    static let retention = 30

    struct Day: Identifiable, Equatable, Sendable {
        var id: Date { date }
        let date: Date
        let words: Int
        let shown: Int
        let accepted: Int
        let isTracked: Bool
    }

    enum Event {
        case shown
        case accepted(words: Int)
    }

    private struct Counts: Sendable {
        var words = 0
        var shown = 0
        var accepted = 0
    }

    private var counts: [Int: Counts] = [:]
    private var firstDay: Int?

    /// A local date label, stable across locale changes and travel. Apply the
    /// offset at the event first so both occurrences of a repeated hour agree.
    /// Calendar handles stepping between dates, including 23- and 25-hour days.
    private static func number(_ date: Date, calendar: Calendar) -> Int {
        let local = date.timeIntervalSince1970 + Double(calendar.timeZone.secondsFromGMT(for: date))
        return Int(floor(local / 86_400))
    }

    func days(ending date: Date, count: Int, calendar: Calendar = .current) -> [Day] {
        guard count > 0 else { return [] }
        return (0..<min(count, Self.retention)).reversed().compactMap { offset in
            guard let local = calendar.date(byAdding: .day, value: -offset, to: date) else { return nil }
            let number = Self.number(local, calendar: calendar)
            let total = counts[number] ?? Counts()
            return Day(date: calendar.startOfDay(for: local), words: total.words,
                       shown: total.shown, accepted: total.accepted,
                       isTracked: firstDay.map { number >= $0 } ?? false)
        }
    }

    /// Keep a fixed number of slots. Each event updates only four integers,
    /// avoiding re-encoding the full history while the user is typing.
    private static let firstKey = "stat_activityFirstDay"
    private static func key(_ number: Int) -> String { "stat_activityDay_\(number % retention)" }

    init() {}

    init(defaults: UserDefaults, now: Date = Date(), calendar: Calendar = .current) {
        let today = Self.number(now, calendar: calendar)
        // A westbound trip can put the last event one or even two local
        // dates ahead. Keep those counts when the app reopens after travel.
        let validDays = (today - Self.retention + 1)...(today + 2)
        for slot in 0..<Self.retention {
            let key = Self.key(slot)
            guard let row = defaults.array(forKey: key) as? [Int] else { continue }
            guard row.count == 4, validDays.contains(row[0]), Self.key(row[0]) == key,
                  row.dropFirst().allSatisfy({ $0 >= 0 && $0 <= Int(Int32.max) }) else {
                defaults.removeObject(forKey: key)
                continue
            }
            counts[row[0]] = Counts(words: row[1], shown: row[2], accepted: row[3])
        }
        firstDay = counts.keys.min()
        if let stored = defaults.object(forKey: Self.firstKey) as? Int,
           stored <= validDays.upperBound, stored < (firstDay ?? Int.max) {
            firstDay = stored
        }
        trim(ending: today, defaults: defaults)
    }

    mutating func record(_ event: Event, at date: Date = Date(), calendar: Calendar = .current,
                         defaults: UserDefaults? = nil) {
        let today = Self.number(date, calendar: calendar)
        if counts[today] == nil { trim(ending: today, defaults: defaults) }
        if today < (firstDay ?? Int.max) {
            firstDay = today
            defaults?.set(today, forKey: Self.firstKey)
        }
        var total = counts[today] ?? Counts()
        switch event {
        case .shown:
            total.shown += 1
        case .accepted(let words):
            // One suggestion can be accepted in several key presses.
            total.accepted += 1
            total.words += max(0, words)
        }
        counts[today] = total
        defaults?.set([today, total.words, total.shown, total.accepted], forKey: Self.key(today))
    }

    private mutating func trim(ending today: Int, defaults: UserDefaults?) {
        let start = max(today, counts.keys.max() ?? today) - Self.retention + 1
        for number in counts.keys where number < start {
            counts.removeValue(forKey: number)
            defaults?.removeObject(forKey: Self.key(number))
        }
        if let firstDay, firstDay < start {
            self.firstDay = start
            defaults?.set(start, forKey: Self.firstKey)
        }
    }

    mutating func reset(defaults: UserDefaults) {
        self = WritingActivity()
        defaults.removeObject(forKey: Self.firstKey)
        for slot in 0..<Self.retention { defaults.removeObject(forKey: Self.key(slot)) }
    }
}
