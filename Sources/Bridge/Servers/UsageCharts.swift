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
/// or memory that keeps growing (a leak, or a watcher piling up). Only these get color in the
/// breakdown; a process that's merely big stays blue.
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

/// Small header with CPU and memory sparklines for the last few minutes.
struct UsageHeader: View {
    let samples: [UsageSample]
    let processes: [ListeningProcess]
    let strain: [String: UsageStrain]
    let showGraphs: Bool
    let showBreakdown: Bool
    /// A process clicked in the breakdown, by id: people click the name of what's using too much
    /// expecting to get to it, so its row opens.
    var onSelect: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showGraphs {
                HStack(spacing: 12) {
                    UsageChart(title: "CPU", samples: samples, value: \.cpu, format: UsageFormat.cpu,
                               scale: .fromZero(atLeast: 25))
                    UsageChart(title: "Memory", samples: samples, value: \.memory, format: UsageFormat.memory,
                               scale: .zoomed, showsChange: true)
                }
            }
            if showBreakdown {
                UsageBreakdown(processes: processes, strain: strain, onSelect: onSelect)
            }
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

struct UsageConsumer: Identifiable {
    enum Mark {
        case framework(Framework)
        case agent(any CodingAgent)
        case none
    }

    let id: String
    /// What it is at a glance: the framework, database or runtime, the coding agent, or a terminal.
    var mark: Mark = .none
    /// What's running: the server's project, or for a tool (Claude Code, a language server) its name.
    var name: String
    /// Where it's running, for a tool: the folder it was started in. In grey beside the name.
    var place: String? = nil
    /// Told apart from a process with the same name and place: a port that means something, or how
    /// long it has run.
    var detail: String? = nil
    let memory: Double
    let cpu: Double
    var strain: UsageStrain = []
    var isOther = false
}

/// Which processes use the most right now, as a list ranked by memory with a bar for each and both
/// figures in words. A donut was used first: its shares in percent hid how much each one actually
/// used, angles are harder to compare than lengths, and it needed a Memory/CPU switch and a legend
/// to look things up in. Ranked by memory, as CPU jumps from scan to scan and would reshuffle the
/// lines every few seconds.
struct UsageBreakdown: View {
    let processes: [ListeningProcess]
    let strain: [String: UsageStrain]
    var onSelect: (String) -> Void = { _ in }

    private static let shown = 5

    private var consumers: [UsageConsumer] {
        let ranked = processes
            .filter { ($0.memory ?? 0) > 0 || ($0.cpu ?? 0) > 0 }
            .sorted { ($0.memory ?? 0) > ($1.memory ?? 0) }
        // A process that needs looking at is always listed, not lumped into Other.
        let top = ranked.enumerated()
            .filter { $0.offset < Self.shown || !(strain[$0.element.id] ?? []).isEmpty }
            .map(\.element)
        let topIds = Set(top.map(\.id))
        var result = Self.named(top).map { consumer in
            var consumer = consumer
            consumer.strain = strain[consumer.id] ?? []
            return consumer
        }
        let rest = ranked.filter { !topIds.contains($0.id) }
        if !rest.isEmpty {
            result.append(UsageConsumer(
                id: "other", name: "Other", detail: String(rest.count),
                memory: rest.compactMap(\.memory).reduce(0, +), cpu: rest.compactMap(\.cpu).reduce(0, +),
                isOther: true))
        }
        return result
    }

    /// A tool running in a project (Claude Code in a repository, a language server) was titled after
    /// the project, so three Claude Code sessions in Bridge's folder read "bridge", "bridge", "bridge".
    /// They're named for what runs, with its logo and the folder beside it: a coding agent by its own
    /// name and logo, a server by its project and framework's logo, an app on a runtime (Node, Python)
    /// by its project and the runtime's logo. Those still alike get a port when it's one somebody
    /// picked (below the range the system hands out at random), or else how long each has run.
    @MainActor private static func named(_ processes: [ListeningProcess]) -> [UsageConsumer] {
        let named = processes.map { process -> UsageConsumer in
            var consumer = UsageConsumer(id: process.id, name: process.title,
                                         memory: process.memory ?? 0, cpu: process.cpu ?? 0)
            if let agent = agent(running: process) {
                consumer.mark = .agent(agent)
                consumer.name = agent.name
                consumer.place = process.title == process.name ? nil : process.title
            } else if let framework = process.framework {
                consumer.mark = .framework(framework)
            } else {
                consumer.name = process.name
                consumer.place = process.title == process.name ? nil : process.title
            }
            return consumer
        }
        let counts = Dictionary(named.map { ("\($0.name)/\($0.place ?? "")", 1) }, uniquingKeysWith: +)
        return zip(processes, named).map { process, consumer in
            guard counts["\(consumer.name)/\(consumer.place ?? "")", default: 0] > 1 else { return consumer }
            var consumer = consumer
            if let port = process.ports.min(), port < 49152 {
                consumer.detail = ":\(String(port))"
            } else {
                consumer.detail = process.uptimeText
            }
            return consumer
        }
    }

