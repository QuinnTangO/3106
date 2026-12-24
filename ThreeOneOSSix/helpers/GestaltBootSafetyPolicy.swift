import Foundation
import Darwin

/// Classification used by the MobileGestalt boot-safety gate.
///
/// `identity` keys describe *what device the system thinks it is*. Writing
/// them can make boot-time drivers load for hardware that is not present.
/// `bootCapability` keys are consumed by SpringBoard / backboardd / AI
/// daemons while the device starts. `runtime` keys affect a feature after
/// boot and keep their previous behavior.
enum GestaltBootKeyClass: String, Equatable, Codable {
    case runtime
    case bootCapability
    case identity
}

enum GestaltBootDenyReason: String, Equatable, Codable {
    /// Product type / board / CPU / regulatory model / artwork container.
    case identityKey
    /// A boot capability bit on a machine that is not in the verified matrix.
    case unverifiedCapability
}

enum GestaltBootDecision: Equatable {
    case allow
    case deny(GestaltBootDenyReason)
}

/// Pure, file-system-free boot-safety policy for every MobileGestalt write.
///
/// Rules:
/// - identity keys are never writable (no exception, no confirmation);
/// - a boot capability may be turned OFF, or left ON, but never newly enabled
///   unless the exact machine is in the verified matrix;
/// - runtime keys are allowed as before.
///
/// Fail-closed: an unknown capability key or an unknown machine never gets a
/// new capability enabled. This is the guard that prevents the iOS 18.5 /
/// 27.2.1 white-apple path where a capability bit makes a boot daemon take a
/// hardware path that does not exist.
enum GestaltBootSafetyPolicy {

    // MARK: - Canonical key literals
    //
    // Single source of truth shared with GestaltKeys / MGCacheDataLayout.
    // Keep the 22-character base64 alphabet byte-exact; a typo here would
    // classify an identity key as runtime and re-open the white-apple path.

    enum IdentityKey {
        static let artwork = "oPeik/9e8lQWMszEjbPzng"
        static let productType = "h9jDsbgj7xIVeIQ8S3/X3Q"
        static let boardConfig = "oYicEKzVTz4/CxxE05pEgQ"
        static let cpuType = "5pYKlGnYYBzGvAlIU8RjEQ"
        static let modelNumber = "97JDvERpVwO+GHtthIh7hA"

        static let all: Set<String> = [
            artwork, productType, boardConfig, cpuType, modelNumber,
        ]

        /// Subset that actually changes what hardware the system boots as.
        /// `modelNumber` is regulatory metadata (not read by boot drivers),
        /// so it stays writable through the verified region path while the
        /// field editor still protects it.
        static let bootCritical: Set<String> = [
            artwork, productType, boardConfig, cpuType,
        ]
    }

    enum CapabilityKey {
        // Dynamic Island
        static let dynamicIsland = "YlEtTtHlNesRBMal1CqRaA"

        // Always-On Display family
        static let aod = "2OOJf1VhaM7NxfRok3HbWQ"
        static let aodTime = "j8/Omm6s1lsmTDFsXjsBfA"
        static let aodVibrancy = "ykpu7qyhqFweVMKtxNylWA"
        static let aodHighLuminance = "7brdL5xrEUWnlF9C0kdg5A"
        static let aodFlipbook = "aoJSd/MXk7M40NgXTM6x+g"
        static let aodFlipbookCount = "qqrspu7CpuPdZwSDxNY+Fg"

        // Liquid Glass renderer (iOS 26+)
        static let liquidGlassLowPower = "SAGvsp6O6kAQ4fEfDJpC4Q"

        // Boot-time peripherals / charging
        static let bootChime = "QHxt+hGLaBPbQJbXiUJX3w"
        static let chargeLimit = "37NVydb//GP/GrhuTN+exg"

        // Stage Manager / device class / external display
        static let stageManager = "qeaj75wk3HF4DwQ8qbIi7g"
        static let ipadApps = "9MZ5AdH43csAUajl/dU+IQ"
        static let displayPort = "CoWnN4xo783YGn4wLrUatA"

        // Apple Intelligence family
        static let appIntelligence = "A62OafQ85EJAiiqKn4agtg"
        static let audioIntelligence = "rb2tKZxlj0Gm2tBmUQSLqQ"
        static let photosCleanUp = "XNCjqOupLM/S8fNyxRNQTA"
        static let handwritingSynthesis = "YgYIIViDt1kgzyIsIV61vA"
        static let personalTranslator = "M1n2sAqf33NAOgZRGxQYBA"
        static let siriHub = "waGD2UTpntjbDXD1r3oALQ"
        static let onDeviceSiri = "O/7gbXWA5X2IRPVtDRU+bw"
        static let modelPruning = "m4xs4mhvxnAopYrApoLDMw"
        static let alwaysListening = "TusANsf9Lfe3P/9fIXXSrQ"
        static let siriOnDevice = "K/R1GfGfCkXvEhaPS2Vrng"

