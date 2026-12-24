import Foundation
import Darwin

enum PFXPreferenceStoreError: LocalizedError {
    case safetyBlocked(String)
    case invalidPlistRoot(String)
    case invalidPlistValues
    case snapshotUnavailable

    var errorDescription: String? {
        switch self {
        case .safetyBlocked:
            return "pfx.error.safety_blocked"
        case .invalidPlistRoot:
            return "pfx.error.invalid_plist_root"
        case .invalidPlistValues:
            return "pfx.error.invalid_plist_values"
        case .snapshotUnavailable:
            return "pfx.error.no_snapshot"
        }
    }

    var detail: String? {
        if case .safetyBlocked(let reason) = self { return reason }
        if case .invalidPlistRoot(let path) = self { return path }
        return nil
    }
}

/// Unified plist read/merge/verify writer with per-key owned snapshots.
/// Stateless `static` API; disk writes are synchronous and must be called from
/// a background task by Views.
enum PFXPreferenceStore {
    private typealias FlushFunction = @convention(c) (CFString, CFString) -> Void

    private static let prefsDirectory = PFXPreferenceDomain.preferencesDirectory

    // MARK: - Public API

    static func readDomainDictionary(_ domain: PFXPreferenceDomain) throws -> [String: Any] {
        try SandboxAccess.withGrant(directory: prefsDirectory, writable: false) {
            try readDiskDictionary(domain)
        }
    }

    /// Reports whether the backing plist file currently exists (useful to warn
    /// before creating e.g. a missing `com.apple.sharingd.plist`).
    static func domainFileExists(_ domain: PFXPreferenceDomain) throws -> Bool {
        try SandboxAccess.withGrant(directory: prefsDirectory, writable: false) {
            FileManager.default.fileExists(atPath: domain.plistPath)
        }
    }

