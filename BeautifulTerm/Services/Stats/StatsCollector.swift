import Foundation
import Observation

/// Polls a host for live stats over the session's SSH connection and keeps a
/// rolling history for sparklines. Fast metrics every `interval`; services and
/// containers every `slowInterval`.
@MainActor
@Observable
final class StatsCollector {
    // Latest values
    private(set) var snapshot: StatsSnapshot?
    private(set) var cpuUsage: Double = 0
    private(set) var coreUsage: [Double] = []
    private(set) var rxRate: Double = 0
    private(set) var txRate: Double = 0
    private(set) var services: [ServiceUnit] = []
    private(set) var containers: [Container] = []
    private(set) var hasSystemd = false
    private(set) var hasDocker = false
    private(set) var lastUpdated: Date?
    private(set) var lastError: String?
    private(set) var isRunning = false

    // History (≈5 minutes at 2s)
    private(set) var cpuHistory: [MetricSample] = []
    private(set) var memHistory: [MetricSample] = []
    private(set) var rxHistory: [MetricSample] = []
    private(set) var txHistory: [MetricSample] = []
    private(set) var loadHistory: [MetricSample] = []

    var interval: Double = 2
    var slowInterval: Double = 10
    let historyLimit = 150

    private var previous: (snapshot: StatsSnapshot, time: Date)?
    private var task: Task<Void, Never>?
    private var slowTask: Task<Void, Never>?
    private weak var connection: SSHConnection?

    func start(connection: SSHConnection) {
        stop()
        // A reconnect can land on a rebooted or different machine.
        snapshot = nil
        lastUpdated = nil
        cpuHistory = []
        memHistory = []
        rxHistory = []
        txHistory = []
        loadHistory = []
        services = []
        containers = []
        hasDocker = false
        hasSystemd = false
        self.connection = connection
        isRunning = true
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollFast()
                let wait = self?.interval ?? 2
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        slowTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollSlow()
                let wait = self?.slowInterval ?? 10
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    func stop() {
        task?.cancel(); task = nil
        slowTask?.cancel(); slowTask = nil
        connection = nil
        previous = nil
        isRunning = false
        lastError = nil
    }

    /// Forces an immediate refresh of services/containers (after an action).
    func refreshSlow() {
        Task { await pollSlow() }
    }

    private func pollFast() async {
        guard let connection else { return }
        do {
            let result = try await connection.execute(StatsScript.main, timeout: .seconds(10))
            guard !Task.isCancelled, self.connection === connection else { return }
            guard result.succeeded, result.stdout.contains("### end") else {
                lastError = "The server returned incomplete statistics."
                return
            }
            let snap = StatsParser.parse(result.stdout)
            ingest(snap, at: Date())
            lastError = nil
        } catch is CancellationError {
            // Stopped or disconnected: not a stats failure.
        } catch {
            guard !Task.isCancelled else { return }
            lastError = TerminalSession.describe(error)
        }
    }

    private func pollSlow() async {
        guard let connection, snapshot?.isLinux ?? true else { return }
        async let svc = try? connection.execute(StatsScript.services, timeout: .seconds(10))
        async let ctr = try? connection.execute(StatsScript.containers, timeout: .seconds(10))
        let (s, c) = await (svc, ctr)
        guard !Task.isCancelled, self.connection === connection else { return }
        if let s {
            let parsed = StatsParser.parseServices(s.stdout)
            hasSystemd = !parsed.isEmpty
            services = parsed.sorted { ($0.isFailed ? 0 : $0.isRunning ? 1 : 2, $0.name) < ($1.isFailed ? 0 : $1.isRunning ? 1 : 2, $1.name) }
        }
        if let c {
            hasDocker = c.succeeded
            containers = StatsParser.parseContainers(c.stdout).sorted { ($0.isRunning ? 0 : 1, $0.name) < ($1.isRunning ? 0 : 1, $1.name) }
        }
    }

    /// Visible for tests: folds a new snapshot into derived metrics and history.
    func ingest(_ snap: StatsSnapshot, at now: Date) {
        if let prev = previous {
            let dt = max(now.timeIntervalSince(prev.time), 0.001)
            if let a = prev.snapshot.cpuTotal, let b = snap.cpuTotal {
                cpuUsage = CPUTimes.usage(from: a, to: b)
            }
            if prev.snapshot.cpuCores.count == snap.cpuCores.count {
                coreUsage = zip(prev.snapshot.cpuCores, snap.cpuCores).map { CPUTimes.usage(from: $0, to: $1) }
            }
            let drx = snap.net.rxBytes >= prev.snapshot.net.rxBytes ? Double(snap.net.rxBytes - prev.snapshot.net.rxBytes) : 0
            let dtx = snap.net.txBytes >= prev.snapshot.net.txBytes ? Double(snap.net.txBytes - prev.snapshot.net.txBytes) : 0
            rxRate = drx / dt
            txRate = dtx / dt
            if snap.cpuTotal != nil { append(&cpuHistory, cpuUsage, now) }
            append(&rxHistory, rxRate, now)
            append(&txHistory, txRate, now)
        } else {
            cpuUsage = 0
            coreUsage = []
            rxRate = 0
            txRate = 0
        }
        append(&memHistory, snap.memory.usedFraction, now)
        append(&loadHistory, snap.load.0, now)
        snapshot = snap
        previous = (snap, now)
        lastUpdated = now
    }

    private func append(_ series: inout [MetricSample], _ value: Double, _ time: Date) {
        series.append(MetricSample(time: time, value: value))
        if series.count > historyLimit { series.removeFirst(series.count - historyLimit) }
    }
}
