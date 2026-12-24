import Foundation
import Darwin

struct MobileGestaltState: Equatable {
    var deviceName: String
    var deviceSubtype: Int
    var productType: String
    var dynamicIsland: Bool
    var alwaysOnDisplay: Bool
    var aodVibrancy: Bool
    var chargeLimit: Bool
    var bootChime: Bool
}

enum MobileGestaltError: Error, Equatable {
    case unavailable
    case unreadable
    case invalidPlist
    case missingCacheExtra
    case invalidValue
    case backupRequired
    case backupIncompatible
    case bootSafetyBlocked
    case physicalIdentityUnavailable
}

extension MobileGestaltError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unavailable: return "MobileGestalt cache is unavailable."
        case .unreadable: return "Could not read the MobileGestalt cache."
        case .invalidPlist: return "The MobileGestalt cache is not a valid plist."
        case .missingCacheExtra: return "The MobileGestalt cache has no CacheExtra dictionary."
        case .invalidValue: return "One of the values is invalid."
        case .backupRequired: return "A valid backup is required before restoring."
        case .backupIncompatible: return "The backup belongs to a different system version."
        case .bootSafetyBlocked: return "This write path is disabled by the boot-safety policy."
        case .physicalIdentityUnavailable: return "gestalt.identity.rescue_unavailable"
        }
    }

    var localizationKey: String {
        switch self {
        case .unavailable: return "gestalt.error.unavailable"
        case .unreadable: return "gestalt.error.unreadable"
        case .invalidPlist: return "gestalt.error.invalid"
        case .missingCacheExtra: return "gestalt.error.cache_extra"
        case .invalidValue: return "gestalt.error.value"
        case .backupRequired: return "gestalt.error.backup"
        case .backupIncompatible: return "gestalt.error.backup_incompatible"
        case .bootSafetyBlocked: return "gestalt.error.boot_blocked"
        case .physicalIdentityUnavailable: return "gestalt.identity.rescue_unavailable"
        }
    }
}

/// Reads and writes only the safe MobileGestalt subset. Every write goes
/// through BackupCenter + VerifiedFileWriter, so the original cache and the
/// pre-write version are always preserved.
enum MobileGestaltService {
    static let gestaltPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"

    private static let cacheExtraKey = "CacheExtra"
    private static let artworkKey = "oPeik/9e8lQWMszEjbPzng"
    private static let productTypeKey = "h9jDsbgj7xIVeIQ8S3/X3Q"
    private static let islandKey = "YlEtTtHlNesRBMal1CqRaA"
    private static let aodKey = "2OOJf1VhaM7NxfRok3HbWQ"
    private static let aodTimeKey = "j8/Omm6s1lsmTDFsXjsBfA"
    private static let aodVibrancyKey = "ykpu7qyhqFweVMKtxNylWA"
    private static let chargeLimitKey = "37NVydb//GP/GrhuTN+exg"
    private static let bootChimeKey = "QHxt+hGLaBPbQJbXiUJX3w"
    private static let subtypeKey = "ArtworkDeviceSubType"
    private static let artworkNameKey = "ArtworkDeviceProductDescription"

    /// The legacy safe-subset editor writes invented CacheExtra keys and the
    /// display subtype — both are boot-loop primitives. It is no longer
    /// reachable from the UI and is hard-disabled in release builds; Debug
    /// keeps it for local inspection only.
    private static var legacyEditorAllowed: Bool {
#if DEBUG
        return true
#else
        return false
#endif
    }

    static func load() throws -> MobileGestaltState {
        let root = try readRoot()
        guard let cacheExtra = root[cacheExtraKey] as? [String: Any] else {
            throw MobileGestaltError.missingCacheExtra
        }
        let artwork = cacheExtra[artworkKey] as? [String: Any] ?? [:]
        return MobileGestaltState(
            deviceName: artwork[artworkNameKey] as? String ?? "",
            deviceSubtype: artwork[subtypeKey] as? Int ?? 0,
            productType: cacheExtra[productTypeKey] as? String ?? "",
            dynamicIsland: isEnabled(cacheExtra[islandKey]),
            alwaysOnDisplay: isEnabled(cacheExtra[aodKey]),
            aodVibrancy: isEnabled(cacheExtra[aodVibrancyKey]),
            chargeLimit: isEnabled(cacheExtra[chargeLimitKey]),
            bootChime: isEnabled(cacheExtra[bootChimeKey])
        )
    }

