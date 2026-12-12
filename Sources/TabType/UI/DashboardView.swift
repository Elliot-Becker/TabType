import AppKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject private var stats = Statistics.shared
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.calendar) private var calendar
    @State private var interval = 7
    @State private var metric = DashboardReport.Metric.words
    @State private var selectedDate: Date?
    @State private var hoveredDate: Date?

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let days = stats.activity.days(ending: clock.date, count: interval, calendar: calendar)
            let report = DashboardReport(days: days, metric: metric)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header(clock.date)
                    DashboardStatus()
                    activity(report)
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 26)
                .frame(maxWidth: 1040)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: days.last?.date) { clearSelection() }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityIdentifier("dashboard")
    }

    private func header(_ date: Date) -> some View {
        let greeting = DashboardReport.greeting(name: settings.authorName, hour: calendar.component(.hour, from: date))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                welcome(greeting, date: date).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                lifetime.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 16) {
                welcome(greeting, date: date)
                lifetime
            }
        }
    }

    private func welcome(_ greeting: String, date: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(greeting)
                .font(InterfaceFont.greeting)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("dashboard.greeting")
            Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(InterfaceFont.body).foregroundStyle(.secondary)
        }
    }

    private var lifetime: some View {
        HStack(spacing: 15) {
            Divider()
            metricValue(stats.wordsCompleted.formatted(), "Words completed", "Words inserted using TabType since the last reset.")
            Divider()
            metricValue(stats.suggestionsAccepted.formatted(), "Accepts", "Each time you accept text counts, including word by word.")
            Divider()
            metricValue(stats.latencyPercentiles.map { "\($0.p50) ms" } ?? "—",
                        "Typical response", "Median wait for up to 500 recent suggestions. 1,000 ms equals one second.")
        }
        .frame(height: 38)
    }

    private func metricValue(_ value: String, _ label: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(InterfaceFont.title).monospacedDigit()
            Text(label).foregroundStyle(.secondary).font(InterfaceFont.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
        .help(hint)
    }

    private func activity(_ report: DashboardReport) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Writing activity").font(InterfaceFont.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Activity period", selection: $interval) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .accessibilityIdentifier("dashboard.period")
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .onChange(of: interval) { clearSelection() }
            }
            HStack(spacing: 20) {
                ForEach(DashboardReport.Metric.allCases) { option in
                    Button { metric = option } label: {
                        HStack(spacing: 5) {
                            Text(option.rawValue)
                            Text(report.total(option).formatted()).monospacedDigit()
                                .font(InterfaceFont.secondary.weight(.medium))
                        }
                        .padding(.bottom, 10).contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if metric == option { Capsule().fill(.tint).frame(height: 2) }
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(metric == option ? .primary : .secondary)
                    .accessibilityAddTraits(metric == option ? .isSelected : [])
                    .help("Show \(option.rawValue.lowercased()) for this period")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottom) { Divider() }

            if report.trackedCount == 0 {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar").font(InterfaceFont.title).foregroundStyle(.secondary)
                    Text("Your first suggestion starts the chart").font(InterfaceFont.heading)
                    Text("Daily counts start with this version. Your earlier totals are still shown above.")
                        .font(InterfaceFont.secondary).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    PaneLink(title: "Review Setup", destination: .setup)
                }
                .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                ActivityBars(report: report, selected: $selectedDate, hovered: $hoveredDate)
                if let day = report.selected(hoveredDate ?? selectedDate) {
                    daySummary(day)
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "lock").accessibilityHidden(true)
                Text("Daily counts stay on this Mac.").font(InterfaceFont.secondary)
                Spacer()
                PaneLink(title: "View Statistics", destination: .statistics)
            }
            .foregroundStyle(.secondary)
        }
    }

    private func daySummary(_ day: WritingActivity.Day) -> some View {
        HStack(spacing: 10) {
            Text(calendar.isDateInToday(day.date) ? "Today" : day.date.formatted(.dateTime.month().day()))
                .fontWeight(.medium)
            if day.isTracked {
                Text("\(day.words.formatted()) words  ·  \(day.shown.formatted()) shown  ·  \(day.accepted.formatted()) accepts")
                    .foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text("No daily data for this date.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if selectedDate != nil {
                Button("Today") { clearSelection() }.buttonStyle(.link)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func clearSelection() {
        hoveredDate = nil
        selectedDate = nil
    }
}

/// Fixed day slots keep missing dates distinct from days with a count of zero.
/// The entire slot is selectable, even for a very short bar.
private struct ActivityBars: View {
    let report: DashboardReport
    @Binding var selected: Date?
    @Binding var hovered: Date?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let step = report.step
        let active = report.selected(hovered ?? selected)?.date
        return HStack(spacing: 10) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach((0...3).reversed(), id: \.self) { level in
                    Text((step * level).formatted()).monospacedDigit().fixedSize().frame(height: 0)
                    if level > 0 { Spacer(minLength: 0) }
                }
            }
            .padding(.bottom, 26)
            .foregroundStyle(.secondary)
            HStack(spacing: 0) {
                ForEach(report.days) { day in
                    bar(day, active: day.date == active, maxValue: 3 * step)
                }
            }
            .background {
                VStack(spacing: 0) {
                    ForEach(0..<4) { index in
                        Divider()
                        if index != 3 { Spacer(minLength: 0) }
                    }
                }
                .padding(.bottom, 26)
            }
        }
        .font(InterfaceFont.secondary)
        .frame(height: 158)
        .padding(.top, 6)
        .onDisappear { hovered = nil }
    }

    private func bar(_ day: WritingActivity.Day, active: Bool, maxValue: Int) -> some View {
        let value = report.metric.count(day)
        let compact = report.days.count > 7
        let label = day.date.formatted(compact ? .dateTime.day() : .dateTime.weekday(.abbreviated))
        let showLabel = !compact || day == report.days.last ||
            [0, 6, 12, 18, 24].contains(report.days.firstIndex(of: day) ?? -1)
        return Button {
            selected = day.date == report.days.last?.date ? nil : day.date
        } label: {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let fraction = CGFloat(value) / CGFloat(maxValue)
                    let width = min(compact ? 15 : 46, proxy.size.width * (compact ? 0.7 : 0.54))
                    RoundedRectangle(cornerRadius: compact ? 3 : 6, style: .continuous)
                        .fill(day.isTracked ? Color.accentColor : Color.secondary)
                        .opacity(active ? 1 : contrast == .increased ? 0.72 : 0.33)
                        .frame(width: width, height: max(day.isTracked ? 3 : 1, proxy.size.height * fraction))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                Text(showLabel ? label : "").fixedSize()
                    .foregroundStyle(active ? .primary : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26, alignment: .bottom)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(day.date.formatted(date: .long, time: .omitted))
        .accessibilityValue(day.isTracked ? "\(report.metric.rawValue), \(value)" : "No daily data")
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { inside in
            if inside { hovered = day.date }
            else if hovered == day.date { hovered = nil }
        }
    }
}