    /// The coding agent a process is, by its command: the binary itself (Claude Code, Codex) or the
    /// script a runtime runs (Gemini CLI and Copilot CLI are Node scripts, so the process is "node").
    private static func agent(running process: ListeningProcess) -> (any CodingAgent)? {
        let words = process.command.split(separator: " ").prefix(2)
            .map { String($0.split(separator: "/").last ?? $0) }
        let names = Set([process.name, URL(fileURLWithPath: process.executable).lastPathComponent] + words)
        return CodingAgents.all.first { names.contains($0.commandName) }
    }

    var body: some View {
        let consumers = consumers
        let largest = consumers.filter { !$0.isOther }.map(\.memory).max() ?? 0

        // No heading or column names: the figures carry their units, and the sparklines above
        // already say Memory and CPU. Spelled out, the block read like a form.
        VStack(alignment: .leading, spacing: 2) {
            if consumers.isEmpty {
                // Padding rather than `minHeight`: a minimum height in the content becomes the panel's minimum.
                Text("No data yet")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                ForEach(consumers) { consumer in
                    ConsumerLine(
                        consumer: consumer,
                        fraction: largest > 0 ? min(consumer.memory / largest, 1) : 0,
                        onSelect: consumer.isOther ? nil : { onSelect(consumer.id) })
                }
            }
        }
        .padding(4)
        .panelBackground(.quinary)
    }
}

/// One process: its name and figures over a bar the full width of the line, so the line has room
/// to breathe and the bars line up. Name, bar and figures side by side in one caption-size line
/// looked thin and cramped. Under the pointer it lights up like a panel row, its bar comes up to
/// full strength and a chevron shows that a click opens the process's row. Orange only for strain:
/// the bar, and the figure that's straining.
private struct ConsumerLine: View {
    let consumer: UsageConsumer
    let fraction: Double
    /// Nil for "Other", which lumps several processes and so opens nothing.
    let onSelect: (() -> Void)?

    @State private var hovering = false

    private var isLit: Bool { hovering && onSelect != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if !consumer.isOther {
                    mark.padding(.trailing, 1)
                }
                Text(verbatim: consumer.name)
                    .foregroundStyle(consumer.isOther ? .secondary : .primary)
                    .layoutPriority(1)
                if let place = consumer.place {
                    Text(verbatim: place).foregroundStyle(.secondary)
                }
                if let detail = consumer.detail {
                    Text(verbatim: detail).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                Text(verbatim: "\(UsageFormat.cpu(consumer.cpu)) CPU")
                    .font(.caption)
                    .foregroundStyle(consumer.strain.contains(.cpu) ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary))
                Text(verbatim: UsageFormat.memory(consumer.memory))
                    .fontWeight(.medium)
                    .foregroundStyle(consumer.strain.contains(.memory) ? AnyShapeStyle(Color.orange)
                                     : consumer.isOther ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .fadesIn(isLit)
            }
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .monospacedDigit()

            UsageBar(fraction: fraction, style: barStyle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .panelHighlight(isLit, .quaternary)
        .onHover { hovering = $0 }
        .onTapGesture { onSelect?() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([consumer.name, consumer.place, consumer.detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(onSelect == nil ? [] : .isButton)
    }

    /// The same 14 pt logos as the Servers and Repos rows, in their brand colors.
    @ViewBuilder private var mark: some View {
        switch consumer.mark {
        case let .framework(framework):
            FrameworkLogo(framework: framework, size: 14)
        case let .agent(agent):
            Image(nsImage: agent.logo)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .foregroundStyle(agent.tint)
                .frame(width: 14, height: 14)
        case .none:
            FrameworkLogo(framework: nil, size: 14)
        }
    }

    /// A little muted at rest, full under the pointer; grey for Other.
    private var barStyle: AnyShapeStyle {
        if consumer.isOther { return AnyShapeStyle(.tertiary) }
        let color = consumer.strain.isEmpty ? Color.accentColor : Color.orange
        return AnyShapeStyle(color.opacity(isLit ? 1 : 0.75))
    }

    private var accessibilityValue: String {
        var parts = [UsageFormat.memory(consumer.memory), "CPU \(UsageFormat.cpu(consumer.cpu))"]
        if consumer.strain.contains(.memory) { parts.append("memory growing") }
        if consumer.strain.contains(.cpu) { parts.append("busy for a minute") }
        return parts.joined(separator: ", ")
    }
}

/// A thin bar on a faint track, its length relative to the largest consumer, in the sparklines'
/// accent color so the header reads as one figure.
private struct UsageBar: View {
    let fraction: Double
    let style: AnyShapeStyle

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(style)
                        .frame(width: max(geo.size.width * min(max(fraction, 0), 1), 4))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 4)
    }
}
