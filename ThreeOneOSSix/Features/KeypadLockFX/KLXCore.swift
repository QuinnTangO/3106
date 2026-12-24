import Foundation

enum KLXFileNodeKind: Equatable {
    case regularFile
    case directory
    case symbolicLink
    case other
    case missing
}

struct KLXPixelSize: Equatable {
    let width: Int
    let height: Int
}

enum KLXLockKeypadError: LocalizedError, Equatable {
    case unsupportedFormat
    case archiveSize
    case budgetExceeded
    case invalidPackage
    case missingDigits([Int])
    case duplicateDigit(Int)
    case ambiguousFileName(String)
    case imageInvalid
    case noTargets
    case incompleteCache
    case writeBlocked
    case outputBudget
    case verificationFailed
    case noBackup
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "klx.error.unsupported_format"
        case .archiveSize: return "klx.error.archive_size"
        case .budgetExceeded: return "klx.error.budget"
        case .invalidPackage: return "klx.error.invalid_package"
        case .missingDigits: return "klx.error.missing_digits"
        case .duplicateDigit: return "klx.error.duplicate_digit"
        case .ambiguousFileName: return "klx.error.ambiguous_filename"
        case .imageInvalid: return "klx.error.image_invalid"
        case .noTargets: return "klx.error.no_targets"
        case .incompleteCache: return "klx.error.incomplete_cache"
        case .writeBlocked: return "klx.error.blocked"
        case .outputBudget: return "klx.error.output_budget"
        case .verificationFailed: return "klx.error.verify_failed"
        case .noBackup: return "klx.error.no_backup"
        case .accessDenied: return "klx.error.access"
        }
    }
}

struct KLXLockKeypadApplyManifest: Codable, Equatable {
    var version: Int
    var appliedAt: Date
    var recordIDs: [UUID]
    var targetPaths: [String]
    var createdPaths: [String]

    init(
        version: Int = 1,
        appliedAt: Date = Date(),
        recordIDs: [UUID] = [],
        targetPaths: [String] = [],
        createdPaths: [String] = []
    ) {
        self.version = version
        self.appliedAt = appliedAt
        self.recordIDs = recordIDs
        self.targetPaths = targetPaths
        self.createdPaths = createdPaths
    }
}

/// Pure Foundation policy for lock-screen passcode key artwork.
/// Matches Facet's KeypadThemeStore cache paths, name pattern and image limits:
/// only existing regular TelephonyUI cache PNGs are ever written.
enum KLXCore {
    static let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    static let maximumArchiveBytes: Int64 = 16 * 1_048_576
    static let maximumExpandedBytes: Int64 = 24 * 1_048_576
    static let maximumEntryBytes: Int64 = 4 * 1_048_576
    static let maximumEntryCount = 256
    static let maximumTargetFileBytes = 2 * 1_048_576
    static let maximumTotalOutputBytes = 16 * 1_048_576
    static let maximumTargetCount = 240
    static let maximumEntriesPerDirectory = 512
    static let maximumImageDimension = 1_024

    static let cacheDirectories: [String] = [8, 9, 10].map {
        "/private/var/mobile/Library/Caches/TelephonyUI-\($0)"
    }

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg"]

    // Exact upstream TelephonyUI cache pattern from KeypadThemeStore.namePattern.
    private static let cacheNameRegex = try? NSRegularExpression(
        pattern: #"^([A-Za-z]{2,8}(?:[-_][A-Za-z]{2,8})*)-([0-9])-[^/\\]*--(white|black)(-bold)?\.png$"#
    )
    private static let plainCacheNameRegex = try? NSRegularExpression(
        pattern: #"^[0-9]\.png$"#
    )
    private static let scaleSuffixRegex = try? NSRegularExpression(
        pattern: #"@[0-9]+(?:\.[0-9]+)?x"#
    )
    private static let digitTokenRegex = try? NSRegularExpression(
        pattern: #"(?<![0-9])([0-9])(?![0-9])"#
    )