        // Internal / developer flags can change boot assertions.
        static let internalInstall = "EqrsVvjcYDdxHBiQmGhAWw"
        static let internalBuild = "LBJfwOEzExRxzlAnSuI7eg"
        static let internalSettings = "Oji6HRoPi7rH7HPdWVakuw"
        static let srd = "XYlJKKkj2hztRP1NWWnhlw"

        static let all: Set<String> = [
            dynamicIsland,
            aod, aodTime, aodVibrancy, aodHighLuminance, aodFlipbook, aodFlipbookCount,
            liquidGlassLowPower,
            bootChime, chargeLimit,
            stageManager, ipadApps, displayPort,
            appIntelligence, audioIntelligence, photosCleanUp,
            handwritingSynthesis, personalTranslator,
            siriHub, onDeviceSiri, modelPruning, alwaysListening, siriOnDevice,
            internalInstall, internalBuild, internalSettings, srd,
        ]
    }

    // MARK: - Classification

    static func classify(_ key: String) -> GestaltBootKeyClass {
        if IdentityKey.bootCritical.contains(key) { return .identity }
        if CapabilityKey.all.contains(key) { return .bootCapability }
        return .runtime
    }

    // MARK: - Field editor blacklist

    static let siriModeKey = "a3n5T9sFtlyQ74NEp9ESxg"
    static let deviceClassKey = "+3Uf0Pm5F8Xy7Onyvko0vA"

    /// iPadOS / Medusa CacheExtra keys other than the classified Stage Manager
    /// bit. Erosion issue #106 documents infinite respring loops for these.
    static let iPadOSExtraKeys: Set<String> = [
        "uKc7FPnEO++lVhHWHFlGbQ",
        "mG0AnH/Vy1veoqoLRAIgTA",
        "UCG5MkVahJxG1YULbbd5Bg",
        "ZYqko/XM5zD3XBfN5RmaXA",
        "nVh/gwNpy7Jv1NOk00CMrw",
    ]

    /// RF calibration keys (WSKU, antenna SKU, baseband SKU) and non-cache
    /// keys that trip iOS 27's boot-time cache validation when injected.
    static let radioAndNonCacheKeys: Set<String> = [
        "gD8SNRcHQeIxCAvsp+2vjA",
        "sFTm4FEVKVfdZ0ChdwQY1g",
        "91LyMcx4z1w3SGVeqteMnA",
        "zHeENZu+wbg7PUprwNwBWg", // non-cache RegionInfo (field/import only)
        "0L5PkT61qoH1b/B1USWqjQ",
    ]

    static let hardFieldDeniedKeys: Set<String> = Set([
        siriModeKey,
        deviceClassKey,
        CapabilityKey.internalInstall,
        CapabilityKey.internalBuild,
        CapabilityKey.internalSettings,
        CapabilityKey.srd,
    ])
        .union(iPadOSExtraKeys)

    /// Literal CacheData slot keys that must never be injected or edited as
    /// CacheExtra values. Boot-capability slots are handled by `decide` below.
    static let cacheDataSlotOnlyKeys: Set<String> = [
        "iyfxmLogGVIaH7aEgqwcIA", "4snMZS8LJkSctKypt2m+xA", "hiHut/WR+B9Lx/vd0WyeNg",
        "aVL5GE3tx0LSCI/ErfrJGA", "X6NGcYcvHmbqlR8hLXASJA", "/EVOCjM/Nmb2roP5ebtEFA",
        "gQDt76Te0SPw7N8oTLrBFw", "4fh9efw4o1yaFqkXNCXoeA", "HCzWusHQwZDea6nNhaKndw",
        "6IejgN+1Fmu5/QrZFOIeNw", "yhHcB0iH0d1XzPO/CFd3ow", "CwvKxM2cEogD3p+HYgaW0Q",
        "cT44WE1EohiwRzhsZ8xEsw", "yZf3GTRMGTuwSV/lD7Cagw", "P4ZJVy/zYuLy4ejRKP+0DA",
        "bGUN8lS6sYzy3xhePubp8A", "Bim3FC83Te8QX1kfSpqYKQ", "dI30ovtFUIeLioNQKDMbGQ",
        "m9ORTKMgu9A+zF+A61Zz5A", "Lcu6Zck+C/+AMO8qULacDw", "JkZlE8z9YwHjE1hnbMhcgA",
        "SjQQ07G8UacM7E69G7dPbg", "YlK+0xmxNWhNn/+r8SM8kA", "1eBwtCIwbIDdC80wiyzfow",
        "lyJZrSDc8J8eQ5Zb7A1Rvw", "V9pLLbPQhyb75bbdTioZVw", "green-tea", "not-green-tea", "wapi",
    ]

