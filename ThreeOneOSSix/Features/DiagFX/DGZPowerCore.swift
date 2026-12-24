import Foundation

/// Foundation-only power telemetry model shared by SQLite reader and SwiftUI chart.
struct DGZPowerSample: Equatable, Identifiable, Sendable {
    var id: TimeInterval { timestamp }
    let timestamp: TimeInterval
    let level: Double
    let voltage: Double?
    let temperature: Double?

    init(timestamp: TimeInterval, level: Double, voltage: Double? = nil, temperature: Double? = nil) {
        self.timestamp = timestamp
        self.level = level
        self.voltage = voltage
        self.temperature = temperature
    }
}

struct DGZPowerStats: Equatable, Sendable {
    let sampleCount: Int
    let minLevel: Double
    let maxLevel: Double
    let avgLevel: Double
    /// Positive means battery level dropping (% per hour), negative means charging.
    let drainRatePerHour: Double?
    let maxTemperature: Double?
    let minTemperature: Double?
    let maxVoltage: Double?
    let minVoltage: Double?
    let durationHours: Double
}

enum DGZPowerTimeRange: String, CaseIterable, Identifiable, Sendable {
    case oneHour
    case sixHours
    case twentyFourHours
    case all

    var id: String { rawValue }
    var seconds: TimeInterval? {
        switch self {
        case .oneHour: return 3_600
        case .sixHours: return 21_600
        case .twentyFourHours: return 86_400
        case .all: return nil
        }
    }

    var titleKey: String {
        switch self {
        case .oneHour: return "dgz.power.range.1h"
        case .sixHours: return "dgz.power.range.6h"
        case .twentyFourHours: return "dgz.power.range.24h"
        case .all: return "dgz.power.range.all"
        }
    }
}

enum DGZPowerMetric: String, CaseIterable, Identifiable, Sendable {
    case level
    case temperature
    case voltage

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .level: return "dgz.power.metric.level"
        case .temperature: return "dgz.power.metric.temp"
        case .voltage: return "dgz.power.metric.voltage"
        }
    }

    var unit: String {
        switch self {
        case .level: return "%"
        case .temperature: return "°C"
        case .voltage: return "mV"
        }
    }
}

enum DGZPowerCore {
    /// Seconds between Unix epoch (1970-01-01) and CFAbsoluteTime epoch (2001-01-01).
    static let cfAbsoluteEpochOffset: TimeInterval = 978_307_200

    /// Some Powerlog schemas store Unix timestamps and others CFAbsoluteTime (< 1e9).
    static func normalizedTimestamp(_ raw: TimeInterval) -> TimeInterval {
        if raw > 0, raw < 1_000_000_000 {
            return raw + cfAbsoluteEpochOffset
        }
        return raw
    }

    /// Normalizes timestamps, drops invalid levels (<0, >100, NaN/inf) and invalid
    /// timestamps, sorts ascending and de-duplicates equal timestamps keeping the
    /// last observation for that timestamp.
    static func normalizedSamples(_ raw: [DGZPowerSample]) -> [DGZPowerSample] {
        let indexed = raw.enumerated().compactMap { idx, sample -> (Int, DGZPowerSample)? in
            guard sample.timestamp.isFinite, sample.level.isFinite,
                  sample.level >= 0, sample.level <= 100 else { return nil }
            let ts = normalizedTimestamp(sample.timestamp)
            return (idx, DGZPowerSample(
                timestamp: ts,
                level: sample.level,
                voltage: sanitizedOptional(sample.voltage),
                temperature: sanitizedOptional(sample.temperature)
            ))
        }
        let sorted = indexed.sorted { lhs, rhs in
            if lhs.1.timestamp != rhs.1.timestamp { return lhs.1.timestamp < rhs.1.timestamp }
            return lhs.0 < rhs.0
        }.map(\.1)

        var out: [DGZPowerSample] = []
        out.reserveCapacity(sorted.count)
        for item in sorted {
            if let last = out.last, last.timestamp == item.timestamp {
                out[out.count - 1] = item
            } else {
                out.append(item)
            }
        }
        return out
    }

    static func filterByTimeRange(_ samples: [DGZPowerSample], range: DGZPowerTimeRange, referenceDate: TimeInterval? = nil) -> [DGZPowerSample] {
        guard let seconds = range.seconds else { return samples }
        let ref = referenceDate ?? (samples.last?.timestamp ?? Date().timeIntervalSince1970)
        let cutoff = ref - seconds
        return samples.filter { $0.timestamp >= cutoff }
    }

    static func statistics(for raw: [DGZPowerSample]) -> DGZPowerStats? {
        let samples = normalizedSamples(raw)
        guard !samples.isEmpty else { return nil }
        let levels = samples.map(\.level)
        let temps = samples.compactMap(\.temperature)
        let volts = samples.compactMap(\.voltage)
        let dt = samples[samples.count - 1].timestamp - samples[0].timestamp
        let drain: Double? = dt > 0 ? (samples[0].level - samples[samples.count - 1].level) / (dt / 3600.0) : nil
        return DGZPowerStats(
            sampleCount: samples.count,
            minLevel: levels.min() ?? 0,
            maxLevel: levels.max() ?? 0,
            avgLevel: levels.reduce(0, +) / Double(levels.count),
            drainRatePerHour: drain,
            maxTemperature: temps.max(),
            minTemperature: temps.min(),
            maxVoltage: volts.max(),
            minVoltage: volts.min(),
            durationHours: max(0, dt) / 3600.0
        )
    }

    static func metricValue(of sample: DGZPowerSample, metric: DGZPowerMetric) -> Double? {
        switch metric {
        case .level: return sample.level
        case .temperature: return sample.temperature
        case .voltage: return sample.voltage
        }
    }

    /// Evenly-spaced decimation to at most `maxPoints` while preserving first and last samples.
    static func downsample(_ samples: [DGZPowerSample], maxPoints: Int = 500) -> [DGZPowerSample] {
        guard maxPoints >= 2 else { return Array(samples.prefix(max(0, maxPoints))) }
        guard samples.count > maxPoints else { return samples }
        let span = Double(samples.count - 1)
        let steps = Double(maxPoints - 1)
        var out: [DGZPowerSample] = []
        out.reserveCapacity(maxPoints)
        var lastIdx = -1
        for i in 0..<maxPoints {
            let idx = Int((Double(i) * span / steps).rounded())
            if idx > lastIdx {
                out.append(samples[idx])
                lastIdx = idx
            }
        }
        return out
    }

    private static func sanitizedOptional(_ v: Double?) -> Double? {
        guard let v, v.isFinite else { return nil }
        return v
    }
}
