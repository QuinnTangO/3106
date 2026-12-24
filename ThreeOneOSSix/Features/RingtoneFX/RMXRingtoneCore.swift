import Foundation

/// Pure rules for custom ringtone trimming and safe `.m4r` naming.
/// Foundation-only so it can be compiled into the macOS policy test harness.
enum RMXRingtoneCore {
    static let defaultMaxDuration: Double = 30.0
    static let minTrimDuration: Double = 1.0
    static let defaultToneName = "CustomTone"
    static let maxToneNameLength = 60
    static let maxInputFileBytes: Int64 = 100 * 1024 * 1024

    static let supportedInputExtensions: Set<String> = [
        "m4a", "mp3", "wav", "caf", "aac", "aiff", "m4r"
    ]

    /// Normalizes a trim selection:
    /// - `start` is finite and >= 0 (negative or NaN collapses to 0).
    /// - Non-positive/NaN duration extends to at least 1 second (clamped to `maxDuration` when `maxDuration < 1`).
    /// - Result span never exceeds `maxDuration` (default 30s, the iOS custom ringtone limit).
    static func clampTrimRange(
        start: Double,
        duration: Double,
        maxDuration: Double = 30.0
    ) -> (start: Double, end: Double) {
        let limit: Double = (maxDuration.isFinite && maxDuration > 0) ? maxDuration : defaultMaxDuration
        let minimum = min(minTrimDuration, limit)
        let safeStart = (start.isFinite && start > 0) ? start : 0.0

        let span: Double
        if duration.isNaN || duration <= 0 {
            span = minimum
        } else if !duration.isFinite {
            span = limit
        } else {
            span = min(max(duration, minimum), limit)
        }

        guard safeStart <= Double.greatestFiniteMagnitude - span else {
            return (start: 0, end: span)
        }
        return (start: safeStart, end: safeStart + span)
    }

    /// Strips path separators, control characters, leading dots and surrounding
    /// whitespace. Falls back to `"CustomTone"` and caps length at 60 characters.
    static func sanitizeToneName(_ raw: String) -> String {
        let scalarFiltered = String(raw.unicodeScalars.filter { scalar in
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            return scalar != "/" && scalar != "\\" && scalar != ":"
        })

        var cleaned = scalarFiltered.replacingOccurrences(of: "\u{7f}", with: "")
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: ".")
        }
        cleaned = String(cleaned.drop(while: { $0 == "." }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = String(cleaned.prefix(maxToneNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." || $0.isWhitespace }) {
            return defaultToneName
        }
        return cleaned
    }

    static func isSupportedInput(fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return supportedInputExtensions.contains(ext)
    }

    static func isWithinInputSizeLimit(_ byteCount: Int64) -> Bool {
        byteCount > 0 && byteCount <= maxInputFileBytes
    }

    /// Returns a collision-free file name. Preserves a safe alphanumeric file
    /// extension when present; inserts `(1)`, `(2)`… before the extension.
    static func uniqueFileName(desired: String, existing: Set<String>) -> String {
        let lastComponent = desired
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .last
            .map(String.init) ?? desired

        let rawExt = (lastComponent as NSString).pathExtension.lowercased()
        let extIsSafe = !rawExt.isEmpty
            && rawExt.count <= 10
            && rawExt.allSatisfy { $0.isLetter || $0.isNumber }
        let ext = extIsSafe ? rawExt : ""
        let stemSource = extIsSafe
            ? (lastComponent as NSString).deletingPathExtension
            : lastComponent
        let baseStem = sanitizeToneName(stemSource)
        let existingLower = Set(existing.map { $0.lowercased() })

        func candidate(stem: String, index: Int) -> String {
            let suffix = index == 0 ? "" : " (\(index))"
            let allowedStemLength = max(1, maxToneNameLength - suffix.count)
            let trimmedStem = String(stem.prefix(allowedStemLength))
            let fullStem = trimmedStem + suffix
            return ext.isEmpty ? fullStem : "\(fullStem).\(ext)"
        }

        var index = 0
        while true {
            let name = candidate(stem: baseStem, index: index)
            if !existingLower.contains(name.lowercased()) {
                return name
            }
            index += 1
        }
    }

    /// Sanitizes a tone name and guarantees a unique `<name>.m4r` file name.
    static func uniqueToneFileName(desired: String, existing: Set<String>) -> String {
        var base = desired
        if base.lowercased().hasSuffix(".m4r") {
            base = String(base.dropLast(4))
        }
        let sanitized = sanitizeToneName(base)
        return uniqueFileName(desired: "\(sanitized).m4r", existing: existing)
    }
}