    /// Hard identity / corruption blacklist for presets and baseline restore.
    static func isProtectedFieldKey(_ key: String) -> Bool {
        IdentityKey.all.contains(key)
            || classify(key) == .identity
            || hardFieldDeniedKeys.contains(key)
            || key == "gD8SNRcHQeIxCAvsp+2vjA"
            || key == "sFTm4FEVKVfdZ0ChdwQY1g"
            || key == "91LyMcx4z1w3SGVeqteMnA"
    }

    /// Complete field-editor write deny set (adds non-cache keys, CacheData
    /// slot literals and `hardFieldDeniedKeys`). Ordinary runtime keys stay
    /// editable when the key already exists and its type is preserved.
    static func isFieldEditorBlockedKey(_ key: String) -> Bool {
        isProtectedFieldKey(key)
            || cacheDataSlotOnlyKeys.contains(key)
            || key == "zHeENZu+wbg7PUprwNwBWg"
            || key == "0L5PkT61qoH1b/B1USWqjQ"
    }

    /// Field-editor removal policy: identity, boot capabilities, region
    /// triplet keys and dangerous/non-cache keys may never be deleted here.
    /// Only ordinary runtime leftovers may be removed (UI still confirms).
    static func canRemoveFieldKey(_ key: String) -> Bool {
        guard !isFieldEditorBlockedKey(key), classify(key) == .runtime else { return false }
        let regionKeys: Set<String> = [
            "h63QSdBCiT/z0WU6rdQv6Q", // country / regionCode
            "zHeENZu+wbg7PUprwNwBWg", // regionInfo
            "yK+xavymRGZ3xWc1tb8XDg", // legacyRegionInfo (RegionInfoFromSysconfig)
            "97JDvERpVwO+GHtthIh7hA", // modelNumber
        ]
        return !regionKeys.contains(key)
    }

    /// Pure field-editor value decision. New keys (`exists == false`) and
    /// protected/blacklisted keys are denied; boot capabilities go through
    /// `decide` with a real Boolean direction; runtime keys use value rules.
    static func decideFieldEdit(
        key: String,
        exists: Bool,
        currentValue: Bool?,
        requested: Bool,
        valueIsBoolean: Bool,
        machine: String,
        osMajor: Int
    ) -> GestaltBootDecision {
        guard exists else { return .deny(.unverifiedCapability) }
        if isProtectedFieldKey(key) || isFieldEditorBlockedKey(key) {
            return .deny(.identityKey)
        }
        switch classify(key) {
        case .identity:
            return .deny(.identityKey)
        case .bootCapability:
            guard valueIsBoolean else { return .deny(.unverifiedCapability) }
            return decide(
                key: key, machine: machine, osMajor: osMajor,
                currentValue: currentValue, requested: requested
            )
        case .runtime:
            return .allow
        }
    }

    // MARK: - Decisions

    /// Decision for a boolean toggle (preset engine / CacheData slot).
    ///
    /// `currentValue` is the value read from CacheExtra or the CacheData slot
    /// before the write; it may already be polluted by an older tool. An ON
    /// value is only kept ON when the capability is verified for this exact
    /// machine and OS — dirty `currentValue == true` is never treated as proof
    /// of native support. Turning OFF is always allowed.
    static func decide(
        key: String,
        machine: String,
        osMajor: Int,
        currentValue: Bool?,
        requested: Bool
    ) -> GestaltBootDecision {
        switch classify(key) {
        case .identity:
            return .deny(.identityKey)
        case .runtime:
            return isProtectedFieldKey(key) && isFieldEditorBlockedKey(key)
                ? .deny(.identityKey) : .allow
        case .bootCapability:
            if hardFieldDeniedKeys.contains(key) {
                return !requested && currentValue == true ? .allow : .deny(.unverifiedCapability)
            }
            if !requested { return .allow }
            return isVerifiedCapability(key, machine: machine, osMajor: osMajor)
                ? .allow : .deny(.unverifiedCapability)
        }
    }