    static func apply(_ state: MobileGestaltState) throws {
        guard legacyEditorAllowed else {
            throw MobileGestaltError.bootSafetyBlocked
        }
        let path = gestaltPath
        let directory = (path as NSString).deletingLastPathComponent

        // Same exclusive lock as GestaltPlistIO users: this editor and the
        // preset/field/region editors RMW one shared cache file. The RMW runs
        // inside withGrant (spec D-05): the existence probe, the read and the
        // verified write are grant-covered, and a permission denial drops the
        // token cache and retries once — the retry body stays inside the
        // exclusive lock.
        try GestaltPlistIO.withExclusiveAccess {
            try SandboxAccess.withGrant(directory: directory, writable: true) {
                guard FileManager.default.fileExists(atPath: path) else {
                    throw MobileGestaltError.unavailable
                }
                var root = try readRoot()
                guard var cacheExtra = root[cacheExtraKey] as? [String: Any] else {
                    throw MobileGestaltError.missingCacheExtra
                }

                var artwork = cacheExtra[artworkKey] as? [String: Any] ?? [:]
                artwork[subtypeKey] = state.deviceSubtype
                if state.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    artwork.removeValue(forKey: artworkNameKey)
                } else {
                    artwork[artworkNameKey] = state.deviceName
                }
                cacheExtra[artworkKey] = artwork
                if state.productType.isEmpty {
                    cacheExtra.removeValue(forKey: productTypeKey)
                } else {
                    cacheExtra[productTypeKey] = state.productType
                }

                setFlag(&cacheExtra, key: islandKey, enabled: state.dynamicIsland)
                setFlag(&cacheExtra, key: aodKey, enabled: state.alwaysOnDisplay)
                setFlag(&cacheExtra, key: aodTimeKey, enabled: state.alwaysOnDisplay)
                setFlag(&cacheExtra, key: aodVibrancyKey, enabled: state.aodVibrancy)
                setFlag(&cacheExtra, key: chargeLimitKey, enabled: state.chargeLimit)
                setFlag(&cacheExtra, key: bootChimeKey, enabled: state.bootChime)

                root[cacheExtraKey] = cacheExtra

                let format = try readFormat()
                let data: Data
                do {
                    data = try PropertyListSerialization.data(
                        fromPropertyList: root,
                        format: format,
                        options: 0
                    )
                } catch {
                    throw MobileGestaltError.invalidPlist
                }
                guard !data.isEmpty else {
                    throw MobileGestaltError.invalidPlist
                }
                // Read back before writing: a malformed plist must never reach disk.
                guard (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) != nil else {
                    throw MobileGestaltError.invalidPlist
                }

                try VerifiedFileWriter.write(
                    data,
                    to: URL(fileURLWithPath: path),
                    feature: .gestalt,
                    reason: "MobileGestalt safe subset",
                    atomicReplace: false
                )
            }
        }
    }

    /// Idempotent startup/entry registration of MG restore validation and
    /// path/inode protection. Coordinator may call this at app launch; every
    /// GestaltPlistIO read/write also ensures it is installed.
    static func registerSafetyIntegrations() {
        _ = safetyIntegrationToken
    }

    private static let safetyIntegrationToken: Void = {
        FileEditSafetyPolicy.registerAdditionalProtectedPaths([gestaltPath])
        BackupCenter.preRestoreValidator = { record, data in
            try MobileGestaltService.validateWholeFileRestore(record: record, payloadData: data)
        }
    }()

    private static func sysctlStringValue(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func currentOSBuildString() -> String {
        sysctlStringValue("kern.osversion") ?? AppInfo.osBuild
    }

    /// Deep compatibility check for whole-file MG restores (`BackupCenter`).
    /// Requires running-library UUID + CacheData byteCount + CacheVersion +
    /// osBuild + physical ProductType/BoardConfig + slot/transition validity.
    static func validateWholeFileRestore(record: BackupRecord, payloadData: Data) throws {
        let path = gestaltPath
        let grant = ContainerStore.grantContainerAccess((path as NSString).deletingLastPathComponent)
        defer { if grant >= 0 { SandboxAccess.release(grant) } }

        guard let currentData = FileManager.default.contents(atPath: path),
              let currentRoot = try? PropertyListSerialization.propertyList(from: currentData, options: [], format: nil) as? [String: Any],
              let payloadRoot = try? PropertyListSerialization.propertyList(from: payloadData, options: [], format: nil) as? [String: Any],
              case .success(let layout) = MGCacheDataCoordinator.shared.libraryLayout() else {
            throw MobileGestaltError.backupIncompatible
        }
        guard record.osBuild.isEmpty || record.osBuild == currentOSBuildString(),
              GestaltBackupCompatibility.check(
                  plistData: payloadData, expectedUUID: layout.uuid,
                  expectedCacheDataLength: layout.byteCount
              ) == .compatible,
              let currentUUID = currentRoot["CacheUUID"] as? String,
              currentUUID.caseInsensitiveCompare(layout.uuid) == .orderedSame,
              let currentCache = currentRoot["CacheData"] as? Data,
              currentCache.count == layout.byteCount,
              BackupCenter.propertyListValuesEqual(payloadRoot["CacheVersion"], currentRoot["CacheVersion"]),
              case .success = layout.validatePlist(payloadRoot as NSDictionary),
              case .success = MGCacheDataCoordinator.shared.validateTransition(
                  from: currentRoot as NSDictionary, to: payloadRoot as NSDictionary, using: layout
              ) else {
            throw MobileGestaltError.backupIncompatible
        }

        let machine = gestaltDeviceMachine()
        let physicalBoard = GestaltPhysicalIdentityPolicy.physicalBoard(
            for: machine, sysctlModel: sysctlStringValue("hw.model")
        )
        if let extra = payloadRoot["CacheExtra"] as? [String: Any] {
            if let product = extra[productTypeKey] as? String, !machine.isEmpty, product != machine {
                throw MobileGestaltError.backupIncompatible
            }
            if let physicalBoard, let board = extra[IdentityKey.boardConfig] as? String, board != physicalBoard {
                throw MobileGestaltError.backupIncompatible
            }
        }
    }

    private typealias IdentityKey = GestaltBootSafetyPolicy.IdentityKey

    /// Pure-Gestalt diff restore against `.original` (never raw whole-file
    /// CacheData replacement):
    /// - verifies payload SHA-256, CacheUUID/CacheData length against running
    ///   layout, CacheVersion equality and record.osBuild;
    /// - rejects untrusted `.original` whose ProductType != physical hw.machine
    ///   (captured after spoofing) and switches to physical identity rescue;
    /// - overlays original values only for keys that existed in `.original`
    ///   onto CURRENT disk root (preserving current CacheUUID, CacheVersion and
    ///   CacheData bytes) and, when osBuild + CacheVersion match, removes extra
    ///   keys absent from `.original` to clean injected leftovers;
    /// - writes once through GestaltPlistIO.writeRoot and verifies SHA-256.
    static func restoreOriginal() throws {
        registerSafetyIntegrations()
        let path = gestaltPath
        let canonical = URL(fileURLWithPath: path).standardizedFileURL.path

        try GestaltPlistIO.withExclusiveAccess {
            let current = try GestaltPlistIO.readRootWithFormat()
            guard let record = BackupCenter.shared.records(feature: .gestalt).first(where: {
                $0.kind == .original && $0.targetPath == canonical
            }) else {
                throw MobileGestaltError.backupRequired
            }
            let payload = record.payloadURL(rootURL: BackupCenter.shared.rootURL)
            guard let data = try? Data(contentsOf: payload), !data.isEmpty,
                  BackupCenter.hashData(data) == record.sha256,
                  let snapshotRoot = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let snapshotExtra = snapshotRoot["CacheExtra"] as? [String: Any],
                  let currentExtra = current.root["CacheExtra"] as? [String: Any],
                  case .success(let layout) = MGCacheDataCoordinator.shared.libraryLayout() else {
                throw MobileGestaltError.backupRequired
            }

            let machine = gestaltDeviceMachine()
            // A snapshot taken while ProductType was spoofed is a "fake factory"
            // plist. Never trust its non-identity values; rescue physical
            // hardware identity instead (works even across OTA CacheUUID).
            guard (snapshotExtra[productTypeKey] as? String) == machine, !machine.isEmpty else {
                try applyPhysicalIdentityRescueLocked()
                return
            }

            guard record.osBuild.isEmpty || record.osBuild == currentOSBuildString(),
                  GestaltBackupCompatibility.check(
                      plistData: data, expectedUUID: layout.uuid,
                      expectedCacheDataLength: layout.byteCount
                  ) == .compatible,
                  let currentUUID = current.root["CacheUUID"] as? String,
                  (snapshotRoot["CacheUUID"] as? String)?.caseInsensitiveCompare(currentUUID) == .orderedSame,
                  BackupCenter.propertyListValuesEqual(snapshotRoot["CacheVersion"], current.root["CacheVersion"]),
                  case .success = layout.validatePlist(current.root as NSDictionary) else {
                throw MobileGestaltError.backupIncompatible
            }

            var targetExtra = currentExtra // current disk root is the base
            for (key, value) in snapshotExtra {
                guard isSafeBaselineRestoreValue(key: key, value: value) else { continue }
                targetExtra[key] = value
            }
            // Only when osBuild matches exactly do we delete keys that were
            // absent from the original snapshot (cleans injected leftovers);
            // cross-build restores never delete system-added runtime keys.
            if !record.osBuild.isEmpty, record.osBuild == currentOSBuildString() {
                for key in currentExtra.keys where snapshotExtra[key] == nil {
                    targetExtra.removeValue(forKey: key)
                }
            }
            targetExtra[productTypeKey] = machine

            var targetRoot = current.root
            targetRoot["CacheExtra"] = targetExtra
            // Never touch CacheUUID / CacheVersion / CacheData bytes.
            guard let currentCache = current.root["CacheData"] as? Data,
                  let targetCache = targetRoot["CacheData"] as? Data,
                  currentCache == targetCache else {
                throw MobileGestaltError.backupIncompatible
            }

            try GestaltPlistIO.writeRoot(
                targetRoot,
                reason: "restore-original-diff",
                format: current.format,
                enforceCacheExtraPolicy: false
            )
            try verifyLastWriteReadback()
        }
    }

    private static func isSafeBaselineRestoreValue(key: String, value: Any) -> Bool {
        let internalFlags: Set<String> = [
            GestaltBootSafetyPolicy.CapabilityKey.internalInstall,
            GestaltBootSafetyPolicy.CapabilityKey.internalBuild,
            GestaltBootSafetyPolicy.CapabilityKey.internalSettings,
            GestaltBootSafetyPolicy.CapabilityKey.srd,
        ]
        if internalFlags.contains(key) || GestaltBootSafetyPolicy.iPadOSExtraKeys.contains(key) {
            if let n = value as? NSNumber, n.boolValue { return false }
        }
        if key == GestaltKeys.siriMode {
            if let n = value as? NSNumber, n.boolValue || n.intValue != 0 { return false }
        }
        return true
    }

    private static func verifyLastWriteReadback() throws {
        guard let expectedSHA = GestaltPlistIO.lastWriteSHA256,
              let readBack = try? Data(contentsOf: URL(fileURLWithPath: gestaltPath)),
              BackupCenter.hashData(readBack) == expectedSHA else {
            throw MobileGestaltError.unreadable
        }
    }

    /// Restores ONLY the physical hardware identity keys (ProductType,
    /// BoardConfig, CPUType and ModelNumber when a cross-verified baseline has
    /// it), leaving current CacheUUID / CacheVersion / CacheData bytes and all
    /// other settings untouched. Safe across CacheUUID changes (OTA) and safe
    /// when `.original` itself is polluted. Used by UI "恢复真实硬件身份".
    static func restorePhysicalHardwareIdentity() throws {
        registerSafetyIntegrations()
        try GestaltPlistIO.withExclusiveAccess {
            try applyPhysicalIdentityRescueLocked()
        }
    }

    private static func applyPhysicalIdentityRescueLocked() throws {
        let current = try GestaltPlistIO.readRootWithFormat()
        let physicalProduct = gestaltDeviceMachine()
        guard !physicalProduct.isEmpty else { throw MobileGestaltError.physicalIdentityUnavailable }
        let physicalBoard = GestaltPhysicalIdentityPolicy.physicalBoard(
            for: physicalProduct, sysctlModel: sysctlStringValue("hw.model")
        )
        let physicalCPU = GestaltPhysicalIdentityPolicy.physicalCPU(for: physicalProduct)

        // Pick a trusted stored baseline whose ProductType matches physical
        // hw.machine and whose board/CPU do not contradict physical tables.
        let canonical = URL(fileURLWithPath: gestaltPath).standardizedFileURL.path
        let records = BackupCenter.shared.records(feature: .gestalt)
            .filter { $0.targetPath == canonical && $0.kind != .manual }
            .sorted { a, b in
                if a.kind == .original && b.kind != .original { return true }
                if b.kind == .original && a.kind != .original { return false }
                return a.createdAt > b.createdAt
            }
        var trustedBaselineRoot: [String: Any]?
        for record in records.prefix(24) {
            let url = record.payloadURL(rootURL: BackupCenter.shared.rootURL)
            guard let data = try? Data(contentsOf: url), BackupCenter.hashData(data) == record.sha256,
                  let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let extra = root["CacheExtra"] as? [String: Any],
                  (extra[productTypeKey] as? String) == physicalProduct else { continue }
            if let physicalBoard, let b = extra[IdentityKey.boardConfig] as? String, b != physicalBoard { continue }
            if let physicalCPU, let c = extra[IdentityKey.cpuType] as? String, c != physicalCPU { continue }
            trustedBaselineRoot = root
            break
        }

        guard let prepared = GestaltPhysicalIdentityPolicy.prepareIdentityRestore(
            currentRoot: current.root,
            physicalProduct: physicalProduct,
            physicalBoard: physicalBoard,
            physicalCPU: physicalCPU,
            trustedBaselineRoot: trustedBaselineRoot
        ) else {
            throw MobileGestaltError.physicalIdentityUnavailable
        }

        guard let beforeCache = current.root["CacheData"] as? Data,
              let afterCache = prepared.root["CacheData"] as? Data,
              beforeCache == afterCache,
              BackupCenter.propertyListValuesEqual(current.root["CacheUUID"], prepared.root["CacheUUID"]),
              BackupCenter.propertyListValuesEqual(current.root["CacheVersion"], prepared.root["CacheVersion"]) else {
            throw MobileGestaltError.backupIncompatible
        }

        try GestaltPlistIO.writeRoot(
            prepared.root,
            reason: "restore-physical-hardware-identity",
            format: current.format
        )
        try verifyLastWriteReadback()
        ActivityHistory.log(.restore, feature: "gestalt", "physical hardware identity restored")
    }

    private static func readRoot() throws -> [String: Any] {
        let path = gestaltPath
        let directory = (path as NSString).deletingLastPathComponent
        let grant = ContainerStore.grantContainerAccess(directory)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        guard FileManager.default.fileExists(atPath: path) else {
            throw MobileGestaltError.unavailable
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            throw MobileGestaltError.unreadable
        }
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) else {
            throw MobileGestaltError.invalidPlist
        }
        guard let root = plist as? [String: Any] else {
            throw MobileGestaltError.invalidPlist
        }
        return root
    }

    private static func readFormat() throws -> PropertyListSerialization.PropertyListFormat {
        let path = gestaltPath
        let directory = (path as NSString).deletingLastPathComponent
        let grant = ContainerStore.grantContainerAccess(directory)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            throw MobileGestaltError.unreadable
        }
        var format = PropertyListSerialization.PropertyListFormat.binary
        _ = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        return format
    }

    private static func isEnabled(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let bool = value as? Bool { return bool }
        return false
    }

    private static func setFlag(
        _ dictionary: inout [String: Any],
        key: String,
        enabled: Bool
    ) {
        if enabled {
            dictionary[key] = 1
        } else {
            // Keep the key and its CF type. Deleting it violates the
            // anti-bounce rule in docs/RISKS.md (iOS 27 rebuilds the cache).
            dictionary[key] = GestaltEditPolicy.disabledValue(for: dictionary[key])
        }
    }
}


