import Foundation

/// The shell script run on the remote host every poll. It prints `### section`
/// headers followed by raw command output; parsing happens locally so the remote
/// side needs nothing beyond POSIX sh + procfs.
enum StatsScript {
    static let main = #"""
    LC_ALL=C; export LC_ALL
    echo "### kernel"; uname -srm 2>/dev/null
    echo "### hostname"; hostname 2>/dev/null || uname -n
    if [ -r /proc/stat ]; then
      echo "### os"; ( . /etc/os-release 2>/dev/null && echo "$PRETTY_NAME" )
      echo "### uptime"; cat /proc/uptime
      echo "### loadavg"; cat /proc/loadavg
      echo "### stat"; grep '^cpu' /proc/stat
      echo "### meminfo"; cat /proc/meminfo
      echo "### net"; cat /proc/net/dev
      echo "### df"; df -PkT 2>/dev/null
      echo "### ps"; ps -eo pid=,user=,pcpu=,pmem=,rss=,comm= --sort=-pcpu 2>/dev/null | head -80
    else
      echo "### loadavg_bsd"; sysctl -n vm.loadavg 2>/dev/null
      echo "### df"; df -Pk 2>/dev/null
    fi
    echo "### end"
    """#

    static let services = "systemctl list-units --type=service --all --no-pager --plain --no-legend 2>/dev/null"
    static let containers = "command -v docker >/dev/null 2>&1 && docker ps -a --format '{{json .}}' 2>/dev/null"
}

enum StatsParser {
    /// Splits script output into `[section: body]`.
    static func sections(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        var current: String?
        var buffer: [Substring] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("### ") {
                if let current { result[current] = buffer.joined(separator: "\n") }
                current = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                buffer = []
            } else if current != nil {
                buffer.append(line)
            }
        }
        if let current { result[current] = buffer.joined(separator: "\n") }
        return result
    }

    static func parse(_ output: String) -> StatsSnapshot {
        let s = sections(output)
        var snap = StatsSnapshot()
        snap.kernel = s["kernel"]?.trimmed ?? ""
        snap.hostname = s["hostname"]?.trimmed ?? ""
        snap.isLinux = s["stat"] != nil
        snap.osName = s["os"]?.trimmed ?? ""
        if snap.osName.isEmpty { snap.osName = snap.kernel }
        if let up = s["uptime"] { snap.uptimeSeconds = parseUptime(up) }
        if let la = s["loadavg"] { snap.load = parseLoadAvg(la) }
        if let la = s["loadavg_bsd"] { snap.load = parseLoadAvg(la.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")) }
        if let st = s["stat"] {
            let (total, cores) = parseProcStat(st)
            snap.cpuTotal = total
            snap.cpuCores = cores
        }
        if let mi = s["meminfo"] { snap.memory = parseMeminfo(mi) }
        if let nd = s["net"] { snap.net = parseNetDev(nd) }
        if let df = s["df"] { snap.disks = parseDF(df) }
        if let ps = s["ps"] { snap.processes = parsePS(ps) }
        return snap
    }

    static func parseUptime(_ s: String) -> Double {
        Double(s.trimmed.split(separator: " ").first ?? "") ?? 0
    }

    static func parseLoadAvg(_ s: String) -> (Double, Double, Double) {
        let parts = s.trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).compactMap { Double($0) }
        guard parts.count >= 3 else { return (0, 0, 0) }
        return (parts[0], parts[1], parts[2])
    }

    static func parseProcStat(_ s: String) -> (CPUTimes?, [CPUTimes]) {
        var total: CPUTimes?
        var cores: [CPUTimes] = []
        for line in s.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let label = f.first, label.hasPrefix("cpu") else { continue }
            let n = f.dropFirst().map { UInt64($0) ?? 0 }
            guard n.count >= 4 else { continue }
            func at(_ i: Int) -> UInt64 { i < n.count ? n[i] : 0 }
            let t = CPUTimes(user: at(0), nice: at(1), system: at(2), idle: at(3),
                             iowait: at(4), irq: at(5), softirq: at(6), steal: at(7))
            if label == "cpu" { total = t } else { cores.append(t) }
        }
        return (total, cores)
    }

    static func parseMeminfo(_ s: String) -> MemoryInfo {
        var kv: [String: UInt64] = [:]
        for line in s.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            let value = line[line.index(after: colon)...].split(separator: " ").first.flatMap { UInt64($0) } ?? 0
            kv[key] = value
        }
        var m = MemoryInfo()
        m.totalKB = kv["MemTotal"] ?? 0
        m.buffersKB = kv["Buffers"] ?? 0
        m.cachedKB = kv["Cached"] ?? 0
        m.availableKB = kv["MemAvailable"] ?? ((kv["MemFree"] ?? 0) + m.buffersKB + m.cachedKB)
        m.swapTotalKB = kv["SwapTotal"] ?? 0
        m.swapFreeKB = kv["SwapFree"] ?? 0
        return m
    }

    /// Sums rx/tx bytes over all non-loopback interfaces.
    static func parseNetDev(_ s: String) -> NetCounters {
        var c = NetCounters()
        for line in s.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let iface = line[..<colon].trimmingCharacters(in: .whitespaces)
            if iface == "lo" || iface.isEmpty { continue }
            let f = line[line.index(after: colon)...].split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 9 else { continue }
            c.rxBytes &+= UInt64(f[0]) ?? 0
            c.txBytes &+= UInt64(f[8]) ?? 0
        }
        return c
    }

    static let ignoredFSTypes: Set<String> = ["tmpfs", "devtmpfs", "squashfs", "overlay", "proc", "sysfs",
                                               "cgroup", "cgroup2", "devfs", "autofs", "efivarfs", "nsfs", "ramfs"]

    /// Parses `df -PkT` (with type column) or `df -Pk` (without).
    static func parseDF(_ s: String) -> [DiskUsage] {
        var lines = s.split(separator: "\n").map(String.init)
        guard let header = lines.first else { return [] }
        let hasType = header.contains("Type")
        lines.removeFirst()
        var disks: [DiskUsage] = []
        var seen = Set<String>()
        for line in lines {
            let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            let minCount = hasType ? 7 : 6
            guard f.count >= minCount else { continue }
            let o = hasType ? 1 : 0
            let type = hasType ? f[1] : ""
            let mount = f[(5 + o)...].joined(separator: " ")
            guard let total = UInt64(f[1 + o]), total > 0,
                  let used = UInt64(f[2 + o]), let avail = UInt64(f[3 + o]) else { continue }
            if ignoredFSTypes.contains(type) { continue }
            if mount.hasPrefix("/snap/") || mount.hasPrefix("/boot/efi") || mount.hasPrefix("/System/Volumes/") && mount != "/System/Volumes/Data" { continue }
            if !seen.insert(f[0] + "|" + mount).inserted { continue }
            disks.append(DiskUsage(filesystem: f[0], type: type, totalKB: total, usedKB: used, availableKB: avail, mount: mount))
        }
        return disks
    }

    static func parsePS(_ s: String) -> [RemoteProcess] {
        s.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard f.count == 6, let pid = Int(f[0]) else { return nil }
            return RemoteProcess(pid: pid, user: String(f[1]), cpu: Double(f[2]) ?? 0, mem: Double(f[3]) ?? 0,
                                 rssKB: UInt64(f[4]) ?? 0, command: String(f[5]).trimmed)
        }
    }

    /// Parses `systemctl list-units --plain --no-legend` output.
    static func parseServices(_ s: String) -> [ServiceUnit] {
        s.split(separator: "\n").compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespaces)
            // Some systemd versions prefix failed units with a bullet even in --plain mode.
            if line.hasPrefix("●") || line.hasPrefix("*") { line = String(line.dropFirst()).trimmed }
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count >= 4, f[0].hasSuffix(".service") else { return nil }
            if f[1] == "not-found" { return nil }
            return ServiceUnit(name: String(f[0]), load: String(f[1]), active: String(f[2]), sub: String(f[3]),
                               description: f.count > 4 ? String(f[4]) : "")
        }
    }

    /// Parses `docker ps -a --format '{{json .}}'` (one JSON object per line).
    static func parseContainers(_ s: String) -> [Container] {
        s.split(separator: "\n").compactMap { line in
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            func str(_ k: String) -> String { (obj[k] as? String) ?? "" }
            let status = str("Status")
            var state = str("State")
            if state.isEmpty { state = status.hasPrefix("Up") ? "running" : "exited" }
            return Container(id: str("ID"), name: str("Names"), image: str("Image"), state: state,
                             status: status, ports: str("Ports"))
        }
    }
}

extension StringProtocol {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