    /// Decision for a non-boolean value write (field editor, region service).
    /// Identity keys are never writable; capability slots are boolean-only,
    /// so changing their shape is refused as well.
    static func decideValueWrite(key: String) -> GestaltBootDecision {
        if hardFieldDeniedKeys.contains(key) || isProtectedFieldKey(key) {
            return .deny(.identityKey)
        }
        switch classify(key) {
        case .identity: return .deny(.identityKey)
        case .bootCapability: return .deny(.unverifiedCapability)
        case .runtime: return .allow
        }
    }

    // MARK: - Verified capability matrix
    //
    // Conservative by design: only machines that ship the capability natively
    // may enable it from a false slot. Unknown machines fail closed. Devices
    // already in the wrong state can always turn the bit OFF (recovery).

    private static let aodMachines: Set<String> = [
        "iPhone15,2", "iPhone15,3",   // iPhone 14 Pro / Pro Max
        "iPhone16,1", "iPhone16,2",   // iPhone 15 Pro / Pro Max
        "iPhone17,1", "iPhone17,2",   // iPhone 16 Pro / Pro Max
        "iPhone18,1", "iPhone18,2",   // iPhone 17 Pro / Pro Max
        "iPhone18,4",                 // iPhone Air
    ]

    private static let aiMachines: Set<String> = [
        "iPhone16,1", "iPhone16,2",   // iPhone 15 Pro / Pro Max
        "iPhone17,1", "iPhone17,2",   // iPhone 16 Pro / Pro Max
        "iPhone17,3", "iPhone17,4",   // iPhone 16 / 16 Plus
        "iPhone17,5",                 // iPhone 16e
        "iPhone18,1", "iPhone18,2",   // iPhone 17 Pro / Pro Max
        "iPhone18,3", "iPhone18,4",   // iPhone 17 / Air
        "iPhone18,5",                 // iPhone 17e
        "iPad16,3", "iPad16,4",       // iPad Pro 11" M4
    ]

    private static let aiKeys: Set<String> = [
        CapabilityKey.appIntelligence,
        CapabilityKey.audioIntelligence,
        CapabilityKey.photosCleanUp,
        CapabilityKey.handwritingSynthesis,
        CapabilityKey.personalTranslator,
        CapabilityKey.siriHub,
        CapabilityKey.onDeviceSiri,
        CapabilityKey.modelPruning,
        CapabilityKey.alwaysListening,
        CapabilityKey.siriOnDevice,
    ]

    private static let aodKeys: Set<String> = [
        CapabilityKey.aod,
        CapabilityKey.aodTime,
        CapabilityKey.aodVibrancy,
        CapabilityKey.aodHighLuminance,
        CapabilityKey.aodFlipbook,
        CapabilityKey.aodFlipbookCount,
    ]

    private static func isVerifiedCapability(
        _ key: String,
        machine: String,
        osMajor: Int
    ) -> Bool {
        let family = machineFamily(machine)
        let isPhone = machine.hasPrefix("iPhone")
        let isPad = machine.hasPrefix("iPad")

        if key == CapabilityKey.dynamicIsland {
            // Every iPhone from the iPhone 14 Pro generation onward.
            return isPhone && (family ?? 0) >= 15
        }
        if aodKeys.contains(key) {
            return aodMachines.contains(machine)
        }
        if key == CapabilityKey.liquidGlassLowPower {
            // Renderer capability: no production machine matrix has been
            // verified yet, so a newly enabled bit stays fail-closed.
            return false
        }
        if aiKeys.contains(key) {
            return aiMachines.contains(machine) && osMajor >= 18
        }
        if key == CapabilityKey.stageManager {
            // M1-era iPad families and later.
            return isPad && (family ?? 0) >= 13
        }
        if key == CapabilityKey.chargeLimit {
            // 80% charge limit shipped with iPhone 15 and later.
            if !isPhone { return false }
            guard let family else { return false }
            if family >= 16 { return true }
            return machine == "iPhone15,4" || machine == "iPhone15,5"
        }
        // Boot chime, iPad-apps class switching, external display and the
        // internal/developer flags remain fail-closed: their boot impact is
        // not verified on any production machine.
        return false
    }

    private static func machineFamily(_ machine: String) -> Int? {
        var digits = ""
        var seenDigit = false
        for character in machine {
            if character.isNumber {
                seenDigit = true
                digits.append(character)
            } else if seenDigit {
                break
            }
        }
        return Int(digits)
    }
}

// MARK: - Raw editor path guard