// MARK: - Dynamic Island layout (artwork member-level editing, stage 4)

extension MobileGestaltService {

    /// Layout presets mirroring GestaltX v1.0.6's picker: the device
    /// sub-type the system reads when rendering the Dynamic Island layout.
    /// Keep-current is handled by the UI (it simply doesn't call apply).
    enum IslandLayout: Int, CaseIterable, Identifiable {
        case iPhone14Pro = 2556
        case iPhone14ProMax = 2796
        case iPhoneAir = 2736
        case iPhone16Pro = 2622
        case iPhone16ProMax = 2868

        var id: Int { rawValue }
    }

    /// Public access for UI state refresh (baseline presence check).
    static var islandBaselineKeyPublic: String {
        "\(artworkKey).\(subtypeKey)"
    }

    private static var islandBaselineKey: String {
        "\(artworkKey).\(subtypeKey)"
    }

    /// Current ArtworkDeviceSubType value, or nil when the member is absent.
    static func currentArtworkSubtype() throws -> Int? {
        try GestaltPlistIO.withExclusiveAccess {
            let root = try GestaltPlistIO.readRoot()
            guard let cacheExtra = root[cacheExtraKey] as? [String: Any],
                  let artwork = cacheExtra[artworkKey] as? [String: Any] else { return nil }
            return artwork[subtypeKey] as? Int
        }
    }

