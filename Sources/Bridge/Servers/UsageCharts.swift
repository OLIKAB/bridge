import Charts
import Shared
import SwiftUI

struct UsageSample: Identifiable, Equatable {
    let date: Date
    /// Sum of %CPU over the dev processes (100 = one full core).
    let cpu: Double
    /// Sum of memory in MB.
    let memory: Double

    var id: Date { date }
}

enum UsageFormat {
    static func cpu(_ value: Double) -> String { "\(String(Int(value.rounded())))%" }

    static func memory(_ megabytes: Double) -> String {
        megabytes >= 1024 ? String(format: "%.1f GB", megabytes / 1024) : "\(String(Int(megabytes))) MB"
    }

    /// A change in memory with its sign, the minus a real one so it lines up with the plus.
    static func memoryChange(_ megabytes: Double) -> String {
        "\(megabytes < 0 ? "\u{2212}" : "+")\(memory(abs(megabytes)))"
    }
}

/// What makes a process worth a look, read from its own last five minutes: busy for a whole minute,
/// or memory that keeps growing (a leak, or a watcher piling up). Only these turn a row's figure
/// orange; a process that's merely big stays grey.
struct UsageStrain: OptionSet, Equatable {
    let rawValue: Int
    static let cpu = UsageStrain(rawValue: 1)
    static let memory = UsageStrain(rawValue: 2)

    init(rawValue: Int) { self.rawValue = rawValue }

    init(_ samples: [UsageSample], now: Date = Date()) {
        var strain: UsageStrain = []
        guard let first = samples.first, let last = samples.last else { self = strain; return }

        // Busy: every sample of the last minute at 80 % of a core or more, and the samples really
        // cover the minute, so one hot scan after a start doesn't count.
        let lastMinute = samples.filter { $0.date >= now.addingTimeInterval(-60) }
        if let oldest = lastMinute.first, oldest.date <= now.addingTimeInterval(-50),
           lastMinute.allSatisfy({ $0.cpu >= 80 }) {
            strain.insert(.cpu)
        }

        // Growing: at least two minutes seen, up by 100 MB or a quarter, and the last third all above
        // the first third, so a single spike (a build, a page load) that falls back doesn't count.
        if last.date.timeIntervalSince(first.date) >= 120 {
            let third = max(samples.count / 3, 1)
            let early = samples.prefix(third).map(\.memory).max() ?? 0
            let late = samples.suffix(third).map(\.memory).min() ?? 0
            if last.memory - first.memory >= max(100, first.memory * 0.25), late > early {
                strain.insert(.memory)
            }
        }
        self = strain
    }
}

/// Small header with CPU and memory sparklines for the last few minutes. Who uses what is in the
/// rows below (each row's memory, sorted by it if asked for, orange for strain): a breakdown here
/// (a donut, then a ranked list with bars) only listed the same processes a second time.
struct UsageHeader: View {
    let samples: [UsageSample]

    var body: some View {
        HStack(spacing: 12) {
            UsageChart(title: "CPU", samples: samples, value: \.cpu, format: UsageFormat.cpu,
                       scale: .fromZero(atLeast: 25))
            UsageChart(title: "Memory", samples: samples, value: \.memory, format: UsageFormat.memory,
                       scale: .zoomed, showsChange: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

struct UsageChart: View {
    enum Scale {
        /// From zero up to the peak, but never less than `atLeast`: CPU at 2–5 % scaled to its own peak
        /// made noise look like spikes, and an idle Mac look busy.
        case fromZero(atLeast: Double)
        /// Around the values: memory sits at hundreds of MB and moves by a few, so from zero it was a
        /// flat block that said nothing. The span is at least a tenth of the value (and 64 MB), so
        /// noise isn't blown up into a mountain range.
        case zoomed
    }

    let title: String
    let samples: [UsageSample]
    let value: KeyPath<UsageSample, Double>
    let format: (Double) -> String
    var scale: Scale = .fromZero(atLeast: 1)
    /// The change over the window beside the figure: for memory, growing is what's worth knowing.
    var showsChange = false

    @State private var hovered: UsageSample?

    private var shown: UsageSample? { hovered ?? samples.last }

    var body: some View {
        let domain = domain

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let hovered {
                    Text(Self.ago(hovered.date))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else if let change {
                    Text(verbatim: UsageFormat.memoryChange(change))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                Text(verbatim: shown.map { format($0[keyPath: value]) } ?? "–")
                    .font(.system(.callout, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }

            Chart {
                ForEach(samples) { sample in
                    AreaMark(x: .value("Time", sample.date),
                             yStart: .value(title, domain.lowerBound),
                             yEnd: .value(title, sample[keyPath: value]))
                        .foregroundStyle(Color.accentColor.opacity(0.18))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", sample.date), y: .value(title, sample[keyPath: value]))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                if let hovered {
                    RuleMark(x: .value("Time", hovered.date))
                        .foregroundStyle(.tertiary)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", hovered.date), y: .value(title, hovered[keyPath: value]))
                        .foregroundStyle(Color.accentColor)
                        .symbolSize(40)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: domain)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case let .active(location):
                                guard let plot = proxy.plotFrame else { return }
                                let x = location.x - geo[plot].origin.x
                                if let date: Date = proxy.value(atX: x) {
                                    hovered = samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                                }
                            case .ended:
                                hovered = nil
                            }
                        }
                }
            }
            .frame(height: 38)
            // One element saying the figure, not one per point: Charts makes every mark an accessibility
            // element, and with a sample added every scan, SwiftUI rebuilt them all each time, a good
            // part of the hitch every few seconds while the Servers tab was open.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(shown.map { format($0[keyPath: value]) } ?? "")
        }
        .padding(8)
        .panelBackground(.quinary)
    }

    private var values: [Double] { samples.map { $0[keyPath: value] } }

    private var domain: ClosedRange<Double> {
        let lo = values.min() ?? 0, hi = values.max() ?? 0
        switch scale {
        case let .fromZero(atLeast):
            // Headroom above the peak so the line never touches the top edge.
            return 0...max(hi * 1.2, atLeast)
        case .zoomed:
            let span = max(hi - lo, hi * 0.1, 64)
            let middle = (lo + hi) / 2
            let lower = max(0, middle - span * 0.65)
            return lower...(lower + span * 1.3)
        }
    }

    /// Up or down over the window, once there's a minute of it and the change is worth a word.
    private var change: Double? {
        guard showsChange, let first = samples.first, let last = samples.last,
              last.date.timeIntervalSince(first.date) >= 60 else { return nil }
        let change = last[keyPath: value] - first[keyPath: value]
        return abs(change) >= 5 ? change : nil
    }

    /// How long ago a pointed-at sample was: the clock time it showed had to be worked out against
    /// the time now to mean anything.
    private static func ago(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 10 { return "now" }
        if seconds < 60 { return "\(String(seconds / 5 * 5)) s ago" }
        let minutes = seconds / 60, rest = seconds % 60 / 10 * 10
        return rest == 0 ? "\(String(minutes)) min ago" : "\(String(minutes)) min \(String(rest)) s ago"
    }
}

