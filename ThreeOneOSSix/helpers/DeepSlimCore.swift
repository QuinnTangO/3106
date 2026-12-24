import Foundation

/// Coarse categories shown in the deep-slimming UI.
enum ASXSlimCategory: String, CaseIterable, Sendable {
    case log
    case temporaryDownload
    case cacheMedia
    case offlineResource

    var localizationKey: String {
        switch self {
        case .log: return "asx.slim.cat.log"
        case .temporaryDownload: return "asx.slim.cat.tmp"
        case .cacheMedia: return "asx.slim.cat.media"
        case .offlineResource: return "asx.slim.cat.resource"
        }
    }
}

/// A single regular file that passed every pure slimming rule.
struct ASXSlimFileCandidate: Equatable, Hashable, Sendable {
    let relativePath: String
    let fileName: String
    let sizeBytes: Int64
    let category: ASXSlimCategory
}

/// Pure deep-slimming allowlist and binary/database guards.
///
/// Foundation-only so the macOS policy harness can compile it directly.
enum ASXSlimCore {
    /// Upstream static-target threshold (`bytes >= 1024 * 1024`).
    static let minimumStaticTargetBytes: Int64 = 1024 * 1024

    /// Minimum size for individually grouped log/tmp entries (16 KB).
    static let minimumGroupedLogBytes: Int64 = 16 * 1024

    /// Explicit non-Documents cache/resource directories from upstream static
    /// rules that contain regenerable media/resources only (no code packages).
    /// Documents specs (`MMResourceMgr`, `IESVideoCache`, `Gecko`, `CrashReport`,
    /// `contents/miniapp`, `com.tencent.xin` WeApp code dirs) are intentionally omitted.
    static let staticCacheTargets: [(relativePath: String, category: ASXSlimCategory, bundleIDs: [String]?)] = [
        ("Library/Caches/TTVideoEngineCache", .cacheMedia, nil),
        ("Library/Caches/XYVideoCache", .cacheMedia, nil),
        ("Library/WechatPrivate/finder", .cacheMedia, ["com.tencent.xin"]),
        ("Library/WechatPrivate/ting_cache", .cacheMedia, ["com.tencent.xin"]),
        ("Library/Application Support/GeckoOffline", .offlineResource, [
            "com.ss.iphone.ugc.Aweme", "com.zhiliaoapp.musically",
        ]),
        ("Library/Application Support/ModResource", .offlineResource, [
            "tv.danmaku.bilianime",
        ]),
    ]

    static let databaseSuffixes: [String] = [
        ".sqlite", ".sqlite3", ".db", ".db3", ".s3db", ".realm",
        "-wal", "-shm", "-journal",
    ]

    static let executableOrCodeExtensions: Set<String> = [
        "dylib", "so", "a", "framework", "appex", "app", "bundle", "ipa", "apk",
        "mobileprovision", "provisionprofile", "entitlements", "sh", "bash", "zsh",
        "py", "rb", "macho", "o", "ko", "elf",
    ]