    /// Writes ONLY the artwork dictionary's ArtworkDeviceSubType member.
    /// Every other member (device name, product description) is copied back
    /// untouched — this is the member-level guarantee. The original member
    /// value (or its absence) is baselined on first write so restore can
    /// revert surgically.
    static func applyArtworkSubtype(_ value: Int) throws {
        guard legacyEditorAllowed else {
            throw MobileGestaltError.bootSafetyBlocked
        }
        let baselineKey = islandBaselineKey
        try GestaltPlistIO.withExclusiveAccess {
            var root = try GestaltPlistIO.readRoot()
            guard var cacheExtra = root[cacheExtraKey] as? [String: Any] else {
                throw MobileGestaltError.missingCacheExtra
            }
            var artwork = cacheExtra[artworkKey] as? [String: Any] ?? [:]

            // Baseline OUTSIDE the mutation decision: the first observed
            // value (which may be absence) is the restore anchor.
            GestaltBaselineStore.shared.recordBaselineIfNeeded(
                fullKey: baselineKey,
                currentValue: artwork[subtypeKey]
            )

            artwork[subtypeKey] = value
            cacheExtra[artworkKey] = artwork
            root[cacheExtraKey] = cacheExtra
            try GestaltPlistIO.writeRoot(root, reason: "island-layout-\(value)")
        }
        ActivityHistory.log(.write, feature: "gestalt",
                            "island layout → \(value)")
    }