    // MARK: - PNG header, IHDR dimensions, readback verification

    static func hasPNGHeader(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        return data.prefix(8).elementsEqual(pngMagic)
    }

    static func pngDimensions(_ data: Data) -> KLXPixelSize? {
        guard hasPNGHeader(data), data.count >= 24 else { return nil }
        let bytes = Array(data.prefix(24))
        guard bytes[12] == 0x49, bytes[13] == 0x48, bytes[14] == 0x44, bytes[15] == 0x52 else {
            return nil
        }
        let width = Int(bytes[16]) << 24 | Int(bytes[17]) << 16 | Int(bytes[18]) << 8 | Int(bytes[19])
        let height = Int(bytes[20]) << 24 | Int(bytes[21]) << 16 | Int(bytes[22]) << 8 | Int(bytes[23])
        guard width > 0, height > 0, width <= 1_000_000, height <= 1_000_000 else { return nil }
        return KLXPixelSize(width: width, height: height)
    }

    static func isTargetPNGSizeAllowed(byteCount: Int, width: Int, height: Int) -> Bool {
        byteCount > 0
            && byteCount <= maximumTargetFileBytes
            && width >= 1
            && height >= 1
            && width <= maximumImageDimension
            && height <= maximumImageDimension
    }

    static func verifyReadbackData(_ data: Data, expectedWidth: Int, expectedHeight: Int) -> Bool {
        guard data.count >= 64, hasPNGHeader(data) else { return false }
        let head = data.prefix(64)
        guard head.contains(where: { $0 != 0 }) else { return false }
        guard let size = pngDimensions(data) else { return false }
        return size.width == expectedWidth && size.height == expectedHeight
    }

    // MARK: - ZIP / archive input and entry budgets

    static func isArchiveInputSizeAllowed(_ byteCount: Int64) -> Bool {
        byteCount >= 1 && byteCount <= maximumArchiveBytes
    }

    static func isEntryWithinBudget(uncompressedBytes: Int64, remainingExpandedBytes: Int64) -> Bool {
        uncompressedBytes >= 0
            && uncompressedBytes <= maximumEntryBytes
            && uncompressedBytes <= remainingExpandedBytes
    }