/// Path guard for the generic Hex / Plist editors and file manager. Returns
/// localization keys of refusal reasons (`nil` when the target is allowed).
/// Both the lexical `/var`-normalized spelling and the symlink-resolved
/// canonical path are checked, so `..` and symlink escapes cannot bypass the
/// SystemGroup / prefix rules. Known protected inodes are also refused so a
/// hard-link alias cannot be edited in place.
enum FileEditSafetyPolicy {
    private struct DeviceInode: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    private static let registryLock = NSLock()
    private static var additionalProtectedPaths: Set<String> = []
    private static var additionalProtectedPrefixes: Set<String> = []
    private static var protectedInodes: Set<DeviceInode> = []

    /// Registers live MG cache paths (and optional directory prefixes) plus
    /// their current `(st_dev, st_ino)` identities for hard-link protection.
    static func registerAdditionalProtectedPaths(_ paths: [String]) {
        registryLock.lock()
        defer { registryLock.unlock() }
        for raw in paths {
            let canonical = canonicalizedPath(raw)
            additionalProtectedPaths.insert(canonical.lowercased())
            additionalProtectedPaths.insert(normalizedLexical(canonical).lowercased())
            var info = stat()
            if stat(canonical, &info) == 0 || stat(raw, &info) == 0 {
                protectedInodes.insert(DeviceInode(device: UInt64(info.st_dev), inode: UInt64(info.st_ino)))
                if (info.st_mode & S_IFMT) == S_IFDIR {
                    additionalProtectedPrefixes.insert(canonical.lowercased())
                }
            }
        }
    }

    static func isProtectedInode(device: UInt64, inode: UInt64) -> Bool {
        registryLock.lock()
        defer { registryLock.unlock() }
        return protectedInodes.contains(DeviceInode(device: device, inode: inode))
    }

