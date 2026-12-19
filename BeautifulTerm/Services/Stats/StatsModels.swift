import Foundation

/// Raw cumulative CPU counters from one `/proc/stat` line.
struct CPUTimes: Equatable, Sendable {
    var user: UInt64 = 0, nice: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0
    var iowait: UInt64 = 0, irq: UInt64 = 0, softirq: UInt64 = 0, steal: UInt64 = 0

    var idleAll: UInt64 { idle + iowait }
    var total: UInt64 { user + nice + system + idle + iowait + irq + softirq + steal }

    /// Busy fraction (0…1) between two samples.
    static func usage(from a: CPUTimes, to b: CPUTimes) -> Double {
        let dt = Double(b.total &- a.total)
        guard dt > 0, b.total >= a.total else { return 0 }
        let di = Double(b.idleAll &- a.idleAll)
        return min(1, max(0, 1 - di / dt))
    }
}

struct MemoryInfo: Equatable, Sendable {
    var totalKB: UInt64 = 0
    var availableKB: UInt64 = 0
    var buffersKB: UInt64 = 0
    var cachedKB: UInt64 = 0
    var swapTotalKB: UInt64 = 0
    var swapFreeKB: UInt64 = 0

    var usedKB: UInt64 { totalKB > availableKB ? totalKB - availableKB : 0 }
    var usedFraction: Double { totalKB > 0 ? Double(usedKB) / Double(totalKB) : 0 }
    var swapUsedKB: UInt64 { swapTotalKB > swapFreeKB ? swapTotalKB - swapFreeKB : 0 }
    var swapFraction: Double { swapTotalKB > 0 ? Double(swapUsedKB) / Double(swapTotalKB) : 0 }
}

struct NetCounters: Equatable, Sendable {
    var rxBytes: UInt64 = 0
    var txBytes: UInt64 = 0
}

struct DiskUsage: Equatable, Sendable, Identifiable {
    var filesystem: String
    var type: String
    var totalKB: UInt64
    var usedKB: UInt64
    var availableKB: UInt64
    var mount: String

    var id: String { mount }
    var fraction: Double { totalKB > 0 ? Double(usedKB) / Double(totalKB) : 0 }
}

struct RemoteProcess: Equatable, Sendable, Identifiable {
    var pid: Int
    var user: String
    var cpu: Double
    var mem: Double
    var rssKB: UInt64
    var command: String

    var id: Int { pid }
}

struct ServiceUnit: Equatable, Sendable, Identifiable {
    var name: String
    var load: String
    var active: String
    var sub: String
    var description: String

    var id: String { name }
    var shortName: String { name.hasSuffix(".service") ? String(name.dropLast(8)) : name }
    var isRunning: Bool { active == "active" && sub == "running" }
    var isFailed: Bool { active == "failed" }
}

struct Container: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var image: String
    var state: String
    var status: String
    var ports: String

    var isRunning: Bool { state.lowercased() == "running" }
}

/// One parsed run of the stats script.
struct StatsSnapshot: Sendable, Equatable {
    var isLinux = false
    var kernel = ""
    var hostname = ""
    var osName = ""
    var uptimeSeconds: Double = 0
    var load: (Double, Double, Double) = (0, 0, 0)
    var cpuTotal: CPUTimes?
    var cpuCores: [CPUTimes] = []
    var memory = MemoryInfo()
    var net = NetCounters()
    var disks: [DiskUsage] = []
    var processes: [RemoteProcess] = []

    static func == (a: StatsSnapshot, b: StatsSnapshot) -> Bool {
        a.isLinux == b.isLinux && a.kernel == b.kernel && a.hostname == b.hostname && a.osName == b.osName
            && a.uptimeSeconds == b.uptimeSeconds && a.load == b.load && a.cpuTotal == b.cpuTotal
            && a.cpuCores == b.cpuCores && a.memory == b.memory && a.net == b.net && a.disks == b.disks
            && a.processes == b.processes
    }
}

/// A sample point for sparklines.
struct MetricSample: Identifiable, Sendable, Equatable {
    var time: Date
    var value: Double
    var id: Date { time }
}
