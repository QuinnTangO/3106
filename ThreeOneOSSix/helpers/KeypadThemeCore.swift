import Foundation

/// Pure Foundation logic for TelephonyUI keypad cache discovery and matching.
///
/// Extracted from `KeypadThemeService` (and cross-checked against Erosion-CN
/// `ca53c13` `KeypadManager.swift`) so directory ordering, filename parsing,
/// prefix priority, PNG header checks and target pixel geometry can be tested
/// on macOS without UIKit or sandbox grants.
enum KPZKeypadCore {
    static let telephonyDirectoryPrefix = "TelephonyUI"
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    // MARK: - TelephonyUI directory sorting

    /// Numeric suffix of a `TelephonyUI-<N>` directory name, if well-formed.
    static func telephonyVersionNumber(_ name: String) -> Int? {
        let prefix = telephonyDirectoryPrefix + "-"
        guard name.hasPrefix(prefix) else { return nil }
        let suffix = String(name.dropFirst(prefix.count))
        guard !suffix.isEmpty,
              suffix.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return Int(suffix)
    }

    /// Natural ascending order by numeric suffix: `TelephonyUI-9` sorts before
    /// `TelephonyUI-10` (lexicographic sorting wrongly places `"10"` before `"9"`,
    /// which made a plain string descending sort pick `TelephonyUI-9` as "newest").
    /// Names without a numeric `TelephonyUI-<N>` suffix sort last by name.
    /// The caller that wants the newest cache format takes the LAST element.
    static func sortTelephonyUIDirectories(_ names: [String]) -> [String] {
        names.sorted { lhs, rhs in
            let ln = telephonyVersionNumber(lhs)
            let rn = telephonyVersionNumber(rhs)
            switch (ln, rn) {
            case let (l?, r?):
                if l != r { return l < r }
                return lhs < rhs
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs < rhs
            }
        }
    }

    /// Picks the highest-numbered existing `TelephonyUI-<N>` directory name
    /// (the newest iOS cache directory), falling back to an unsuffixed
    /// `TelephonyUI` directory only when no numbered one exists.
    static func preferredTelephonyDirectoryName(in names: [String]) -> String? {
        let numbered = names.filter { telephonyVersionNumber($0) != nil }
        if !numbered.isEmpty {
            return sortTelephonyUIDirectories(numbered).last
        }
        return names.contains(telephonyDirectoryPrefix) ? telephonyDirectoryPrefix : nil
    }

    // MARK: - Filename parsing (pure string/regex rules, no locale whitelist)

    /// Strips `.png` (case-insensitive) and a trailing `@2x` / `@3x` scale marker,
    /// then parses the trailing run of decimal digits as an `Int`.
    /// `prefix` is the stem before those digits (keeping separators, so
    /// `"other-10.png"` -> `("other-", 10)`, `"zh-Hans-9@3x.png"` -> `("zh-Hans-", 9)`).
    static func parseTelephonyFileName(_ fileName: String) -> (prefix: String, index: Int)? {
        let ns = fileName as NSString
        var stem = fileName
        if ns.pathExtension.lowercased() == "png" {
            stem = ns.deletingPathExtension
        }
        for scaleSuffix in ["@3x", "@2x"] where stem.hasSuffix(scaleSuffix) {
            stem = String(stem.dropLast(scaleSuffix.count))
            break
        }
        guard let range = stem.range(of: "[0-9]+$", options: .regularExpression),
              let index = Int(stem[range]) else {
            return nil
        }
        return (prefix: String(stem[..<range.lowerBound]), index: index)
    }