    /// Resolves existing ancestors via `realpath(3)`, folds `.` and `..`,
    /// maps `/var` to `/private/var` and strips trailing slashes. Never empty.
    static func canonicalizedPath(_ rawPath: String) -> String {
        guard !rawPath.isEmpty, rawPath.count <= 8192, !rawPath.contains("\0") else {
            return "/"
        }
        if let direct = realpathAlloc(rawPath) {
            return tidyCanonical(direct)
        }
        // Incremental component walk: resolve each existing prefix via realpath
        // immediately (so a subsequent `..` refers to the symlink's physical
        // parent), and fold `..` over non-existent prefixes without relying on
        // NSString.deletingLastPathComponent on `..` tails. Bounded depth.
        var parts: [String] = []
        var steps = 0
        for raw in rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            steps += 1
            guard steps <= 1024 else { break }
            if raw.isEmpty || raw == "." { continue }
            if raw == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(raw)
            let candidate = "/" + parts.joined(separator: "/")
            if let real = realpathAlloc(candidate) {
                parts = real.split(separator: "/").map(String.init)
            }
        }
        return tidyCanonical("/" + parts.joined(separator: "/"))
    }

    /// Refuses container roots, container structure directories, system
    /// Library roots and 3106's own backup directories. Ordinary files inside
    /// `Documents` (e.g. `.../Documents/config.plist`) return `nil`.
    static func protectedContainerFolderReason(for rawPath: String) -> String? {
        let candidates = [rawPath, canonicalizedPath(rawPath)]
        for candidate in candidates {
            let p = normalizedLexical(candidate).lowercased()
            let components = p.split(separator: "/").map(String.init)

            // App / shared container roots: .../<kind>/<UUID>
            if containerRootKind(components) != nil {
                return "filereplace.blocked.container_root"
            }

            if let docsIndex = components.lastIndex(of: "documents") {
                let tail = Array(components[docsIndex...])
                let isAppContainerDoc = components.contains("application") || components.contains("containers")
                if isAppContainerDoc && tail == ["documents"] {
                    return "filereplace.blocked.container_structure"
                }
            }
            for i in components.indices where components[i] == "library" {
                let tail = Array(components[i...])
                if tail == ["library"] || tail == ["library", "preferences"] {
                    return "filereplace.blocked.container_structure"
                }
            }

            let systemRoots = [
                "/private/var/mobile/library",
                "/private/var/mobile/library/preferences",
                "/private/var/mobile/containers/data/application",
                "/private/var/mobile/containers/shared/appgroup",
            ]
            if systemRoots.contains(p) {
                return "filereplace.blocked.prefix"
            }

            if p.contains("/3106/backups")
                || p.hasSuffix("/3106/backups")
                || p.contains("/3106/fullbackups")
                || p.contains("/library/application support/3106") {
                return "filereplace.blocked.backup_directory"
            }
        }
        return nil
    }

    /// Optional convenience for system-file writers: same guard as raw editors.
    static func blockedSystemWriteReason(for rawPath: String) -> String? {
        blockedReason(for: rawPath) ?? protectedContainerFolderReason(for: rawPath)
    }

    static func blockedReason(for rawPath: String) -> String? {
        let canonical = canonicalizedPath(rawPath)
        let lexical = normalizedLexical(rawPath)
        for candidate in [lexical, canonical] {
            let path = candidate.lowercased()
            let systemGroup = "/private/var/containers/shared/systemgroup"
            if path == systemGroup || path.hasPrefix(systemGroup + "/") {
                return "filereplace.blocked.prefix"
            }

            let blockedNames: Set<String> = [
                "com.apple.mobilegestalt.plist",
                "cloudconfigurationdetails.plist",
                "shareddeviceconfiguration.plist",
                "iomobilegraphicsfamily.plist",
                "keychain-2.db",
                "truststore.sqlite3",
            ]
            if blockedNames.contains((path as NSString).lastPathComponent) {
                return "filereplace.blocked.file_name"
            }

            let blockedPrefixes = [
                "/system", "/private/preboot", "/usr", "/bin", "/sbin", "/dev",
                "/private/var/keychains", "/private/var/db", "/private/var/mobileasset",
            ]
            for prefix in blockedPrefixes
            where path == prefix || path.hasPrefix(prefix + "/") {
                return "filereplace.blocked.prefix"
            }

            let criticalFiles = [
                "/private/var/mobile/library/preferences/com.apple.springboard.plist",
                "/private/var/mobile/library/preferences/com.apple.backboardd.plist",
            ]
            if criticalFiles.contains(path) {
                return "filereplace.blocked.file_name"
            }

            registryLock.lock()
            let exactPaths = additionalProtectedPaths
            let prefixes = additionalProtectedPrefixes
            registryLock.unlock()
            if exactPaths.contains(path) {
                return "filereplace.blocked.file_name"
            }
            for prefix in prefixes where path.hasPrefix(prefix + "/") {
                return "filereplace.blocked.prefix"
            }

            var info = stat()
            if stat(candidate, &info) == 0 {
                if isProtectedInode(device: UInt64(info.st_dev), inode: UInt64(info.st_ino)) {
                    return "filereplace.blocked.file_name"
                }
            }
        }
        return protectedContainerFolderReason(for: rawPath)
    }

    // MARK: - Path internals

    private static func realpathAlloc(_ path: String) -> String? {
        guard let resolved = path.withCString({ realpath($0, nil) }) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func normalizedLexical(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        if p.isEmpty { p = "/" }
        if !p.hasPrefix("/") {
            p = "/" + p
        }
        // Fold `..` manually as NSString.standardizingPath does not resolve
        // above an unresolved non-existent component on every platform.
        var parts: [String] = []
        for part in p.split(separator: "/").map(String.init) {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(part)
        }
        p = "/" + parts.joined(separator: "/")
        if p == "/var" || p.hasPrefix("/var/") { p = "/private" + p }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p.isEmpty ? "/" : p
    }

    private static func tidyCanonical(_ path: String) -> String {
        let n = normalizedLexical(path)
        return n.isEmpty ? "/" : n
    }

    private static func containerRootKind(_ components: [String]) -> String? {
        guard let last = components.last, UUID(uuidString: last) != nil else { return nil }
        let parent = components.count >= 2 ? components[components.count - 2] : ""
        let grand = components.count >= 3 ? components[components.count - 3] : ""
        if (parent == "application" || parent == "appgroup") &&
            (grand == "data" || grand == "shared" || grand == "bundle") {
            return parent
        }
        return nil
    }
}

// MARK: - Physical hardware identity rescue (pure policy)

/// Computes the safe 4-key hardware identity restoration set from independent
/// physical sources (`sysctl hw.machine`, libirecovery board/CPU tables, and a
/// baseline snapshot cross-checked against them). Never trusts a `.original`
/// snapshot whose `ProductType` disagrees with physical `hw.machine`, and never
/// touches `CacheUUID` / `CacheVersion` / `CacheData`.
enum GestaltPhysicalIdentityPolicy {
    static let identityKeys: Set<String> = [
        GestaltBootSafetyPolicy.IdentityKey.productType,
        GestaltBootSafetyPolicy.IdentityKey.boardConfig,
        GestaltBootSafetyPolicy.IdentityKey.cpuType,
        GestaltBootSafetyPolicy.IdentityKey.modelNumber,
    ]

