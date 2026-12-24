import Foundation

enum ASXMediaMagicKind: Sendable {
    case none
    case image
    case video
}

/// Pure evaluation result for one sniffed directory.
struct ASXSnifferMatch: Equatable, Sendable {
    let ruleName: String
    let score: Int
    let matchedKeywords: [String]
    let isExactKnownPath: Bool
}

/// Filesystem-free ad-sniffer heuristics ported from upstream
/// `AdSmartSnifferSheet.swift` and narrowed to safe parent roots.
///
/// Keep this file Foundation-only: it is compiled into the macOS policy harness.
enum ASXSnifferCore {
    /// Verbatim port of upstream `lexicalFingerprints` tokens (in priority order).
    static let lexicalFingerprints: [(token: String, ruleName: String)] = [
        ("cnsplash", "Alibaba CNSplash SDK"),
        ("xhlaunchad", "XHLaunchAd"),
        ("buad", "Pangle BUAd SDK"),
        ("csjad", "Pangle CSJ Ad SDK"),
        ("csj_", "Pangle CSJ Cache"),
        ("pangle", "Pangle Ad SDK"),
        ("gdt", "Tencent GDT Ad SDK"),
        ("ylh", "Tencent YLH Ad Cache"),
        ("tadsplash", "Tencent TAD Splash"),
        ("ksad", "Kuaishou KSAd SDK"),
        ("sigmob", "Sigmob Ad SDK"),
        ("mintegral", "Mintegral Ad SDK"),
        ("beizi", "Beizi Ad SDK"),
        ("tanx", "Alimama Tanx SDK"),
        ("jadyun", "JD JADYun Ad SDK"),
        ("anythink", "TopOn AnyThink SDK"),
        ("topon", "TopOn Ad SDK"),
        ("windmill", "WindMill Ad SDK"),
        ("octopus", "Octopus Ad SDK"),
        ("qumeng", "QuMeng Ad SDK"),
        ("mobads", "Baidu MobAds SDK"),
        ("kaiping", "Kaiping Splash Cache"),
        ("openscreen", "OpenScreen Ad Cache"),
        ("launchad", "LaunchAd Cache"),
        ("bootad", "BootAd Cache"),
        ("welcomead", "WelcomeAd Cache"),
        ("splashvideo", "Splash Video Cache"),
        ("splashimage", "Splash Image Cache"),
        ("splashcache", "Splash Disk Cache"),
        ("splash_cache", "Splash Disk Cache"),
        ("splash", "Suspected Splash Folder"),
    ]

    static var lexicalSDKTokens: [String] { lexicalFingerprints.map { $0.token } }

    /// Verbatim port of upstream `forbiddenDirNames` (used by both sniffer and
    /// custom-rule validation). `extraForbiddenDirectoryNames` adds 3106 rules.
    static let forbiddenDirNames: Set<String> = [
        "documents", "library", "caches", "tmp", "preferences", "application support",
        "splashboard", "webkit", "fscacheddata", "com.apple.nsurlsessiond",
        "cookies", "httpstorages", "saved application state", "cloudkit",
        "snapshots", "flutter_assets", "downloads", "download",
        "uploads", "upload", "databases", "database", "db", "wcdb",
        "draft", "drafts", "account", "accounts", "chat", "messages", "avatar", "emoji",
    ]

    static let extraForbiddenDirectoryNames: Set<String> = [
        "coredata", "frameworks", "plugins", "plugin", "pluginkit", "bundle",
        "preloads", "preload", "shaders", "shadercache", "logs", "log",
        "crashreports", "mobile documents", "keychain", "keychains", "keys",
        "contents", "payload",
    ]

    static let systemCacheNames: Set<String> = [
        "com.apple.nsurlsessiond", "nsurlsessiond", "com.apple.networking",
        "com.apple.urlclassifier", "com.apple.webkit", "urlcache",
        "codesignatures", "dyld", "dyld_shared_cache",
    ]

    /// Whitelist parent roots below a container root. Upstream also walked
    /// `Documents`; 3106 intentionally excludes Documents from heuristic sniffing.
    static let allowedParentRoots: [String] = [
        "Library/Caches",
        "Library/Application Support",
        "tmp",
    ]

    /// Maximum directory depth below one of `allowedParentRoots` (upstream: 3).
    static let maximumDepthBelowRoot = 3

