import Foundation

/// Pure rules for Voice Memos audio filtering, hard-link deduplication,
/// flat export naming and AI model cache scoping/size formatting.
enum RMXVoiceCore {
    static let audioExtensions: Set<String> = ["m4a", "qta", "wav", "caf"]
    static let maxScanDepth = 8
    static let maxCacheDepth = 6
    static let maxCacheFileCount = 200_000

    static let allowedCacheNameTokens: [String] = [
        "translation", "translator", "translate", "mediaanalysis"
    ]

    static func isSupportedAudioExtension(_ ext: String) -> Bool {
        audioExtensions.contains(ext.lowercased())
    }

    static func isAudioFileName(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension
        guard !ext.isEmpty else { return false }
        return isSupportedAudioExtension(ext)
    }

    /// Hard-link / cross-root duplicate identity key `(st_dev, st_ino)`.
    static func deduplicationKey(device: Int64, inode: Int64) -> String {
        "\(device):\(inode)"
    }

    /// Produces a safe, non-conflicting flat file name (no directories, no `..`),
    /// preserving a lowercase audio extension and appending `(1)`… on collision.
    static func uniqueFlatName(for fileName: String, taken: Set<String>) -> String {
        let lastComponent = fileName
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .last
            .map(String.init) ?? fileName

        let ext = (lastComponent as NSString).pathExtension.lowercased()
        let rawStem = ext.isEmpty
            ? lastComponent
            : (lastComponent as NSString).deletingPathExtension

        let filtered = String(rawStem.unicodeScalars.filter { scalar in
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            return scalar != "/" && scalar != "\\" && scalar != ":" && scalar != "\"" && scalar != "`"
        })
        var stem = filtered.replacingOccurrences(of: "..", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        stem = String(stem.drop(while: { $0 == "." })).trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.isEmpty { stem = "Recording" }

        let cleanExt: String
        if !ext.isEmpty, ext.allSatisfy({ $0.isLetter || $0.isNumber }) {
            cleanExt = ext
        } else {
            cleanExt = "m4a"
        }

        let takenLower = Set(taken.map { $0.lowercased() })
        var index = 0
        while true {
            let suffix = index == 0 ? "" : " (\(index))"
            let maxStem = max(1, 80 - suffix.count)
            let candidate = "\(String(stem.prefix(maxStem)))\(suffix).\(cleanExt)"
            if !takenLower.contains(candidate.lowercased()) {
                return candidate
            }
            index += 1
        }
    }

    static func isAllowedModelCacheName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return allowedCacheNameTokens.contains { token in lower.contains(token) }
    }

    private static func normalizedSlashes(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let isAbsolute = path.hasPrefix("/")
        var joined = parts.joined(separator: "/")
        if isAbsolute { joined = "/" + joined }
        if joined.count > 1, joined.hasSuffix("/") {
            joined.removeLast()
        }
        return joined
    }

    /// Checks that `candidatePath` is strictly inside `rootPath`, contains no
    /// `..` traversal segment, and targets a permitted model-cache directory
    /// (the first path component relative to `rootPath` must carry an allowed
    /// model-cache token).
    static func isAllowedCachePath(candidatePath: String, underRoot rootPath: String) -> Bool {
        if candidatePath.split(separator: "/").contains("..") { return false }
        if rootPath.split(separator: "/").contains("..") { return false }

        let candidate = normalizedSlashes(candidatePath)
        let root = normalizedSlashes(rootPath)
        guard root != "/", candidate.hasPrefix(root + "/") else { return false }

        let relative = String(candidate.dropFirst(root.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard let firstComponent = components.first else { return false }
        return isAllowedModelCacheName(firstComponent)
    }

    /// Byte size formatting without Foundation locale surprises (`B`, `KB`, `MB`, `GB`, `TB`, 1 decimal).
    static func formatByteSize(_ bytes: Int64) -> String {
        let safeBytes = max(0, bytes)
        if safeBytes < 1_024 {
            return "\(safeBytes) B"
        }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(safeBytes) / 1_024.0
        var unitIndex = 0
        while value >= 1_024.0 && unitIndex < units.count - 1 {
            value /= 1_024.0
            unitIndex += 1
        }
        let number = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        return "\(number) \(units[unitIndex])"
    }
}
