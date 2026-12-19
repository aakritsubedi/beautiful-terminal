import SwiftUI
import Charts

/// A small area+line sparkline.
struct Sparkline: View {
    let samples: [MetricSample]
    var color: Color
    var maxValue: Double? = nil

    var body: some View {
        Chart(samples) { s in
            AreaMark(x: .value("t", s.time), y: .value("v", s.value))
                .foregroundStyle(LinearGradient(colors: [color.opacity(0.18), color.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("t", s.time), y: .value("v", s.value))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.2, lineCap: .round))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...(maxValue ?? max(samples.map(\.value).max() ?? 1, 0.0001) * 1.15))
        .chartLegend(.hidden)
        .animation(.easeOut(duration: 0.4), value: samples.last?.time)
    }
}

/// Two series on one chart (network down/up).
struct DualSparkline: View {
    let a: [MetricSample], b: [MetricSample]
    var colorA: Color, colorB: Color

    var body: some View {
        let peak = max(a.map(\.value).max() ?? 0, b.map(\.value).max() ?? 0, 1)
        Chart {
            ForEach(a) { s in
                LineMark(x: .value("t", s.time), y: .value("v", s.value), series: .value("s", "rx"))
                    .foregroundStyle(colorA)
                    .interpolationMethod(.monotone)
            }
            ForEach(b) { s in
                LineMark(x: .value("t", s.time), y: .value("v", s.value), series: .value("s", "tx"))
                    .foregroundStyle(colorB)
                    .interpolationMethod(.monotone)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: 0...(peak * 1.15))
    }
}

/// Thin rounded progress bar.
struct UsageBar: View {
    var fraction: Double
    var color: Color? = nil
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary.opacity(0.8))
                Capsule()
                    .fill(color ?? Theme.levelColor(fraction))
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
        .animation(.spring(duration: 0.5), value: fraction)
    }
}

struct LivePulse: View {
    @State private var animate = false
    var color: Color = Theme.success

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.35))
                .frame(width: 14, height: 14)
                .scaleEffect(animate ? 1.3 : 0.6)
                .opacity(animate ? 0 : 1)
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { animate = true }
        }
    }
}

struct StatePill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(color)
    }
}

/// Small relative trends. The detailed plot below carries the absolute scale.
struct MiniTrend: View {
    let samples: [MetricSample]
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard let start = samples.first, let end = samples.last, end.time > start.time else { return }
            let peak = max(samples.map(\.value).max() ?? 0, 0.001)
            let duration = end.time.timeIntervalSince(start.time)
            var line = Path()
            for sample in samples {
                let point = CGPoint(x: size.width * sample.time.timeIntervalSince(start.time) / duration,
                                    y: 2 + (size.height - 4) * (1 - sample.value / peak))
                if line.isEmpty { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
        }
    }
}

struct HistoryPlot: View {
    let samples: [MetricSample]
    let uploads: [MetricSample]
    let color: Color
    let percent: Bool
    let network: Bool
    @State private var cursor: Date?

    private var selected: MetricSample? {
        guard let cursor else { return nil }
        return samples.min { abs($0.time.timeIntervalSince(cursor)) < abs($1.time.timeIntervalSince(cursor)) }
    }

    private func format(_ value: Double) -> String {
        if percent { return Fmt.percent(value) }
        if network { return Fmt.rate(value) }
        return String(format: "%.2f", value)
    }

    private func summary(_ series: [MetricSample]) -> String {
        guard !series.isEmpty else { return "—" }
        let average = series.reduce(0) { $0 + $1.value } / Double(series.count)
        return "Avg " + format(average) + "    Peak " + format(series.map(\.value).max() ?? 0)
    }

    var body: some View {
        if let first = samples.first, let last = samples.last, first.time < last.time {
            VStack(spacing: 10) {
                plot
                    .chartXScale(domain: first.time...last.time)
                    .frame(height: 134)
                HStack(spacing: 12) {
                    if let sample = selected {
                        Text(sample.time.formatted(.dateTime.hour().minute().second()))
                        Text((network ? "↓ " : "") + format(sample.value)).foregroundStyle(color)
                        if let up = uploads.first(where: { $0.time == sample.time }) {
                            Text("↑ " + format(up.value)).foregroundStyle(Theme.netUp)
                        }
                    } else {
                        Text((network ? "↓ " : "") + summary(samples))
                        if network { Text("↑ " + summary(uploads)) }
                    }
                    Spacer()
                    Text(Fmt.duration(last.time.timeIntervalSince(first.time)) + " history")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(1)
            }
        } else {
            Text("Gathering history…").font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 158)
        }
    }

    private var ticks: [Date] {
        guard let first = samples.first, let last = samples.last else { return [] }
        let interval = last.time.timeIntervalSince(first.time) / 4
        return (0...4).map { first.time.addingTimeInterval(interval * Double($0)) }
    }

    private var plot: some View {
        let peak = max(samples.map(\.value).max() ?? 0, uploads.map(\.value).max() ?? 0)
        let top = percent ? 1 : max(peak * 1.12, network ? 2 : 0.1)
        return Chart {
            ForEach(samples) { sample in
                AreaMark(x: .value("Time", sample.time), y: .value("Value", sample.value))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.2), color.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", sample.time), y: .value("Value", sample.value), series: .value("Series", "primary"))
                    .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.8))
                    .interpolationMethod(.monotone)
            }
            ForEach(uploads) { sample in
                LineMark(x: .value("Time", sample.time), y: .value("Upload", sample.value), series: .value("Series", "upload"))
                    .foregroundStyle(Theme.netUp).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                    .interpolationMethod(.monotone)
            }
            if let selected {
                RuleMark(x: .value("Time", selected.time)).foregroundStyle(.secondary.opacity(0.5))
                PointMark(x: .value("Time", selected.time), y: .value("Value", selected.value)).foregroundStyle(color)
            }
        }
        .chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, top / 2, top]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                if let y = value.as(Double.self) { AxisValueLabel { Text(format(y)) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == 4 ? .topTrailing : .top) {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(.dateTime.hour().minute().second())).fixedSize()
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    guard case .active(let point) = phase, let frame = proxy.plotFrame,
                          geo[frame].contains(point) else { cursor = nil; return }
                    cursor = proxy.value(atX: point.x - geo[frame].minX, as: Date.self)
                }
            }
        }
    }
}