    static func snapshotFileURL(for domain: PFXPreferenceDomain) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("3106/FeatureBackups", isDirectory: true)
            .appendingPathComponent(domain.snapshotDirectoryName, isDirectory: true)
            .appendingPathComponent("latest.json", isDirectory: false)
    }

    static func loadSnapshot(for domain: PFXPreferenceDomain) -> PFXPreferenceSnapshot? {
        let url = snapshotFileURL(for: domain)
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? PFXPreferenceCore.decodeSnapshot(from: data),
              snapshot.domain == domain else {
            return nil
        }
        return snapshot
    }

    static func hasSnapshot(for domain: PFXPreferenceDomain) -> Bool {
        loadSnapshot(for: domain) != nil
    }

    /// Applies a sparse patch (`nil` = remove key) to `domain.plist`:
    /// 1. `FileEditSafetyPolicy.blockedReason` must be nil.
    /// 2. `SandboxAccess.withGrant(..., writable: true)` wraps all system I/O.
    /// 3. Flush cfprefsd -> re-read latest disk plist (never overwrites unrelated
    ///    keys written by other pages/processes) -> merge patch -> binary plist
    ///    -> `VerifiedFileWriter.write(..., atomicReplace: false)` -> flush again.
    /// 4. Saves/merges owned-key baseline snapshot in App sandbox (`latest.json`)
    ///    before touching the system file, and posts verified Darwin notifications.
    @discardableResult
    static func applyChanges(
        _ domain: PFXPreferenceDomain,
        changes: [String: Any?],
        snapshotOwnedKeys: Set<String>
    ) throws -> UUID {
        guard !changes.isEmpty else {
            if let existing = loadSnapshot(for: domain) { return existing.snapshotID }
            throw PFXPreferenceStoreError.invalidPlistValues
        }

        let targetURL = URL(fileURLWithPath: domain.plistPath)
        let effectiveOwnedKeys = snapshotOwnedKeys.union(changes.keys)

        try assertPathAllowed(domain.plistPath)
        return try SandboxAccess.withGrant(directory: prefsDirectory, writable: true) {
            // Flush BEFORE reading so cfprefsd commits dirty memory keys and drops
            // its cached fd; re-read latest on-disk dictionary to avoid clobbering
            // concurrent edits made by another page or daemon.
            flushDaemon(domain)
            try assertPathAllowed(domain.plistPath)

            let fileExisted = FileManager.default.fileExists(atPath: domain.plistPath)
            let current = try readDiskDictionary(domain)

            let existingSnapshot = loadSnapshot(for: domain)
            let snapshot = PFXPreferenceCore.makeSnapshot(
                domain: domain,
                ownedKeys: effectiveOwnedKeys,
                current: current,
                existing: existingSnapshot
            )
            try saveSnapshot(snapshot)

            let merged = PFXPreferenceCore.applyingChanges(current, changes: changes)
            guard PFXPreferenceCore.isValidPlistDictionary(merged) else {
                throw PFXPreferenceStoreError.invalidPlistValues
            }
            let data = try PropertyListSerialization.data(
                fromPropertyList: merged,
                format: .binary,
                options: 0
            )
            _ = try VerifiedFileWriter.write(
                data,
                to: targetURL,
                feature: .file,
                reason: fileExisted
                    ? "PFX update \(domain.domainString) (\(changes.count) keys)"
                    : "PFX create \(domain.domainString) (\(changes.count) keys)",
                containerPath: nil,
                bundleID: nil,
                atomicReplace: false
            )
            flushDaemon(domain)
            postDarwinNotifications(for: domain)
            return snapshot.snapshotID
        }
    }

    /// Restores ONLY the snapshot's owned keys to their exact original values
    /// (removing keys that were absent at snapshot time) on top of the CURRENT
    /// disk plist, then clears the page snapshot. Unrelated keys are untouched.
    @discardableResult
    static func restoreOwned(domain: PFXPreferenceDomain) throws -> UUID {
        guard let snapshot = loadSnapshot(for: domain) else {
            throw PFXPreferenceStoreError.snapshotUnavailable
        }
        return try restore(snapshot: snapshot)
    }

    /// Fallback / explicit key-clear restore: removes `keys` from `domain` (used
    /// by Watch pairing "restore restrictions" when no snapshot is available).
    @discardableResult
    static func removeKeys(domain: PFXPreferenceDomain, keys: Set<String>, snapshotOwnedKeys: Set<String>) throws -> UUID {
        var changes: [String: Any?] = [:]
        for key in keys { changes.updateValue(nil, forKey: key) }
        return try applyChanges(domain, changes: changes, snapshotOwnedKeys: snapshotOwnedKeys.union(keys))
    }

    /// Batch import helper used by SettingsTransfer: pre-flights safety policy on
    /// every target domain before writing any of them, then applies each domain
    /// with its owned-key snapshot protection.
    static func applyGroupedChanges(
        _ changesByDomain: [PFXPreferenceDomain: [String: Any?]],
        ownedKeysByDomain: [PFXPreferenceDomain: Set<String>]
    ) throws -> [PFXPreferenceDomain: UUID] {
        for domain in changesByDomain.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            try assertPathAllowed(domain.plistPath)
        }
        var result: [PFXPreferenceDomain: UUID] = [:]
        for domain in changesByDomain.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let changes = changesByDomain[domain], !changes.isEmpty else { continue }
            let owned = ownedKeysByDomain[domain] ?? Set(changes.keys)
            result[domain] = try applyChanges(domain, changes: changes, snapshotOwnedKeys: owned)
        }
        return result
    }

    // MARK: - Internals

    private static func restore(snapshot: PFXPreferenceSnapshot) throws -> UUID {
        let domain = snapshot.domain
        let targetURL = URL(fileURLWithPath: domain.plistPath)
        try assertPathAllowed(domain.plistPath)
        return try SandboxAccess.withGrant(directory: prefsDirectory, writable: true) {
            flushDaemon(domain)
            try assertPathAllowed(domain.plistPath)
            let current = try readDiskDictionary(domain)
            let restored = snapshot.restoring(current: current)
            guard PFXPreferenceCore.isValidPlistDictionary(restored) else {
                throw PFXPreferenceStoreError.invalidPlistValues
            }
            let data = try PropertyListSerialization.data(
                fromPropertyList: restored,
                format: .binary,
                options: 0
            )
            _ = try VerifiedFileWriter.write(
                data,
                to: targetURL,
                feature: .file,
                reason: "PFX restore owned keys for \(domain.domainString)",
                containerPath: nil,
                bundleID: nil,
                atomicReplace: false
            )
            flushDaemon(domain)
            postDarwinNotifications(for: domain)
            try? removeSnapshotFiles(for: domain)
            return snapshot.snapshotID
        }
    }

    private static func readDiskDictionary(_ domain: PFXPreferenceDomain) throws -> [String: Any] {
        let url = URL(fileURLWithPath: domain.plistPath)
        guard FileManager.default.fileExists(atPath: domain.plistPath) else {
            return [:]
        }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard !data.isEmpty else { return [:] }
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = object as? [String: Any] else {
            throw PFXPreferenceStoreError.invalidPlistRoot(domain.plistPath)
        }
        return dict
    }

    private static func assertPathAllowed(_ path: String) throws {
        if let reason = FileEditSafetyPolicy.blockedReason(for: path) {
            throw PFXPreferenceStoreError.safetyBlocked(reason)
        }
    }

    /// Exact symbol & convention from Facet `PlistStore.flushPreferencesDaemon`.
    private static func flushDaemon(_ domain: PFXPreferenceDomain) {
        guard let symbol = dlsym(
            UnsafeMutableRawPointer(bitPattern: -2),
            "_CFPreferencesFlushCachesForIdentifier"
        ) else { return }
        let flush = unsafeBitCast(symbol, to: FlushFunction.self)
        let domainString: CFString = domain.usesAnyApplicationFlushDomain
            ? kCFPreferencesAnyApplication
            : domain.domainString as CFString
        flush(domainString, kCFPreferencesCurrentUser)
    }

    private static func postDarwinNotifications(for domain: PFXPreferenceDomain) {
        guard !domain.darwinNotifications.isEmpty else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for name in domain.darwinNotifications {
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(name as CFString),
                nil,
                nil,
                true
            )
        }
    }

    private static func saveSnapshot(_ snapshot: PFXPreferenceSnapshot) throws {
        let url = snapshotFileURL(for: snapshot.domain)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try PFXPreferenceCore.encodeSnapshot(snapshot)
        try data.write(to: url, options: [.atomic])
    }

    private static func removeSnapshotFiles(for domain: PFXPreferenceDomain) throws {
        let url = snapshotFileURL(for: domain)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let dir = url.deletingLastPathComponent()
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: dir.path), contents.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
