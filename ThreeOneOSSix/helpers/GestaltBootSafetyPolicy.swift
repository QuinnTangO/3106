import Foundation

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

    /// Field-editor protection: boot identity keys, the artwork container and
    /// regulatory model metadata may not be edited or removed through the
    /// generic field editor.
    static func isProtectedFieldKey(_ key: String) -> Bool {
        IdentityKey.all.contains(key) || classify(key) == .identity
    }

    // MARK: - Decisions

    /// Decision for a boolean toggle (preset engine / CacheData slot).
    ///
    /// `currentValue` is the value read from CacheExtra or the CacheData slot
    /// before the write; `nil` means the value could not be resolved (invalid
    /// slot or absent key). Absent/invalid slots are fail-closed for enabling.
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
            return .allow
        case .bootCapability:
            // Turning a capability OFF is always recovery-safe, and leaving
            // an already-native capability ON is a no-op.
            if !requested { return .allow }
            if currentValue == true { return .allow }
            return isVerifiedCapability(key, machine: machine, osMajor: osMajor)
                ? .allow : .deny(.unverifiedCapability)
        }
    }

    /// Decision for a non-boolean value write (field editor, region service).
    /// Identity keys are never writable; capability slots are boolean-only,
    /// so changing their shape is refused as well.
    static func decideValueWrite(key: String) -> GestaltBootDecision {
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

/// Path guard for the generic Hex / Plist editors. MobileGestalt and the
/// configuration-profile plists have dedicated audited pipelines; the raw
/// editors must never bypass them (a one-byte edit to the MG cache is a
/// white-apple path). Returns the localization key of the refusal reason.
enum FileEditSafetyPolicy {
    static func blockedReason(for rawPath: String) -> String? {
        var path = (rawPath as NSString).standardizingPath.lowercased()
        if path == "/var" || path.hasPrefix("/var/") {
            path = "/private" + path
        }

        let systemGroup = "/private/var/containers/shared/systemgroup"
        if path == systemGroup || path.hasPrefix(systemGroup + "/") {
            return "filereplace.blocked.prefix"
        }

        let blockedNames: Set<String> = [
            "com.apple.mobilegestalt.plist",
            "cloudconfigurationdetails.plist",
            "shareddeviceconfiguration.plist",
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
        return nil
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