    /// Restores the ArtworkDeviceSubType member to its baselined original.
    /// Absence semantics: when the device never had the member, restore
    /// deletes it. Only this one member is touched. Returns false when no
    /// baseline exists (nothing to restore).
    @discardableResult
    static func restoreArtworkSubtype() throws -> Bool {
        guard legacyEditorAllowed else {
            throw MobileGestaltError.bootSafetyBlocked
        }
        let baselineKey = islandBaselineKey
        guard let baseline = GestaltBaselineStore.shared.baseline(for: baselineKey) else {
            return false
        }
        try GestaltPlistIO.withExclusiveAccess {
            var root = try GestaltPlistIO.readRoot()
            guard var cacheExtra = root[cacheExtraKey] as? [String: Any] else {
                throw MobileGestaltError.missingCacheExtra
            }
            var artwork = cacheExtra[artworkKey] as? [String: Any] ?? [:]

            if let original = baseline.value {
                artwork[subtypeKey] = original.anyValue
            } else {
                artwork.removeValue(forKey: subtypeKey)
            }
            cacheExtra[artworkKey] = artwork
            root[cacheExtraKey] = cacheExtra
            try GestaltPlistIO.writeRoot(root, reason: "island-layout-restore")
        }
        GestaltBaselineStore.shared.clearBaseline(fullKey: baselineKey)
        ActivityHistory.log(.write, feature: "gestalt", "island layout restored")
        return true
    }
}
