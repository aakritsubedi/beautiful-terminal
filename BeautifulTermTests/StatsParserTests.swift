import Foundation
import Testing
@testable import BeautifulTerm

@Suite("Stats parser")
struct StatsParserTests {
    static let sample = """
    ### kernel
    Linux 6.8.0-45-generic x86_64
    ### hostname
    web-01
    ### os
    Ubuntu 24.04.1 LTS
    ### uptime
    356204.52 1393022.11
    ### loadavg
    0.42 0.35 0.30 2/412 98765
    ### stat
    cpu  10000 500 3000 80000 1000 0 200 0 0 0
    cpu0 5000 250 1500 40000 500 0 100 0 0 0
    cpu1 5000 250 1500 40000 500 0 100 0 0 0
    ### meminfo
    MemTotal:        4015820 kB
    MemFree:          226416 kB
    MemAvailable:    2507440 kB
    Buffers:          110112 kB
    Cached:          2032384 kB
    SwapTotal:       2097148 kB
    SwapFree:        2000000 kB
    ### net
    Inter-|   Receive                                                |  Transmit
     face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
        lo:  123456    1000    0    0    0     0          0         0   123456    1000    0    0    0     0       0          0
      eth0: 98765432   65432    0    0    0     0          0         0 12345678   54321    0    0    0     0       0          0
    docker0:    1000      10    0    0    0     0          0         0     2000      20    0    0    0     0       0          0
    ### df
    Filesystem     Type     1024-blocks     Used Available Capacity Mounted on
    /dev/sda1      ext4        81253764 24543212  56693768      31% /
    tmpfs          tmpfs        2007908        0   2007908       0% /dev/shm
    /dev/sda15     vfat          106858     6186    100672       6% /boot/efi
    /dev/sdb1      xfs        209612800 10485760 199127040       5% /mnt/data volume
    overlay        overlay     81253764 24543212  56693768      31% /var/lib/docker/overlay2/abc/merged
    ### ps
        1 root      0.0  0.3 12345 systemd
      812 www-data 12.5  4.1 165432 nginx: worker process
     1024 postgres  3.2 10.0 401234 postgres
    ### end
    """

    @Test func fullSnapshot() {
        let s = StatsParser.parse(Self.sample)
        #expect(s.isLinux)
        #expect(s.hostname == "web-01")
        #expect(s.osName == "Ubuntu 24.04.1 LTS")
        #expect(s.kernel.hasPrefix("Linux 6.8"))
        #expect(s.uptimeSeconds == 356204.52)
        #expect(s.load == (0.42, 0.35, 0.30))
        #expect(s.cpuTotal?.user == 10000)
        #expect(s.cpuCores.count == 2)
    }

    @Test func memory() {
        let m = StatsParser.parse(Self.sample).memory
        #expect(m.totalKB == 4015820)
        #expect(m.availableKB == 2507440)
        #expect(m.usedKB == 4015820 - 2507440)
        #expect(m.swapUsedKB == 97148)
        #expect(abs(m.usedFraction - 0.3756) < 0.001)
    }

    @Test func memoryFallbackWithoutMemAvailable() {
        let m = StatsParser.parseMeminfo("MemTotal: 1000 kB\nMemFree: 100 kB\nBuffers: 50 kB\nCached: 250 kB")
        #expect(m.availableKB == 400)
    }

    @Test func networkSkipsLoopback() {
        let n = StatsParser.parse(Self.sample).net
        #expect(n.rxBytes == 98765432 + 1000)
        #expect(n.txBytes == 12345678 + 2000)
    }

    @Test func disksFilterPseudoFilesystemsAndKeepSpacesInMounts() {
        let disks = StatsParser.parse(Self.sample).disks
        #expect(disks.map(\.mount) == ["/", "/mnt/data volume"])
        #expect(disks[0].fraction > 0.30 && disks[0].fraction < 0.31)
    }

    @Test func processes() {
        let p = StatsParser.parse(Self.sample).processes
        #expect(p.count == 3)
        #expect(p[1].pid == 812)
        #expect(p[1].user == "www-data")
        #expect(p[1].cpu == 12.5)
        #expect(p[1].command == "nginx: worker process")
    }