    private static let physicalBoards: [String: String] = [
        "iPhone12,1":"N104AP", "iPhone12,3":"D421AP", "iPhone12,5":"D431AP", "iPhone12,8":"D79AP",
        "iPhone13,1":"D52GAP", "iPhone13,2":"D53GAP", "iPhone13,3":"D53PAP", "iPhone13,4":"D54PAP",
        "iPhone14,2":"D63AP", "iPhone14,3":"D64AP", "iPhone14,4":"D16AP", "iPhone14,5":"D17AP",
        "iPhone14,6":"D49AP", "iPhone14,7":"D27AP", "iPhone14,8":"D28AP",
        "iPhone15,2":"D73AP", "iPhone15,3":"D74AP", "iPhone15,4":"D37AP", "iPhone15,5":"D38AP",
        "iPhone16,1":"D83AP", "iPhone16,2":"D84AP",
        "iPhone17,1":"D93AP", "iPhone17,2":"D94AP", "iPhone17,3":"D47AP", "iPhone17,4":"D48AP", "iPhone17,5":"V59AP",
        "iPhone18,1":"V53AP", "iPhone18,2":"V54AP", "iPhone18,3":"V57AP", "iPhone18,4":"D23AP", "iPhone18,5":"V159AP",
        "iPhone19,2":"V63AP", "iPhone19,3":"V64AP", "iPhone19,4":"V68AP", "iPhone19,7":"V64SAP",
        "iPad8,1":"J317AP", "iPad8,2":"J317XAP", "iPad8,3":"J318AP", "iPad8,4":"J318XAP",
        "iPad8,5":"J320AP", "iPad8,6":"J320XAP", "iPad8,7":"J321AP", "iPad8,8":"J321XAP",
        "iPad8,9":"J417AP", "iPad8,10":"J418AP", "iPad8,11":"J420AP", "iPad8,12":"J421AP",
        "iPad11,1":"J210AP", "iPad11,2":"J211AP", "iPad11,3":"J217AP", "iPad11,4":"J218AP",
        "iPad11,6":"J171AAP", "iPad11,7":"J172AAP",
        "iPad12,1":"J181AP", "iPad12,2":"J182AP",
        "iPad13,1":"J307AP", "iPad13,2":"J308AP", "iPad13,18":"J271AP", "iPad13,19":"J272AP",
        "iPad13,4":"J517AP", "iPad13,5":"J517XAP", "iPad13,6":"J518AP", "iPad13,7":"J518XAP",
        "iPad13,8":"J522AP", "iPad13,9":"J522XAP", "iPad13,10":"J523AP", "iPad13,11":"J523XAP",
        "iPad13,16":"J407AP", "iPad13,17":"J408AP",
        "iPad14,1":"J310AP", "iPad14,2":"J311AP",
        "iPad14,3":"J617AP", "iPad14,4":"J618AP", "iPad14,5":"J620AP", "iPad14,6":"J621AP",
        "iPad14,8":"J507AP", "iPad14,9":"J508AP", "iPad14,10":"J537AP", "iPad14,11":"J538AP",
        "iPad15,3":"J607AP", "iPad15,4":"J608AP", "iPad15,5":"J637AP", "iPad15,6":"J638AP",
        "iPad15,7":"J481AP", "iPad15,8":"J482AP",
        "iPad16,1":"J410AP", "iPad16,2":"J411AP", "iPad16,3":"J717AP", "iPad16,4":"J718AP",
        "iPad16,5":"J720AP", "iPad16,6":"J721AP", "iPad16,8":"J707AP", "iPad16,9":"J708AP",
        "iPad16,10":"J737AP", "iPad16,11":"J738AP",
        "iPad17,1":"J817AP", "iPad17,2":"J818AP", "iPad17,3":"J820AP", "iPad17,4":"J821AP",
        "iPad19,1":"J510AP", "iPad19,2":"J511AP",
    ]

