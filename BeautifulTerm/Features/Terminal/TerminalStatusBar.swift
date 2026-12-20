import SwiftUI

/// One-line status bar under the terminal: who and where on the left, the last
/// command's result and live server metrics on the right.
struct TerminalStatusBar: View {
    @Environment(AppState.self) private var app
    @AppStorage("stats.showLocal") private var showLocal = true
    let session: TerminalSession
    let theme: TerminalTheme

    var body: some View {
        HStack(spacing: 14) {
            identity
            if let path = path {
                Segment(symbol: "folder", text: path)
                    .truncationMode(.head)
                    .layoutPriority(-1)
                    .onTapGesture { copy(path) }
                    .help("Current folder. Click to copy.")
            }
            if let branch = session.branch { Segment(symbol: "arrow.triangle.branch", text: branch).lineLimit(1) }
            if let fg = session.foregroundProcess {
                Segment(symbol: "play.fill", text: fg)
            }
            Spacer(minLength: 8)
            if let start = session.commandStartedAt, session.integrationActive && session.state.isConnected {
                RunningCommand(start: start)
            } else if let last = session.lastCommand {
                LastCommandView(result: last)
            }
            if session.isLocal && showLocal {
                MacVitals()
            }
            if !session.isLocal, session.state.isConnected, let snap = session.stats.snapshot {
                Group {
                    if session.stats.lastError != nil {
                        Label("Stale", systemImage: "clock").foregroundStyle(Theme.warning)
                    } else if snap.isLinux {
                        ViewThatFits(in: .horizontal) {
                            metrics(snap, detail: 2)
                            metrics(snap, detail: 1)
                            metrics(snap, detail: 0)
                        }
                    } else {
                        Text("load " + String(format: "%.2f", snap.load.0))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { app.showInspector.toggle() }
                .help(session.stats.lastError ?? "Live server stats. Click to show or hide the inspector (⌘I).")
            }
            if session.gridCols > 0 {
                Text("\(session.gridCols)×\(session.gridRows)")
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(theme.swiftUIChrome)
        .environment(\.colorScheme, theme.colorScheme)
    }

    private var path: String? {
        if session.isLocal { return session.locationDescription }
        return session.cwd
    }

    @ViewBuilder
    private var identity: some View {
        if session.isLocal {
            HStack(spacing: 6) {
                Image(systemName: "terminal").font(.system(size: 10, weight: .medium))
                Text(session.shellName ?? "shell")
            }
            .fixedSize()
        } else {
            HStack(spacing: 6) {
                StatusDot(state: session.state, color: session.host.color, size: 6)
                Text("\(session.host.username)@\(session.host.hostname)")
                    .foregroundStyle(.primary.opacity(0.85))
            }
            .fixedSize()
            .help(session.integrationActive ? "Shell integration active" : session.host.address)
        }
    }

    /// detail 2: everything; 1: no network; 0: CPU and memory only.
    private func metrics(_ snap: StatsSnapshot, detail: Int) -> some View {
        let stats = session.stats
        let disk = snap.disks.first { $0.mount == "/" } ?? snap.disks.first
        return HStack(spacing: 12) {
            if !stats.cpuHistory.isEmpty { Meter(label: "cpu", fraction: stats.cpuUsage) }
            Meter(label: "mem", fraction: snap.memory.usedFraction)
            if detail >= 1, let disk { Meter(label: "disk", fraction: disk.fraction) }
            if detail >= 1 {
                Text("load \(String(format: "%.2f", snap.load.0))").monospacedDigit()
            }
            if detail >= 2, !stats.rxHistory.isEmpty {
                Text("↓\(Fmt.rate(stats.rxRate)) ↑\(Fmt.rate(stats.txRate))").monospacedDigit()
            }
        }
        .fixedSize()
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        app.show(Toast(style: .success, title: "Copied path", detail: s))
    }
}

private struct Segment: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.tertiary)
            Text(text)
        }
    }
}

private struct Meter: View {
    let label: String
    let fraction: Double

    var body: some View {
        HStack(spacing: 4) {
            Text(label.uppercased()).font(.system(size: 10, weight: .medium))
            Text(Fmt.percent(fraction))
                .monospacedDigit()
                .foregroundStyle(fraction >= 0.85 ? Theme.warning : Color.primary.opacity(0.8))
        }
    }
}

private struct LastCommandView: View {
    let result: TerminalSession.CommandResult

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: result.succeeded ? "checkmark" : "xmark")
                .font(.system(size: 8.5, weight: .bold))
            Text(result.succeeded ? "ok" : "exit \(result.exitCode)")
            Text(Fmt.duration(result.duration)).foregroundStyle(.secondary)
        }
        .foregroundStyle(result.succeeded ? Theme.success : Theme.danger)
        .fixedSize()
        .help("Last command \(result.succeeded ? "succeeded" : "failed with exit code \(result.exitCode)") in \(Fmt.duration(result.duration))")
    }
}

/// Sample only while a local status bar is on screen.
private struct MacVitals: View {
    @State private var cpu: Double?
    @State private var memory: Double?

    var body: some View {
        HStack(spacing: 12) {
            if let cpu { reading("cpu", "CPU", cpu) }
            if let memory { reading("memorychip", "Memory", memory) }
        }
        .help("This Mac · CPU usage and estimated RAM in use (anonymous, wired and compressed pages)")
        .task {
            var previous: CPUTimes?
            while !Task.isCancelled {
                let current = MacSample.cpu()
                if let previous, let current {
                    cpu = CPUTimes.usage(from: previous, to: current)
                } else {
                    cpu = nil
                }
                previous = current
                memory = MacSample.memory()
                try? await Task.sleep(for: .seconds(3), tolerance: .milliseconds(500))
            }
        }
    }

    private func reading(_ icon: String, _ label: String, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(Fmt.percent(value)).monospacedDigit()
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mac " + label)
        .accessibilityValue(Fmt.percent(value))
    }
}

enum MacSample {
    private static let host = mach_host_self()

    static func cpu() -> CPUTimes? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return CPUTimes(user: UInt64(ticks.0), nice: UInt64(ticks.3),
                        system: UInt64(ticks.1), idle: UInt64(ticks.2))
    }

    static func memory() -> Double? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = Double(info.internal_page_count) + Double(info.wire_count) + Double(info.compressor_page_count)
        return min(1, pages * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory))
    }
}
