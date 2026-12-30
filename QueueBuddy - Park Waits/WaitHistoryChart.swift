import SwiftUI
import Charts

/// Wait-time history for one ride, drawn against real time.
///
/// - The x-axis spans the whole selected range ending now, so an hour is
///   always the same width and closed periods show as gaps.
/// - 24H plots the posted wait every 10 minutes. 7D, 30D and 90D plot the
///   hourly average with a band from that hour's lowest to highest wait.
/// - Stretches where the ride was down are shaded red.
/// - Drag across the chart to read any point.
struct WaitHistoryChart: View {
    let series: WaitHistorySeries
    let tone: Color
    /// When "now" is. Injected so previews and tests are deterministic.
    var now: Date = Date()

    /// Axis labels use park time. All seven supported parks are in
    /// Orlando, so that is Eastern time regardless of where the phone is.
    static let parkTimeZone = TimeZone(identifier: "America/New_York") ?? .current

    @State private var selectedDate: Date?

    private var range: WaitHistoryClient.Range { series.range }
    private var domain: ClosedRange<Date> { now.addingTimeInterval(-range.seconds)...now }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.parkTimeZone
        return calendar
    }

    /// Top of the y-axis: the highest wait, rounded up to a tidy step.
    private var yMax: Int {
        let peak = max(series.highest ?? 0, 20)
        let step = peak <= 60 ? 15 : (peak <= 120 ? 30 : 60)
        return Int((Double(peak) / Double(step)).rounded(.up)) * step
    }

    private var selection: (date: Date, point: WaitHistoryPoint?)? {
        guard let selectedDate else { return nil }
        return (selectedDate, series.point(nearest: selectedDate))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            readout
            chart
                .frame(height: 170)
            statsRow
        }
        .environment(\.timeZone, Self.parkTimeZone)
        .environment(\.calendar, calendar)
    }

    // MARK: - Readout

    /// One fixed-height line above the plot: the scrubbed point while
    /// dragging, otherwise a hint. Kept out of the plot so it never
    /// clips at the edges or covers the line.
    private var readout: some View {
        HStack(spacing: 8) {
            if let selection {
                if let point = selection.point {
                    Text(Self.valueText(for: point))
                        .font(DB.mono(12, weight: .bold))
                        .foregroundStyle(point.isDown ? DB.red : DB.text)
                    Text(timeText(point.at))
                        .font(DB.mono(11))
                        .foregroundStyle(DB.muted)
                } else {
                    Text("CLOSED")
                        .font(DB.mono(12, weight: .bold))
                        .foregroundStyle(DB.muted)
                    Text(timeText(selection.date))
                        .font(DB.mono(11))
                        .foregroundStyle(DB.muted)
                }
            } else {
                Text(range == .day ? "POSTED WAIT · DRAG TO INSPECT" : "HOURLY AVERAGE · DRAG TO INSPECT")
                    .font(DB.mono(10))
                    .tracking(1.2)
                    .foregroundStyle(DB.dim)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    static func valueText(for point: WaitHistoryPoint) -> String {
        guard let minutes = point.minutes else { return "DOWN" }
        if let low = point.low, let high = point.high, low != high {
            return "AVG \(minutes) MIN · \(low)–\(high)"
        }
        return "\(minutes) MIN"
    }

    private func timeText(_ date: Date) -> String {
        var style: Date.FormatStyle
        switch range {
        case .day:
            style = Date.FormatStyle().hour().minute()
        case .week:
            style = Date.FormatStyle().weekday(.abbreviated).hour()
        case .month, .quarter:
            style = Date.FormatStyle().month(.abbreviated).day().hour()
        }
        style.timeZone = Self.parkTimeZone
        return date.formatted(style).uppercased()
    }

    // MARK: - Chart

    private var chart: some View {
        Chart {
            // Down periods, behind everything.
            ForEach(Array(series.downSpans.enumerated()), id: \.offset) { _, span in
                RectangleMark(
                    xStart: .value("Down from", span.lowerBound),
                    xEnd: .value("Down until", span.upperBound),
                    yStart: .value("Bottom", 0),
                    yEnd: .value("Top", yMax)
                )
                .foregroundStyle(DB.red.opacity(0.16))
                .accessibilityLabel("Ride down")
            }

            ForEach(Array(series.segments.enumerated()), id: \.offset) { index, segment in
                ForEach(segment) { point in
                    if let minutes = point.minutes {
                        if let low = point.low, let high = point.high {
                            // Hourly: band from the hour's low to its high.
                            AreaMark(
                                x: .value("Time", point.at),
                                yStart: .value("Lowest", low),
                                yEnd: .value("Highest", high),
                                series: .value("Run", "band-\(index)")
                            )
                            .foregroundStyle(tone.opacity(0.22))
                            .interpolationMethod(.monotone)
                        } else {
                            // 10-minute samples: soft fill under the line.
                            AreaMark(
                                x: .value("Time", point.at),
                                yStart: .value("Zero", 0),
                                yEnd: .value("Wait", minutes),
                                series: .value("Run", "fill-\(index)")
                            )
                            .foregroundStyle(
                                LinearGradient(colors: [tone.opacity(0.28), tone.opacity(0.02)],
                                               startPoint: .top, endPoint: .bottom)
                            )
                            .interpolationMethod(.monotone)
                        }
                        LineMark(
                            x: .value("Time", point.at),
                            y: .value("Wait", minutes),
                            series: .value("Run", "line-\(index)")
                        )
                        .foregroundStyle(tone)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                    }
                }
            }

            // A lone sample has no line to draw; give it a dot.
            ForEach(series.segments.filter { $0.count == 1 }.compactMap(\.first)) { point in
                if let minutes = point.minutes {
                    PointMark(x: .value("Time", point.at), y: .value("Wait", minutes))
                        .symbolSize(18)
                        .foregroundStyle(tone)
                }
            }

            // Where the series currently ends.
            if selection == nil, let last = series.points.last, let minutes = last.minutes {
                PointMark(x: .value("Time", last.at), y: .value("Wait", minutes))
                    .symbolSize(46)
                    .foregroundStyle(tone)
            }

            if let selection {
                RuleMark(x: .value("Selected", selection.point?.at ?? selection.date))
                    .foregroundStyle(DB.text.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                if let point = selection.point, let minutes = point.minutes {
                    PointMark(x: .value("Time", point.at), y: .value("Wait", minutes))
                        .symbolSize(70)
                        .foregroundStyle(DB.text)
                }
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: 0...yMax)
        .chartXSelection(value: $selectedDate)
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: xAxisValues) { value in
                AxisGridLine().foregroundStyle(DB.line)
                AxisValueLabel(anchor: .top) {
                    if let date = value.as(Date.self) {
                        Text(axisLabel(date))
                            .font(DB.mono(9))
                            .foregroundStyle(DB.dim)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(DB.line)
                AxisValueLabel {
                    if let minutes = value.as(Int.self) {
                        Text("\(minutes)")
                            .font(DB.mono(9))
                            .foregroundStyle(DB.dim)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("waitHistoryChart")
        // Dragging across the chart reads a value; it must not go back.
        .blocksSwipeBack()
    }

    /// Tick positions on park-time boundaries: every 6 hours for 24H,
    /// each midnight for 7D, each Monday for 30D, the 1st of each month for 90D.
    private var xAxisValues: [Date] {
        let start = domain.lowerBound
        var ticks: [Date] = []
        switch range {
        case .day:
            guard var tick = calendar.dateInterval(of: .hour, for: start)?.start else { return [] }
            while tick <= now {
                if tick >= start, calendar.component(.hour, from: tick) % 6 == 0 { ticks.append(tick) }
                tick = tick.addingTimeInterval(3600)
            }
        case .week, .month, .quarter:
            var tick = calendar.startOfDay(for: start)
            while tick <= now {
                let isTick: Bool
                switch range {
                case .week:    isTick = true
                case .quarter: isTick = calendar.component(.day, from: tick) == 1
                default:       isTick = calendar.component(.weekday, from: tick) == 2
                }
                if tick >= start, isTick { ticks.append(tick) }
                guard let next = calendar.date(byAdding: .day, value: 1, to: tick) else { break }
                tick = next
            }
        }
        return ticks
    }

    private func axisLabel(_ date: Date) -> String {
        var style: Date.FormatStyle
        switch range {
        case .day:   style = Date.FormatStyle().hour(.defaultDigits(amPM: .abbreviated))
        case .week:  style = Date.FormatStyle().weekday(.abbreviated)
        case .month: style = Date.FormatStyle().month(.abbreviated).day()
        case .quarter: style = Date.FormatStyle().month(.abbreviated)
        }
        style.timeZone = Self.parkTimeZone
        return date.formatted(style).uppercased()
    }

    // MARK: - Stats

    private var statsRow: some View {
        HStack(spacing: 0) {
            stat("LOW", series.lowest)
            stat("AVG", series.average)
            stat("PEAK", series.highest)
            Spacer(minLength: 8)
            if TimeZone.current.secondsFromGMT(for: now) != Self.parkTimeZone.secondsFromGMT(for: now) {
                Text("PARK TIME")
                    .font(DB.mono(9))
                    .tracking(1.2)
                    .foregroundStyle(DB.dim)
            }
        }
    }

    private func stat(_ label: String, _ minutes: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(label)
                .font(DB.mono(9))
                .tracking(1.2)
                .foregroundStyle(DB.dim)
            Text(minutes.map { "\($0)" } ?? "—")
                .font(DB.mono(13, weight: .bold))
                .foregroundStyle(DB.text)
        }
        .padding(.trailing, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized) \(minutes.map { "\($0) minutes" } ?? "unknown")")
    }

    private var accessibilitySummary: String {
        guard let low = series.lowest, let high = series.highest, let average = series.average else {
            return "No wait history for the last \(range.label)"
        }
        var text = "Wait history, last \(range.label). Lowest \(low), average \(average), peak \(high) minutes."
        if !series.downSpans.isEmpty { text += " Ride was down \(series.downSpans.count) time\(series.downSpans.count == 1 ? "" : "s")." }
        return text
    }
}