    /// Upstream `ca53c13` dialer key-token parser (`-([0-9*#])-`):
    /// handles `<prefix>-1---mask.png`, `other-1---white.png` and
    /// `zh-Hans-2-A B C--mask.png` where hyphens also appear inside `prefix`.
    static func parseDialerKeyToken(_ fileName: String) -> (prefix: String, keyToken: String)? {
        let ns = fileName as NSString
        guard fileName.lowercased().hasSuffix(".png"),
              let regex = try? NSRegularExpression(pattern: "-([0-9*#])-"),
              let match = regex.firstMatch(
                  in: fileName,
                  range: NSRange(location: 0, length: ns.length)
              ),
              match.range.location > 0,
              match.numberOfRanges >= 2 else {
            return nil
        }
        let prefix = ns.substring(to: match.range.location)
        let keyToken = ns.substring(with: match.range(at: 1))
        guard !prefix.isEmpty, !keyToken.isEmpty else { return nil }
        return (prefix: prefix, keyToken: keyToken)
    }

    static func isOtherPrefix(_ prefix: String) -> Bool {
        prefix == "other" || prefix.hasPrefix("other-")
    }

    /// Ordered candidate prefixes to try for a key:
    /// `other` first (Chinese / multilingual dialpad artwork lives under
    /// `other-`), then prefixes actually discovered in the cache directory,
    /// then the saved prefix, then `en` and language-specific fallbacks.
    static func candidatePrefixes(
        discovered: [String],
        preferredLanguages: [String],
        savedPrefix: String?
    ) -> [String] {
        var ordered: [String] = []
        func appendUnique(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !ordered.contains(trimmed) else { return }
            ordered.append(trimmed)
        }

        appendUnique("other")
        for prefix in discovered { appendUnique(prefix) }
        appendUnique(savedPrefix)
        appendUnique("en")
        let firstLanguage = preferredLanguages.first?.lowercased() ?? ""
        if firstLanguage.hasPrefix("zh") {
            appendUnique("zh-Hans")
            appendUnique("zh")
        }
        appendUnique("zh-Hans")
        appendUnique("zh")
        return ordered
    }

    /// Returns ONLY names from `existingFileNames` that match one of the
    /// `prefix + keyFragment + variant` combinations. Never returns theoretical
    /// filenames that are absent from the directory listing, so callers never
    /// invent cache files the system did not create.
    static func matchingExistingFileNames(
        keyFragment: String,
        variantSuffixes: [String],
        prefixes: [String],
        existingFileNames: [String]
    ) -> [String] {
        let existing = Set(existingFileNames.filter { isPNGFileName($0) })
        var result: [String] = []
        for prefix in prefixes {
            for variant in variantSuffixes {
                let candidate = "\(prefix)\(keyFragment)\(variant)"
                if existing.contains(candidate), !result.contains(candidate) {
                    result.append(candidate)
                }
            }
        }
        return result
    }

    static func isPNGFileName(_ fileName: String) -> Bool {
        fileName.lowercased().hasSuffix(".png")
    }

    // MARK: - PNG validation

    /// True when `data` carries the 8-byte PNG signature. Rejects JPEG magic,
    /// empty / truncated headers and 0-byte placeholder files (callers pair this
    /// with `UIImage(data:) != nil` for full decode validity).
    static func isValidPNGHeader(_ data: Data) -> Bool {
        guard data.count >= pngSignature.count else { return false }
        return Array(data.prefix(pngSignature.count)) == pngSignature
    }

    // MARK: - Output geometry (no legacy fixed-scale shrink)

    /// Exact pixel size of the cached target PNG (`pixelWidth`/`pixelHeight`),
    /// so replaced `mask`/`white`/`bold` variants keep native pixel dimensions
    /// rather than a fixed preset or a legacy scaled-down size.
    static func targetPixelSize(
        originalPixelWidth: Int,
        originalPixelHeight: Int,
        fallbackWidth: Int = 1,
        fallbackHeight: Int = 1
    ) -> (width: Int, height: Int) {
        if originalPixelWidth > 0, originalPixelHeight > 0 {
            return (width: originalPixelWidth, height: originalPixelHeight)
        }
        return (width: max(1, fallbackWidth), height: max(1, fallbackHeight))
    }
}
