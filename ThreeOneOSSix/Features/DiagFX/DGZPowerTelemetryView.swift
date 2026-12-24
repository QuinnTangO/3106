import SwiftUI

private struct DGZPowerLineChart: View {
    let samples: [DGZPowerSample]
    let metric: DGZPowerMetric

    private var points: [(x: TimeInterval, y: Double)] {
        samples.compactMap { s in
            guard let v = DGZPowerCore.metricValue(of: s, metric: metric) else { return nil }
            return (s.timestamp, v)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts = points
            if pts.count >= 2 {
                let t0 = pts.first!.x
                let t1 = pts.last!.x
                let dt = max(t1 - t0, 1)
                let domain = yDomain(values: pts.map(\.y))
                ZStack {
                    VStack(spacing: 0) {
                        ForEach(0..<5) { i in
                            Rectangle()
                                .fill(Color.secondary.opacity(0.18))
                                .frame(height: 1)
                            if i < 4 { Spacer(minLength: 0) }
                        }
                    }
                    Path { p in
                        for (idx, pt) in pts.enumerated() {
                            let px = CGFloat((pt.x - t0) / dt) * w
                            let py = h - CGFloat((pt.y - domain.lowerBound) / max(domain.upperBound - domain.lowerBound, 0.0001)) * h
                            let clampedY = min(max(py, 0), h)
                            if idx == 0 { p.move(to: CGPoint(x: px, y: clampedY)) }
                            else { p.addLine(to: CGPoint(x: px, y: clampedY)) }
                        }
                    }
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
            } else {
                Text("—")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 200)
    }

    private func yDomain(values: [Double]) -> ClosedRange<Double> {
        switch metric {
        case .level:
            return 0...100
        default:
            let lo = values.min() ?? 0
            let hi = values.max() ?? 1
            if hi - lo < 0.001 { return (lo - 1)...(hi + 1) }
            let pad = (hi - lo) * 0.08
            return (lo - pad)...(hi + pad)
        }
    }
}

struct DGZPowerTelemetryView: View {
    @Environment(\.appLanguage) private var language
    @State private var result: DGZPowerLoadResult?
    @State private var isLoading = false
    @State private var selectedRange: DGZPowerTimeRange = .all
    @State private var selectedMetric: DGZPowerMetric = .level

    init() {}

    private var rangeSamples: [DGZPowerSample] {
        let all = result?.samples ?? []
        return DGZPowerCore.filterByTimeRange(all, range: selectedRange)
    }

    private var chartSamples: [DGZPowerSample] {
        DGZPowerCore.downsample(rangeSamples, maxPoints: 500)
    }

    private var stats: DGZPowerStats? {
        DGZPowerCore.statistics(for: rangeSamples)
    }

    var body: some View {
        Group {
            List {
                thermalLiveSection
                statusSection
                if result?.accessible == true {
                    rangeAndMetricSection
                    chartSection
                    statsSection
                    thermalEventsSection
                }
            }
            .navigationTitle(language.text("dgz.power.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                }
            }
            .task {
                if result == nil { refresh() }
            }
        }
    }

    private var thermalLiveSection: some View {
        Section(header: Text(language.text("dgz.power.live_thermal_header"))) {
            HStack {
                FXRowLabel(
                    title: language.text("dgz.power.live_thermal_title"),
                    subtitle: language.text(thermalStateKey(ProcessInfo.processInfo.thermalState)),
                    systemImage: "thermometer.medium",
                    tint: .orange
                )
                Spacer()
            }
        }
    }

    private var statusSection: some View {
        Section {
            if let result {
                if result.xpcInterrupted {
                    FXNoticeCard(
                        text: language.text("sandbox.error.xpc_interrupted_4097"),
                        systemImage: "exclamationmark.octagon.fill",
                        tint: .red
                    )
                    .listRowBackground(Color.clear)
                } else if result.unavailable {
                    VStack(alignment: .leading, spacing: 8) {
                        FXRowLabel(
                            title: language.text("dgz.common.channel_unavailable"),
                            subtitle: language.text("dgz.power.unavailable_note"),
                            systemImage: "lock.slash",
                            tint: .gray
                        )
                        Text(language.text("dgz.power.backend_label") + ": " + SandboxAccess.backend.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.secondary)
                    .opacity(0.85)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: result.samples.isEmpty ? "info.circle" : "checkmark.seal.fill")
                            .foregroundStyle(result.samples.isEmpty ? .orange : .green)
                        Text(result.messageArgs.isEmpty ? language.text(result.messageKey) : language.text(result.messageKey, arguments: result.messageArgs))
                            .font(.footnote)
                        Spacer()
                    }
                    if let table = result.tableUsed {
                        Text("Table: \(table)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            } else if isLoading {
                HStack {
                    ProgressView()
                    Text(language.text("dgz.power.loading"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Text(language.text("dgz.power.path_note"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var rangeAndMetricSection: some View {
        Section {
            Picker(language.text("dgz.power.range_picker"), selection: $selectedRange) {
                ForEach(DGZPowerTimeRange.allCases) { r in
                    Text(language.text(r.titleKey)).tag(r)
                }
            }
            .pickerStyle(.menu)

            Picker(language.text("dgz.power.metric_picker"), selection: $selectedMetric) {
                ForEach(DGZPowerMetric.allCases) { m in
                    Text(language.text(m.titleKey)).tag(m)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var chartSection: some View {
        Section(header: Text(language.text(selectedMetric.titleKey) + " (" + selectedMetric.unit + ")")) {
            DGZPowerLineChart(samples: chartSamples, metric: selectedMetric)
                .padding(.vertical, 4)
            HStack {
                Text(chartTimeLabel(chartSamples.first?.timestamp))
                Spacer()
                Text("\(chartSamples.count) pts")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(chartTimeLabel(chartSamples.last?.timestamp))
            }
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            if rangeSamples.isEmpty {
                Text(language.text("dgz.power.range_empty"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var statsSection: some View {
        Section(header: Text(language.text("dgz.power.stats_header"))) {
            if let s = stats {
                VStack(spacing: 8) {
                    HStack {
                        statCell(language.text("dgz.power.stat.avg"), value: String(format: "%.1f%%", s.avgLevel))
                        statCell(language.text("dgz.power.stat.range"), value: String(format: "%.0f–%.0f%%", s.minLevel, s.maxLevel))
                    }
                    HStack {
                        statCell(language.text("dgz.power.stat.drain"), value: s.drainRatePerHour.map { String(format: "%.2f %%/h", $0) } ?? "—")
                        statCell(language.text("dgz.power.stat.temp_peak"), value: s.maxTemperature.map { String(format: "%.1f °C", $0) } ?? "—")
                    }
                    HStack {
                        statCell(language.text("dgz.power.stat.count"), value: "\(s.sampleCount)")
                        statCell(language.text("dgz.power.stat.duration"), value: String(format: "%.2f h", s.durationHours))
                    }
                }
                Text(language.text("dgz.power.drain_hint"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text(language.text("dgz.power.no_stats"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statCell(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var thermalEventsSection: some View {
        if let events = result?.thermalEvents, !events.isEmpty {
            Section(header: Text(language.text("dgz.power.thermal_events_header"))) {
                ForEach(events) { ev in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(language.text(ev.summaryKey))
                                .font(.subheadline)
                            Text(Self.dateFormatter.string(from: Date(timeIntervalSince1970: ev.timestamp)))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(ev.levelCode)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private func chartTimeLabel(_ ts: TimeInterval?) -> String {
        guard let ts else { return "—" }
        return Self.dateFormatter.string(from: Date(timeIntervalSince1970: ts))
    }

    private func thermalStateKey(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "dgz.power.thermal.nominal"
        case .fair: return "dgz.power.thermal.fair"
        case .serious: return "dgz.power.thermal.moderate"
        case .critical: return "dgz.power.thermal.critical"
        @unknown default: return "dgz.status.unknown"
        }
    }

    private func refresh() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            let res = await DGZPowerService.loadTelemetry()
            result = res
            isLoading = false
        }
    }
}