    static func isWhitelistedArchivePath(_ path: String) -> Bool {
        guard !path.isEmpty,
              path.utf8.count <= 1_024,
              !path.contains("\0"),
              !path.contains("\\"),
              !path.hasPrefix("/"),
              !path.hasSuffix("/") else {
            return false
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            let value = String(component)
            if value.isEmpty || value == "." || value == ".." || value == "__MACOSX" || value.hasPrefix(".") {
                return false
            }
        }
        guard let last = components.last.map(String.init), !last.hasPrefix(".") else { return false }
        let ext = (last as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    static func entryAllowed(
        path: String,
        uncompressedBytes: Int64,
        isDirectory: Bool,
        isSymbolicLink: Bool,
        remainingExpandedBytes: Int64
    ) -> Bool {
        guard !isDirectory, !isSymbolicLink else { return false }
        return isWhitelistedArchivePath(path)
            && isEntryWithinBudget(uncompressedBytes: uncompressedBytes, remainingExpandedBytes: remainingExpandedBytes)
    }

    static func fitsArchiveBudget(inputBytes: Int64, entryByteCounts: [Int64]) -> Bool {
        guard isArchiveInputSizeAllowed(inputBytes),
              entryByteCounts.count <= maximumEntryCount else {
            return false
        }
        var remaining = maximumExpandedBytes
        for size in entryByteCounts {
            guard isEntryWithinBudget(uncompressedBytes: size, remainingExpandedBytes: remaining) else {
                return false
            }
            remaining -= size
        }
        return true
    }

    // MARK: - Digit index parsing and complete 0...9 mapping

    static func digitTokens(inStem rawStem: String) -> [Int] {
        guard let regex = scaleSuffixRegex else { return [] }
        let stemRange = NSRange(rawStem.startIndex..<rawStem.endIndex, in: rawStem)
        let cleaned = regex.stringByReplacingMatches(
            in: rawStem,
            range: stemRange,
            withTemplate: ""
        )
        guard let tokenRegex = digitTokenRegex else { return [] }
        let cleanedRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        return tokenRegex.matches(in: cleaned, range: cleanedRange).compactMap { match in
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: cleaned) else { return nil }
            return Int(cleaned[range])
        }
    }

    static func digitIndex(forFilename filename: String) -> Int? {
        let stem = (filename as NSString).deletingPathExtension
        let tokens = digitTokens(inStem: stem)
        let unique = Array(Set(tokens)).sorted()
        guard unique.count == 1 else { return nil }
        return unique[0]
    }

    static func isImportImageFilename(_ filename: String) -> Bool {
        let leaf = (filename as NSString).lastPathComponent
        guard !leaf.hasPrefix(".") else { return false }
        let ext = (filename as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    /// Maps filenames to digit indices 0...9. Decorative non-key images are
    /// ignored; ambiguous multi-number names and duplicate digits are rejected,
    /// and all ten digits must be present with no duplicates.
    static func resolveDigitMapping(filenames: [String]) throws -> [Int: String] {
        var mapping: [Int: String] = [:]
        for filename in filenames.sorted() where isImportImageFilename(filename) {
            let stem = (filename as NSString).deletingPathExtension
            let unique = Array(Set(digitTokens(inStem: stem))).sorted()
            if unique.isEmpty { continue }
            guard unique.count == 1 else {
                throw KLXLockKeypadError.ambiguousFileName(filename)
            }
            let digit = unique[0]
            guard mapping[digit] == nil else {
                throw KLXLockKeypadError.duplicateDigit(digit)
            }
            mapping[digit] = filename
        }
        let missing = (0...9).filter { mapping[$0] == nil }
        guard missing.isEmpty else {
            throw KLXLockKeypadError.missingDigits(missing)
        }
        return mapping
    }

    static func missingDigits(in digits: Set<Int>) -> [Int] {
        (0...9).filter { !digits.contains($0) }
    }

    // MARK: - Existing system cache target rules

    static func targetKeyInfo(forCacheFilename filename: String) -> (digit: Int, group: String)? {
        guard !filename.isEmpty, !filename.contains("/"), !filename.contains("\\") else { return nil }
        let fullRange = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        if let regex = cacheNameRegex,
           let match = regex.firstMatch(in: filename, range: fullRange),
           match.numberOfRanges > 2,
           let groupRange = Range(match.range(at: 1), in: filename),
           let digitRange = Range(match.range(at: 2), in: filename),
           let digit = Int(filename[digitRange]) {
            return (digit, String(filename[groupRange]))
        }
        if let regex = plainCacheNameRegex,
           regex.firstMatch(in: filename, range: fullRange) != nil,
           let digit = Int(filename.prefix(1)) {
            return (digit, "plain")
        }
        return nil
    }

    static func isTargetCacheFilename(_ filename: String) -> Bool {
        targetKeyInfo(forCacheFilename: filename) != nil
    }

    static func isCacheDirectoryPath(_ directory: String) -> Bool {
        cacheDirectories.contains(directory)
    }

    static func isSafeCacheTarget(
        fileName: String,
        directory: String,
        nodeKind: KLXFileNodeKind
    ) -> Bool {
        guard nodeKind == .regularFile,
              isCacheDirectoryPath(directory),
              !fileName.contains("/"),
              !fileName.contains("\\") else {
            return false
        }
        return isTargetCacheFilename(fileName)
    }

    static func groupKeysWithIncompleteDigits(_ groupDigits: [String: Set<Int>]) -> [String] {
        let full = Set(0...9)
        return groupDigits.keys.sorted().filter { (groupDigits[$0] ?? []) != full }
    }
}