    static let logExtensions: Set<String> = ["log", "logs", "trace"]
    static let temporaryExtensions: Set<String> = [
        "tmp", "temp", "download", "part", "partial", "crdownload", "pending",
    ]
    static let crashExtensions: Set<String> = ["crash", "ips"]
    static let mediaExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "ts", "mkv", "mp3", "m4a", "aac", "wav",
        "ogg", "opus", "png", "jpg", "jpeg", "gif", "webp", "heic", "heif",
        "bmp", "avif", "zip",
    ]

    /// Protected names from upstream DeepAppSlimmingView plus keychain stores.
    static let protectedExactNames: Set<String> = [
        "cookies", "cookie", "httpstorages", "keychain", "keychains",
        "keychain-2.db", "keychain-backup.plist", "login.keychain-db",
        "metadata", "metadata.db", "cache.db", "caches.db", "info.plist",
        "preferences", "saved application state", "fscacheddata",
        "webkit", "webkits", "snapshots",
    ]

    static func isExecutableOrMachOMagic(firstBytes: Data) -> Bool {
        let bytes = [UInt8](firstBytes.prefix(4))
        guard bytes.count >= 4 else { return false }
        let magics: [[UInt8]] = [
            [0xFE, 0xED, 0xFA, 0xCE], // MH_MAGIC (32-bit big endian)
            [0xCE, 0xFA, 0xED, 0xFE], // MH_CIGAM (32-bit little endian)
            [0xFE, 0xED, 0xFA, 0xCF], // MH_MAGIC_64 (64-bit big endian)
            [0xCF, 0xFA, 0xED, 0xFE], // MH_CIGAM_64 (64-bit little endian)
            [0xCA, 0xFE, 0xBA, 0xBE], // FAT_MAGIC universal binary
            [0xBE, 0xBA, 0xFE, 0xCA], // FAT_CIGAM universal binary
            [0x7F, 0x45, 0x4C, 0x46], // ELF header (defense in depth)
        ]
        return magics.contains { $0 == bytes }
    }

    static func isProtectedDatabaseFamily(name: String) -> Bool {
        let lower = name.lowercased()
        for suffix in databaseSuffixes where lower.hasSuffix(suffix) {
            return true
        }
        // Also catch `foo.sqlite3-wal` / `foo.db-wal` (covered by -wal/-shm/-journal)
        // and journal mode `-mj` super-journal markers.
        if lower.contains("-journal") || lower.hasSuffix(".mj") { return true }
        return false
    }

    static func isExecutableOrBundleName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasSuffix(".app") || lower.hasSuffix(".appex") ||
            lower.hasSuffix(".framework") || lower.hasSuffix(".dylib") ||
            lower.hasSuffix(".bundle") {
            return true
        }
        let ext = (lower as NSString).pathExtension
        return !ext.isEmpty && executableOrCodeExtensions.contains(ext)
    }

    static func isProtectedFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if name.hasPrefix(".") { return true }
        if protectedExactNames.contains(lower) { return true }
        if isProtectedDatabaseFamily(name: lower) { return true }
        if isExecutableOrBundleName(name) { return true }
        if lower.hasSuffix(".plist") || lower.hasSuffix(".mobileconfig") ||
            lower.hasSuffix(".key") || lower.hasSuffix(".pem") ||
            lower.hasSuffix(".p12") || lower.hasSuffix(".der") {
            return true
        }
        return false
    }

    /// Default deny: only whitelisted cache roots and safe media/log/tmp file types.
    static func isAllowedSlimTarget(
        relativePath: String,
        fileName: String,
        fileSize: Int64
    ) -> Bool {
        guard fileSize >= 0, !fileName.isEmpty, fileName != ".", fileName != ".." else { return false }
        guard !relativePath.hasPrefix("/"), !relativePath.contains("\\") else { return false }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2, parts.joined(separator: "/") == relativePath else { return false }
        let lowerParts = parts.map { $0.lowercased() }

        // Hard-excluded roots and path segments.
        let forbiddenSegments = [
            "documents", "preferences", "frameworks", "plugins", "pluginkit",
            "system", "keychain", "keychains", "cookies", "httpstorages",
            "mobile documents", "webkit", "snapshots",
        ]
        for segment in lowerParts where forbiddenSegments.contains(segment) {
            return false
        }
        if parts.contains(where: {
            let l = $0.lowercased()
            return l.hasSuffix(".app") || l.hasSuffix(".appex") ||
                l.hasSuffix(".framework") || l.hasSuffix(".bundle")
        }) {
            return false
        }

        let rootPair = lowerParts.prefix(2).joined(separator: "/")
        let isCachesRoot = lowerParts[0] == "library" && lowerParts[1] == "caches"
        let allowedExplicit = staticCacheTargets.contains { spec in
            let specParts = spec.relativePath.lowercased().split(separator: "/").map(String.init)
            guard lowerParts.count > specParts.count else { return false }
            return Array(lowerParts.prefix(specParts.count)) == specParts
        }
        guard isCachesRoot || allowedExplicit else { return false }
        _ = rootPair

        if isProtectedFileName(fileName) { return false }

        let ext = ((fileName.lowercased() as NSString).pathExtension)
        if logExtensions.contains(ext) || crashExtensions.contains(ext) || temporaryExtensions.contains(ext) {
            return true
        }
        if mediaExtensions.contains(ext) { return true }

        // Extensionless stream chunks are common in video caches. Permit them
        // only in pure cache buckets (never arbitrary Caches root or Gecko H5 bundles).
        if ext.isEmpty {
            let pureStreamPrefixes = [
                "library/caches/ttvideoenginecache",
                "library/caches/xyvideocache",
                "library/wechatprivate/finder",
                "library/wechatprivate/ting_cache",
            ]
            let lowerRel = parts.joined(separator: "/").lowercased()
            return pureStreamPrefixes.contains { lowerRel.hasPrefix($0 + "/") }
        }
        return false
    }

    static func category(forFileName fileName: String, relativePath: String) -> ASXSlimCategory {
        let ext = (fileName.lowercased() as NSString).pathExtension
        if logExtensions.contains(ext) || crashExtensions.contains(ext) { return .log }
        if temporaryExtensions.contains(ext) { return .temporaryDownload }
        let lowerRel = relativePath.lowercased()
        if lowerRel.hasPrefix("library/application support/geckoOffline".lowercased()) ||
            lowerRel.hasPrefix("library/application support/") {
            return .offlineResource
        }
        return .cacheMedia
    }

    /// Pure overflow-safe budget sum for candidate sizes.
    static func byteBudget(of sizes: [Int64]) -> Int64 {
        var total: Int64 = 0
        for size in sizes where size > 0 {
            let (sum, overflow) = total.addingReportingOverflow(size)
            total = overflow ? Int64.max : sum
        }
        return total
    }

    static func shouldIncludeDirectoryItem(category: ASXSlimCategory, sizeBytes: Int64) -> Bool {
        guard sizeBytes > 0 else { return false }
        switch category {
        case .log, .temporaryDownload:
            return sizeBytes >= minimumGroupedLogBytes
        case .cacheMedia, .offlineResource:
            return sizeBytes >= minimumStaticTargetBytes
        }
    }
}