    @Test func cpuUsageFromDeltas() {
        let a = CPUTimes(user: 100, nice: 0, system: 0, idle: 900)
        let b = CPUTimes(user: 150, nice: 0, system: 50, idle: 1000)
        // busy delta 100, total delta 200
        #expect(CPUTimes.usage(from: a, to: b) == 0.5)
        #expect(CPUTimes.usage(from: b, to: a) == 0) // counter reset → 0, not negative
    }

    @Test func services() {
        let out = """
        nginx.service            loaded active   running A high performance web server
        ● redis.service          loaded failed   failed  Advanced key-value store
        snapd.seeded.service     loaded inactive dead    Wait until snapd is fully seeded
        ghost.service            not-found inactive dead ghost.service
        """
        let s = StatsParser.parseServices(out)
        #expect(s.map(\.shortName) == ["nginx", "redis", "snapd.seeded"])
        #expect(s[0].isRunning)
        #expect(s[1].isFailed)
        #expect(s[0].description == "A high performance web server")
    }

    @Test func containers() {
        let out = """
        {"Command":"\\"nginx -g\\"","ID":"a1b2","Image":"nginx:1.27","Names":"web","Ports":"0.0.0.0:80->80/tcp","State":"running","Status":"Up 3 hours"}
        {"ID":"c3d4","Image":"postgres:16","Names":"db","Ports":"","Status":"Exited (0) 2 days ago"}
        """
        let c = StatsParser.parseContainers(out)
        #expect(c.count == 2)
        #expect(c[0].isRunning)
        #expect(c[1].state == "exited")
        #expect(!c[1].isRunning)
    }

    @Test func nonLinuxHost() {
        let s = StatsParser.parse("### kernel\nDarwin 23.0.0 arm64\n### hostname\nmac\n### loadavg_bsd\n{ 1.20 1.10 1.00 }\n### end")
        #expect(!s.isLinux)
        #expect(s.load == (1.2, 1.1, 1.0))
        #expect(s.osName == "Darwin 23.0.0 arm64")
    }

    @MainActor
    @Test func collectorComputesRates() {
        let c = StatsCollector()
        var a = StatsSnapshot()
        a.cpuTotal = CPUTimes(user: 0, idle: 100)
        a.net = NetCounters(rxBytes: 1000, txBytes: 500)
        var b = a
        b.cpuTotal = CPUTimes(user: 25, idle: 175)
        b.net = NetCounters(rxBytes: 3000, txBytes: 1500)
        let t0 = Date()
        c.ingest(a, at: t0)
        c.ingest(b, at: t0.addingTimeInterval(2))
        #expect(c.cpuUsage == 0.25)
        #expect(c.rxRate == 1000)
        #expect(c.txRate == 500)
        #expect(c.cpuHistory.count == 1)
        #expect(c.memHistory.count == 2)
    }
}

@Suite("Terminal presentation")
struct TerminalPresentationTests {
    @Test func palettes() {
        #expect(Set(TerminalTheme.all.map(\.id)).count == TerminalTheme.all.count)
        for theme in TerminalTheme.all {
            #expect(theme.swiftTermColors.count == 16)
            #expect(TerminalTheme.resolve(theme.id, dark: !theme.isDark) == theme)
        }
        #expect(TerminalTheme.resolve("auto", dark: false) == .daylight)
        #expect(TerminalTheme.resolve("auto", dark: true) == .slate)
    }

    @Test func macCounters() throws {
        let cpu = try #require(MacSample.cpu())
        #expect(cpu.total > 0)
        let memory = try #require(MacSample.memory())
        #expect(memory > 0 && memory <= 1)
    }

    @MainActor @Test func disconnectedSamplesDoNotSpanSessions() {
        let collector = StatsCollector()
        var snap = StatsSnapshot()
        collector.ingest(snap, at: Date())
        collector.stop()
        snap.net.rxBytes = 500
        collector.ingest(snap, at: Date())
        #expect(collector.rxHistory.isEmpty)
        #expect(collector.rxRate == 0)
    }
}

@Test func historyUsesLatestSampleAsReference() {
    let start = Date(timeIntervalSince1970: 0)
    let series = [0, 1, 240, 241, 301].map { MetricSample(time: start.addingTimeInterval(Double($0)), value: Double($0)) }
    #expect(HistoryWindow.minute.slice(series).map(\.value) == [241, 301])
    #expect(HistoryWindow.fiveMinutes.slice(series).map(\.value) == [1, 240, 241, 301])
    #expect(HistoryWindow.all.slice(series) == series)
    #expect(HistoryWindow.minute.slice([]).isEmpty)
}
