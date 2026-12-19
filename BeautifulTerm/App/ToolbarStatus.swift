import SwiftUI
import IOKit.ps

struct ToolbarStatus: View {
    private var versionDetail: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return "Beautiful Term \(Updates.version)" + (build.map { " (build \($0))" } ?? "")
    }

    var body: some View {
        HStack(spacing: 12) {
            Text("v\(Updates.version)")
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.07), in: .rect(cornerRadius: 5))
                .accessibilityLabel(versionDetail)
                .help(versionDetail)

            TimelineView(.everyMinute) { context in
                HStack(spacing: 12) {
                    if let battery = MacBattery.current() {
                        HStack(spacing: 4) {
                            Image(systemName: battery.symbol)
                                .font(.system(size: 13))
                                .foregroundStyle(battery.charging ? Color.green : battery.percent <= 20 ? .red : .secondary)
                                .accessibilityHidden(true)
                            Text("\(battery.percent)%")
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(battery.description)
                        .help(battery.description)
                        Divider().frame(height: 12)
                    }
                    HStack(spacing: 7) {
                        Text(context.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        Text(context.date, style: .time)
                            .foregroundStyle(.primary)
                    }
                    .help(context.date.formatted(date: .complete, time: .shortened))
                }
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 4)
    }
}

struct MacBattery {
    let percent: Int
    let charging: Bool

    var description: String {
        "Mac battery \(percent)%" + (charging ? ", charging" : "")
    }

    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        let level = Int((Double(percent) / 25).rounded()) * 25
        return "battery.\(level)percent"
    }

    init?(source: [String: Any]) {
        guard source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = source[kIOPSCurrentCapacityKey] as? Int, current >= 0,
              let maximum = source[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return nil }
        percent = Int(min(100, (100 * Double(current) / Double(maximum)).rounded()))
        charging = source[kIOPSIsChargingKey] as? Bool ?? false
    }

    static func current() -> MacBattery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            if let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
               let battery = MacBattery(source: data) {
                return battery
            }
        }
        return nil
    }
}