    static func physicalBoard(for machine: String, sysctlModel: String? = nil) -> String? {
        if let known = physicalBoards[machine] { return known }
        if let model = sysctlModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           model.hasSuffix("AP"), model.count >= 4, model.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return model
        }
        return nil
    }

    static func physicalCPU(for machine: String) -> String? {
        let digits = machine.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        let family = Int(digits)
        if machine.hasPrefix("iPhone") {
            switch family {
            case 12: return "t8030"
            case 13: return "t8101"
            case 14: return "t8110"
            case 15: return "t8120"
            case 16: return "t8130"
            case 17: return "t8140"
            case 18: return "t8150"
            case 19: return "t8160"
            default: return nil
            }
        }
        if machine.hasPrefix("iPad") {
            switch family {
            case 8: return "t8027"
            case 11: return "t8020"
            case 12: return "t8030"
            case 13: return ["iPad13,1", "iPad13,2", "iPad13,18", "iPad13,19"].contains(machine) ? "t8101" : "t8103"
            case 14: return ["iPad14,1", "iPad14,2"].contains(machine) ? "t8110" : "t8112"
            case 15: return ["iPad15,7", "iPad15,8"].contains(machine) ? "t8120" : "t8122"
            case 16: return ["iPad16,1", "iPad16,2"].contains(machine) ? "t8130" : "t8132"
            case 17: return "t8142"
            case 19: return "t8160"
            default: return nil
            }
        }
        return nil
    }

    /// Returns values to write and the root with ONLY the 4 identity keys in
    /// `CacheExtra` replaced. Preserves current `CacheUUID`, `CacheVersion`
    /// and `CacheData` byte-for-byte. Baseline values are used for `ModelNumber`
    /// (and missing board/CPU) only when baseline `ProductType` matches physical
    /// `hw.machine` and its board does not contradict the physical board.
    static func prepareIdentityRestore(
        currentRoot: [String: Any],
        physicalProduct: String,
        physicalBoard: String?,
        physicalCPU: String?,
        trustedBaselineRoot: [String: Any]?
    ) -> (root: [String: Any], values: [String: String])? {
        guard !physicalProduct.isEmpty, var extra = currentRoot["CacheExtra"] as? [String: Any] else {
            return nil
        }
        let baselineExtra = trustedBaselineRoot?["CacheExtra"] as? [String: Any]
        let baselineMatches: Bool = {
            guard let baselineExtra else { return false }
            guard (baselineExtra[GestaltBootSafetyPolicy.IdentityKey.productType] as? String) == physicalProduct else {
                return false
            }
            if let physicalBoard,
               let baselineBoard = baselineExtra[GestaltBootSafetyPolicy.IdentityKey.boardConfig] as? String {
                return baselineBoard == physicalBoard
            }
            return true
        }()

        let board = physicalBoard
            ?? (baselineMatches ? baselineExtra?[GestaltBootSafetyPolicy.IdentityKey.boardConfig] as? String : nil)
        let cpu = physicalCPU
            ?? (baselineMatches ? baselineExtra?[GestaltBootSafetyPolicy.IdentityKey.cpuType] as? String : nil)
        guard let board, !board.isEmpty, let cpu, !cpu.isEmpty else { return nil }

        var values: [String: String] = [
            GestaltBootSafetyPolicy.IdentityKey.productType: physicalProduct,
            GestaltBootSafetyPolicy.IdentityKey.boardConfig: board,
            GestaltBootSafetyPolicy.IdentityKey.cpuType: cpu,
        ]
        if baselineMatches,
           let model = baselineExtra?[GestaltBootSafetyPolicy.IdentityKey.modelNumber] as? String,
           model.range(of: "^A[0-9]{4}$", options: .regularExpression) != nil {
            values[GestaltBootSafetyPolicy.IdentityKey.modelNumber] = model
        }

        for (key, value) in values { extra[key] = value }
        var result = currentRoot
        result["CacheExtra"] = extra
        return (result, values)
    }
}

// MARK: - Restore compatibility

/// Result of checking a whole-file MobileGestalt backup against the running
/// system library before restoring it.
enum GestaltBackupCompatibilityResult: Equatable {
    case compatible
    case notAPlist
    case missingCacheUUID
    case cacheUUIDMismatch(String)
    case missingCacheData
    case cacheDataLengthMismatch(expected: Int, actual: Int)
}

/// Pure pre-restore check. A MobileGestalt cache is only accepted when its
/// `CacheUUID` matches the running `libMobileGestalt.dylib` and, when the
/// running layout exposes `CacheData`, its length matches exactly. Without
/// this check an OTA leaves a stale `.original` backup that would be written
/// over the current cache and rejected (or worse) at boot.
enum GestaltBackupCompatibility {
    static func check(
        plistData: Data,
        expectedUUID: String,
        expectedCacheDataLength: Int?
    ) -> GestaltBackupCompatibilityResult {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let root = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: &format
        ) as? [String: Any] else {
            return .notAPlist
        }
        guard let uuid = root["CacheUUID"] as? String else {
            return .missingCacheUUID
        }
        guard uuid.caseInsensitiveCompare(expectedUUID) == .orderedSame else {
            return .cacheUUIDMismatch(uuid)
        }
        guard let expectedCacheDataLength else { return .compatible }
        guard let cacheData = root["CacheData"] as? Data else {
            return .missingCacheData
        }
        guard cacheData.count == expectedCacheDataLength else {
            return .cacheDataLengthMismatch(
                expected: expectedCacheDataLength,
                actual: cacheData.count
            )
        }
        return .compatible
    }
}