    /// Upstream thresholds: generic `splash` requires media or >4096 bytes;
    /// a non-keyword cache heuristic additionally requires >=512 KB and >=3 files.
    static let minimumSplashOnlyBytes: Int64 = 4096
    static let minimumGenericMediaBytes: Int64 = 512 * 1024
    static let minimumGenericMediaFiles = 3

    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "bmp", "avif",
    ]
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "ts", "mkv",
    ]

    /// Exact Cainiao splash caches from upstream `AdCacheBlockerView` (added in
    /// `ca53c13` and extended in `9a81226`). Both are flat names directly inside
    /// Library/Caches — their outer `*.PINDiskCache` / `*.CNSplashDiskCache`
    /// containers must NOT be treated as ad directories.
    static let cainiaoExactRelativePaths: Set<String> = [
        "library/caches/com.pinterest.pindiskcache.cnlaunchsplashfilediskcache",
        "library/caches/com.pinterest.cnsplashdiskcache.cnlaunchsplashvideofilediskcache",
    ]

    static func canonicalRelativePath(_ raw: String) -> String {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let filtered = parts.filter { $0 != "." }
        guard !parts.contains("..") else { return "" }
        return filtered.joined(separator: "/")
    }

    static func isProtectedDatabaseName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let suffixes = [
            ".sqlite", ".sqlite3", ".db", ".db3", ".realm", ".s3db",
            "-wal", "-shm", "-journal",
        ]
        return suffixes.contains { lower.hasSuffix($0) }
    }

    static func isSystemFileNameBlacklisted(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix(".") { return true }
        if systemCacheNames.contains(lower) { return true }
        if isProtectedDatabaseName(name) { return true }
        if lower.hasSuffix(".app") || lower.hasSuffix(".appex") ||
            lower.hasSuffix(".framework") || lower.hasSuffix(".dylib") {
            return true
        }
        if lower.hasPrefix("com.apple.") { return true }
        return false
    }

    static func isWithinAllowedParentRoot(relativePath raw: String) -> Bool {
        let rel = canonicalRelativePath(raw)
        guard !rel.isEmpty, !rel.hasPrefix("/") else { return false }
        let components = rel.split(separator: "/").map(String.init)
        for root in allowedParentRoots {
            let rootParts = root.split(separator: "/").map(String.init)
            guard components.count > rootParts.count else { continue }
            let prefix = components.prefix(rootParts.count).map { $0.lowercased() }
            if prefix == rootParts.map({ $0.lowercased() }) {
                let depth = components.count - rootParts.count
                return depth >= 1 && depth <= maximumDepthBelowRoot
            }
        }
        return false
    }

    static func isExcludedPath(name: String, relativePath: String) -> Bool {
        let rel = canonicalRelativePath(relativePath)
        let lowerRel = rel.lowercased()
        let lowerName = name.lowercased()
        guard !rel.isEmpty, !lowerName.isEmpty, name != ".", name != ".." else { return true }
        if isSystemFileNameBlacklisted(name) { return true }
        if forbiddenDirNames.contains(lowerName) || extraForbiddenDirectoryNames.contains(lowerName) {
            return true
        }

        let parts = rel.split(separator: "/").map { $0.lowercased() }
        for part in parts {
            if part.hasSuffix(".app") || part == "frameworks" || part == "plugins" ||
                part == "pluginkit" || part == "preferences" || part == "documents" {
                return true
            }
        }

        // Outer PINCache / CNSplashDiskCache container directories are broader
        // than the two exact Cainiao splash caches — never flag the outer bucket.
        if lowerName == "com.pinterest.pindiskcache" ||
            lowerName.hasSuffix(".pindiskcache") ||
            (lowerName.contains("pindiskcache") && !lowerName.hasSuffix("filediskcache") && !isExactKnownPath(relativePath: rel)) {
            return true
        }
        if lowerName == "com.pinterest.cnsplashdiskcache" ||
            lowerName.hasSuffix(".cnsplashdiskcache") ||
            (lowerName.hasPrefix("com.pinterest.cnsplashdiskcache") && !cainiaoExactRelativePaths.contains(lowerRel)) {
            return true
        }

        // Cainiao outer bundle-id / log / non-exact CNLaunch paths stay excluded.
        if lowerName.contains("cainiao") || lowerName.contains("cnwireless") ||
            parts.contains(where: { $0.contains("cnwireless") }) {
            return !cainiaoExactRelativePaths.contains(lowerRel)
        }
        if lowerName.contains("cnlaunchsplash") {
            return !cainiaoExactRelativePaths.contains(lowerRel)
        }
        return false
    }

    static func isExactKnownPath(relativePath: String) -> Bool {
        cainiaoExactRelativePaths.contains(canonicalRelativePath(relativePath).lowercased())
    }

    /// Upstream `matchLexicalSDK`: ordered substring match, guarding `splashboard`
    /// from matching `splash`.
    static func matchLexicalFingerprint(name: String) -> (token: String, ruleName: String)? {
        let lower = name.lowercased()
        for item in lexicalFingerprints where lower.contains(item.token) {
            if item.token == "splash" && lower.contains("splashboard") { continue }
            return item
        }
        return nil
    }

    static func matchesKeyword(nameLower: String, keyword rawKeyword: String) -> Bool {
        let keyword = rawKeyword.lowercased()
        guard !keyword.isEmpty, !nameLower.isEmpty else { return false }
        if keyword.count > 3 { return nameLower.contains(keyword) }
        let separators = CharacterSet.alphanumerics.inverted
        let tokens = nameLower.components(separatedBy: separators).filter { !$0.isEmpty }
        return tokens.contains(keyword)
    }

    static func matchedKeywords(name: String, keywords: [String]) -> [String] {
        let lower = name.lowercased()
        var seen = Set<String>()
        var out: [String] = []
        for keyword in keywords + lexicalSDKTokens {
            let normalized = keyword.lowercased()
            guard !normalized.isEmpty, !seen.contains(normalized) else { continue }
            if matchesKeyword(nameLower: lower, keyword: normalized) {
                seen.insert(normalized)
                out.append(keyword)
            }
        }
        return out
    }

    static func classifyMediaMagicHeader(_ data: Data) -> ASXMediaMagicKind {
        let b = [UInt8](data.prefix(12))
        guard b.count >= 12 else { return .none }
        if b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return .image }
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return .image }
        if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38 { return .image }
        if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
            b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
            return .image
        }
        if b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 {
            let brand = String(bytes: b[8..<12], encoding: .ascii)?.lowercased() ?? ""
            return ["heic", "heix", "hevc", "mif1", "avif", "avis"].contains(brand) ? .image : .video
        }
        return .none
    }

    static func scoreCandidate(
        name: String,
        relativePath: String,
        byteSize: Int64,
        fileCount: Int,
        keywords: [String]
    ) -> Int {
        guard isWithinAllowedParentRoot(relativePath: relativePath) else { return 0 }
        guard !isExcludedPath(name: name, relativePath: relativePath) else { return 0 }
        guard byteSize >= 0, fileCount >= 0 else { return 0 }

        if isExactKnownPath(relativePath: relativePath) { return 140 }

        let lowerName = name.lowercased()
        let fingerprint = matchLexicalFingerprint(name: name)
        let matched = matchedKeywords(name: name, keywords: keywords)
        guard fingerprint != nil || !matched.isEmpty else {
            if lowerName.contains("cache"), fileCount >= minimumGenericMediaFiles,
               byteSize >= minimumGenericMediaBytes {
                return 25
            }
            return 0
        }

        // Upstream rule: bare "splash" token is weak and needs media or >4 KB
        // (without media counts here, require payload bytes or >=3 files).
        if fingerprint?.token == "splash",
           byteSize <= minimumSplashOnlyBytes,
           fileCount < minimumGenericMediaFiles {
            return 0
        }

        let specificity: Int
        if let token = fingerprint?.token, token != "splash" {
            specificity = token == "cnsplash" ? 55 : 50
        } else {
            specificity = 20
        }
        var score = specificity + 30 + min(matched.count, 5) * 4
        if byteSize >= minimumGenericMediaBytes { score += 10 }
        if fileCount >= minimumGenericMediaFiles { score += 5 }
        return score
    }

    static func evaluateCandidate(
        name: String,
        relativePath: String,
        byteSize: Int64,
        fileCount: Int,
        imageCount: Int,
        videoCount: Int,
        keywords: [String] = []
    ) -> ASXSnifferMatch? {
        let score = scoreCandidate(
            name: name,
            relativePath: relativePath,
            byteSize: byteSize,
            fileCount: fileCount,
            keywords: keywords
        )
        guard score > 0 else { return nil }

        if isExactKnownPath(relativePath: relativePath) {
            return ASXSnifferMatch(
                ruleName: "Curated ad cache path",
                score: score,
                matchedKeywords: ["cainiao-cnlaunch"],
                isExactKnownPath: true
            )
        }

        let fingerprint = matchLexicalFingerprint(name: name)
        let matched = matchedKeywords(name: name, keywords: keywords)
        if let fp = fingerprint, fp.token == "splash" {
            guard imageCount > 0 || videoCount > 0 || byteSize > minimumSplashOnlyBytes else {
                return nil
            }
        } else if fingerprint == nil {
            guard imageCount + videoCount >= minimumGenericMediaFiles,
                  byteSize >= minimumGenericMediaBytes else { return nil }
            return ASXSnifferMatch(
                ruleName: "Media cache heuristic",
                score: score,
                matchedKeywords: matched,
                isExactKnownPath: false
            )
        }

        let ruleName = fingerprint?.ruleName ?? matched.prefix(2).joined(separator: ", ")
        return ASXSnifferMatch(
            ruleName: ruleName.isEmpty ? "Ad cache keyword" : ruleName,
            score: score,
            matchedKeywords: matched,
            isExactKnownPath: false
        )
    }
}
