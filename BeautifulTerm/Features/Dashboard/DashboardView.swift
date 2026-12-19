import SwiftUI

struct DashboardView: View {
    @Environment(AppState.self) private var app
    let session: TerminalSession
    let compact: Bool

    @State private var tab: Tab = .processes

    enum Tab: String, CaseIterable, Identifiable {
        case processes = "Processes", services = "Services", containers = "Containers", disks = "Disks"
        var id: String { rawValue }
    }

    private var stats: StatsCollector { session.stats }

    var body: some View {
        Group {
            if let snap = stats.snapshot {
                if compact { inspector(snap) } else { dashboard(snap) }
            } else {
                placeholder
            }
        }
        .background(AppBackground())
    }

    // MARK: Placeholder

    private var placeholder: some View {
        VStack(spacing: 10) {
            if session.state.isConnected {
                ProgressView().controlSize(.small)
                Text("Collecting stats…").font(.callout).foregroundStyle(.secondary)
            } else {
                Image(systemName: "gauge.with.dots.needle.0percent")
                    .font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
                Text("Stats appear once connected").font(.callout).foregroundStyle(.secondary)
            }
            if let err = stats.lastError {
                Text(err).font(.caption).foregroundStyle(Theme.danger).multilineTextAlignment(.center).padding(.horizontal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func subtitle(_ snap: StatsSnapshot) -> String {
        var parts: [String] = []
        if !snap.osName.isEmpty { parts.append(snap.osName) }
        if !compact && snap.isLinux {
            parts.append("\(max(snap.cpuCores.count, 1)) cores")
            parts.append(Fmt.kb(snap.memory.totalKB))
        }
        if snap.uptimeSeconds > 0 { parts.append("up \(Fmt.uptime(snap.uptimeSeconds))") }
        return parts.joined(separator: " · ")
    }

    private var liveBadge: some View {
        HStack(spacing: 5) {
            if !stats.isRunning {
                Text("Offline").font(.caption).foregroundStyle(.secondary)
            } else {
                LivePulse(color: stats.lastError == nil ? Theme.success : Theme.warning)
                Text(stats.lastError == nil ? "Live" : "Stale")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .help(stats.lastError ?? "Updated every \(Int(stats.interval))s over the SSH connection")
    }

    // MARK: Inspector

    private func inspector(_ snap: StatsSnapshot) -> some View {
        let m = snap.memory
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    HostIcon(color: session.host.color, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snap.hostname.isEmpty ? session.host.name : snap.hostname)
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(subtitle(snap)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    liveBadge
                }
                .padding(14)

                if snap.isLinux {
                    InspectorSection("CPU", value: stats.cpuHistory.isEmpty ? "—" : Fmt.percent(stats.cpuUsage)) {
                        Sparkline(samples: stats.cpuHistory, color: Theme.cpu, maxValue: 1).frame(height: 40)
                        if !stats.coreUsage.isEmpty { CoreGrid(values: stats.coreUsage) }
                        Text("load \(String(format: "%.2f  %.2f  %.2f", snap.load.0, snap.load.1, snap.load.2))")
                            .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    InspectorSection("Memory", value: Fmt.percent(m.usedFraction)) {
                        Sparkline(samples: stats.memHistory, color: Theme.memory, maxValue: 1).frame(height: 32)
                        LabeledBar(label: "used", detail: "\(Fmt.kb(m.usedKB)) of \(Fmt.kb(m.totalKB))", fraction: m.usedFraction, color: Theme.memory)
                        if m.swapTotalKB > 0 {
                            LabeledBar(label: "swap", detail: "\(Fmt.kb(m.swapUsedKB)) of \(Fmt.kb(m.swapTotalKB))", fraction: m.swapFraction, color: Theme.memory.opacity(0.6))
                        }
                    }
                    InspectorSection("Network", value: nil) {
                        HStack(spacing: 14) {
                            RateLabel(arrow: "arrow.down", value: stats.rxRate, color: Theme.netDown)
                            RateLabel(arrow: "arrow.up", value: stats.txRate, color: Theme.netUp)
                        }
                        DualSparkline(a: stats.rxHistory, b: stats.txHistory, colorA: Theme.netDown, colorB: Theme.netUp).frame(height: 32)
                    }
                } else {
                    InspectorSection("Load average", value: loadText(snap)) {
                        Sparkline(samples: stats.loadHistory, color: Theme.cpu).frame(height: 40)
                    }
                }
                InspectorSection("Disks", value: nil) {
                    ForEach(snap.disks.prefix(4)) { d in DiskRow(disk: d, compact: true) }
                }
                if !snap.processes.isEmpty {
                    InspectorSection("Top Processes", value: nil) {
                        VStack(spacing: 5) {
                            ForEach(snap.processes.prefix(6)) { p in
                                HStack {
                                    Text(p.command).font(.system(size: 11.5, design: .monospaced)).lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f%%", p.cpu)).font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(p.cpu > 50 ? Theme.danger : .secondary)
                                }
                            }
                        }
                    }
                }
                if stats.hasSystemd {
                    let failed = stats.services.filter(\.isFailed)
                    InspectorSection("Services", value: nil) {
                        HStack(spacing: 6) {
                            StatePill(text: "\(stats.services.filter(\.isRunning).count) running", color: Theme.success)
                            if !failed.isEmpty { StatePill(text: "\(failed.count) failed", color: Theme.danger) }
                        }
                    }
                }
                Button {
                    app.modes[session.id] = .dashboard
                } label: {
                    Text("Open Dashboard").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .padding(14)
            }
        }
    }

    // MARK: Full dashboard

    private func dashboard(_ snap: StatsSnapshot) -> some View {
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    HostIcon(color: session.host.color, size: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(snap.hostname.isEmpty ? session.host.name : snap.hostname)
                            .font(.system(size: 18, weight: .semibold))
                        Text(subtitle(snap)).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let disk = snap.disks.first(where: { $0.mount == "/" }) ?? snap.disks.first {
                        Button { tab = .disks } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Disk  " + Fmt.percent(disk.fraction) + "  ·  " + Fmt.kb(disk.availableKB) + " free")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                UsageBar(fraction: disk.fraction, color: disk.fraction >= 0.85 ? Theme.danger : Theme.disk, height: 3)
                            }.fixedSize(horizontal: true, vertical: false)
                        }.buttonStyle(.plain).help("Show disks · " + disk.mount)
                    }
                    liveBadge
                }

                if snap.isLinux {
                    ActivityOverview(stats: stats, snapshot: snap)
                } else {
                    Text("Load average  ·  " + loadText(snap))
                        .font(.headline.monospacedDigit())
                    Sparkline(samples: stats.loadHistory, color: Theme.cpu).frame(height: 90)
                }

                if snap.isLinux {
                    HStack(spacing: 22) {
                        ForEach(Tab.allCases) { item in
                            Button { tab = item } label: {
                                Text(label(for: item, snap))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(tab == item ? Color.primary : .secondary)
                                    .padding(.vertical, 9)
                                    .overlay(alignment: .bottom) {
                                        if tab == item { Capsule().fill(Theme.accent).frame(height: 2) }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(tab == item ? .isSelected : [])
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .bottom) { Divider() }
                } else {
                    SectionLabel("Disks")
                }

                Group {
                    switch snap.isLinux ? tab : .disks {
                    case .processes: ProcessTable(session: session)
                    case .services: ServicesList(session: session)
                    case .containers: ContainersList(session: session)
                    case .disks:
                        VStack(spacing: 12) {
                            ForEach(snap.disks) { d in DiskRow(disk: d, compact: false) }
                        }
                        .padding(.vertical, 6)
                    }
                }
                .frame(minHeight: 340, alignment: .top)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
        }
    }

    private func label(for tab: Tab, _ snap: StatsSnapshot) -> String {
        switch tab {
        case .processes: "Processes"
        case .services: stats.hasSystemd ? "Services \(stats.services.filter(\.isRunning).count)" : "Services"
        case .containers: stats.hasDocker ? "Containers \(stats.containers.count)" : "Containers"
        case .disks: "Disks \(snap.disks.count)"
        }
    }
}

/// A section of the inspector: title and headline value, then its content.
private struct InspectorSection<Content: View>: View {
    let title: String
    let value: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String, value: String?, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.value = value
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.bottom, 4)
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let value {
                    Text(value)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(.snappy, value: value)
                }
            }
            content()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }
}

private func loadText(_ snapshot: StatsSnapshot) -> String {
    let load = snapshot.load
    return String(format: "%.2f   %.2f   %.2f", load.0, load.1, load.2)
}

enum HistoryWindow: Int, CaseIterable {
    case minute = 60, fiveMinutes = 300, all = 0

    var label: String {
        switch self {
        case .minute: "1m"
        case .fiveMinutes: "5m"
        case .all: "All"
        }
    }

    func slice(_ history: [MetricSample]) -> [MetricSample] {
        guard self != .all, let end = history.last?.time else { return history }
        let cutoff = end.addingTimeInterval(-Double(rawValue))
        return Array(history.drop(while: { $0.time < cutoff }))
    }
}

private struct ActivityOverview: View {
    let stats: StatsCollector
    let snapshot: StatsSnapshot
    private enum Metric: String, CaseIterable {
        case cpu = "CPU", memory = "Memory", network = "Network", load = "Load"
        var color: Color {
            switch self {
            case .cpu: Theme.cpu
            case .memory: Theme.memory
            case .network: Theme.netDown
            case .load: .indigo
            }
        }
        var symbol: String {
            switch self {
            case .cpu: "cpu"
            case .memory: "memorychip"
            case .network: "arrow.up.arrow.down"
            case .load: "waveform.path.ecg"
            }
        }
    }

    @State private var metric: Metric = .cpu
    @AppStorage("stats.historyWindow") private var window = HistoryWindow.all

    private func history(_ item: Metric) -> [MetricSample] {
        switch item {
        case .cpu: window.slice(stats.cpuHistory)
        case .memory: window.slice(stats.memHistory)
        case .network: window.slice(stats.rxHistory)
        case .load: window.slice(stats.loadHistory)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 20) {
                ForEach(Metric.allCases, id: \.self) { item in
                    reading(item, history(item))
                }
            }
            HStack(spacing: 10) {
                detail
                Spacer(minLength: 4)
                ForEach(HistoryWindow.allCases, id: \.self) { range in
                    Button { window = range } label: {
                        Text(range.label).font(.callout.weight(.medium))
                            .foregroundStyle(window == range ? Color.accentColor : .secondary)
                            .padding(.vertical, 4).padding(.horizontal, 6)
                            .background(window == range ? Color.accentColor.opacity(0.1) : .clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(range == .all ? "All available samples" : "Last " + range.label)
                    .accessibilityAddTraits(window == range ? .isSelected : [])
                }
            }
            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            HistoryPlot(samples: history(metric), uploads: metric == .network ? window.slice(stats.txHistory) : [],
                        color: metric.color, percent: metric == .cpu || metric == .memory,
                        network: metric == .network)
                .id(metric)
        }
    }

    @ViewBuilder private var detail: some View {
        switch metric {
        case .cpu:
            Text("\(snapshot.cpuCores.count) cores")
            if !stats.coreUsage.isEmpty { CoreGrid(values: stats.coreUsage).frame(maxWidth: 180) }
            if let busiest = stats.coreUsage.enumerated().max(by: { $0.element < $1.element }) {
                Text("Busiest  ·  Core \(busiest.offset)   \(Fmt.percent(busiest.element))")
            }
        case .memory:
            let m = snapshot.memory
            Text("\(Fmt.kb(m.usedKB)) of \(Fmt.kb(m.totalKB))")
            if m.swapTotalKB > 0 { Text("Swap  " + Fmt.percent(m.swapFraction)) }
        case .network:
            if stats.rxHistory.isEmpty {
                Text("Measuring transfer rates…")
            } else {
                RateLabel(arrow: "arrow.down", value: stats.rxRate, color: Theme.netDown)
                RateLabel(arrow: "arrow.up", value: stats.txRate, color: Theme.netUp)
            }
        case .load:
            Text("1 / 5 / 15 min   " + loadText(snapshot))
        }
    }

    private func reading(_ item: Metric, _ series: [MetricSample]) -> some View {
        let selected = metric == item
        return Button { metric = item } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label(item.rawValue, systemImage: item.symbol)
                        .font(.callout.weight(.medium)).foregroundStyle(selected ? item.color : .secondary)
                        .fixedSize()
                    Spacer(minLength: 0)
                    MiniTrend(samples: series, color: item.color)
                        .frame(maxWidth: 78).frame(height: 18)
                        .accessibilityHidden(true)
                }
                Text(series.last.map { format($0.value, item) } ?? "—")
                    .font(.system(size: 22, weight: .medium).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) {
                Capsule().fill(selected ? item.color : Theme.hairline.opacity(0.5)).frame(height: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item == .network ? "Download rate · Show both directions" : "Show " + item.rawValue + " history")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func format(_ value: Double, _ item: Metric) -> String {
        switch item {
        case .cpu, .memory: Fmt.percent(value)
        case .network: "↓ " + Fmt.rate(value)
        case .load: String(format: "%.2f", value)
        }
    }
}

private struct LabeledBar: View {
    let label: String
    let detail: String
    let fraction: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(detail).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
            UsageBar(fraction: fraction, color: color, height: 4)
        }
    }
}

private struct RateLabel: View {
    let arrow: String
    let value: Double
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: arrow).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
            Text(Fmt.rate(value)).font(.system(size: 12, weight: .medium).monospacedDigit())
        }
    }
}

/// Per-core heat strip.
private struct CoreGrid: View {
    let values: [Double]
    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: min(max(values.count, 1), 16))
        LazyVGrid(columns: columns, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Theme.cpu.opacity(0.12 + 0.88 * v))
                    .frame(height: 7)
                    .help("Core \(i): \(Fmt.percent(v))")
            }
        }
        .animation(.easeOut(duration: 0.4), value: values)
    }
}

struct DiskRow: View {
    let disk: DiskUsage
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(disk.mount).font(.system(size: compact ? 11.5 : 12.5, design: .monospaced)).lineLimit(1)
                if !compact, !disk.type.isEmpty {
                    Text(disk.type).font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                Text("\(Fmt.kb(disk.usedKB)) of \(Fmt.kb(disk.totalKB))")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                Text(Fmt.percent(disk.fraction)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.levelColor(disk.fraction))
                    .frame(width: 36, alignment: .trailing)
            }
            UsageBar(fraction: disk.fraction, height: compact ? 4 : 5)
        }
    }
}
