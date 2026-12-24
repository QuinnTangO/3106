// IO layer for Home Screen layout transforms and App-sandbox layout snapshots.
// All system plist writes go through VerifiedFileWriter inside SandboxAccess grants.

import Darwin
import Foundation

struct HLXLayoutOverview: Sendable {
    let pages: Int
    let appCount: Int
    let folderCount: Int
    let structureProblem: String?
}

enum HLXStoreError: LocalizedError {
    case readFailed
    case parseFailed
    case conservationFailed
    case invalidStructure
    case autoBackupFailed
    case writeBlocked
    case writeFailed
    case secondWriteRolledBack
    case rollbackFailed
    case invalidSnapshotName
    case snapshotLimitReached
    case snapshotMissing
    case snapshotSaveFailed
    case noOriginalBackup
    case factoryRestoreFailed

    var errorDescription: String? {
        switch self {
        case .readFailed: return "hlx.error.read"
        case .parseFailed: return "hlx.error.parse"
        case .conservationFailed: return "hlx.error.conservation"
        case .invalidStructure: return "hlx.error.structure"
        case .autoBackupFailed: return "hlx.error.autobackup"
        case .writeBlocked: return "hlx.error.blocked"
        case .writeFailed: return "hlx.error.write"
        case .secondWriteRolledBack: return "hlx.error.rolledback"
        case .rollbackFailed: return "hlx.error.rollback"
        case .invalidSnapshotName: return "hlx.error.name"
        case .snapshotLimitReached: return "hlx.error.limit"
        case .snapshotMissing: return "hlx.error.missing"
        case .snapshotSaveFailed: return "hlx.error.save"
        case .noOriginalBackup: return "hlx.error.nooriginal"
        case .factoryRestoreFailed: return "hlx.error.factory"
        }
    }
}

final class HLXStore: @unchecked Sendable {
    static let shared = HLXStore()

    static let springBoardDirectory = "/private/var/mobile/Library/SpringBoard"
    static let iconStatePath = "/private/var/mobile/Library/SpringBoard/IconState.plist"
    static let desiredIconStatePath = "/private/var/mobile/Library/SpringBoard/DesiredIconState.plist"
    static let maxUserSnapshots = 50
    static let maxAutoSnapshots = 25

    init() {}

    private var snapshotsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("3106/FeatureBackups/home-layout/snapshots", isDirectory: true)
    }

    private var userIndexURL: URL {
        snapshotsDirectoryURL.appendingPathComponent("user-index.json", isDirectory: false)
    }

    private var autoIndexURL: URL {
        snapshotsDirectoryURL.appendingPathComponent("auto-index.json", isDirectory: false)
    }

    // MARK: - Installed apps metadata (AppIconHelper)

    private func installedAppContext() -> (names: [String: String], ids: Set<String>) {
        let raw = (installedAppInfo() as? [String: [String: Any]]) ?? [:]
        var names: [String: String] = [:]
        for (bundleID, info) in raw {
            if let name = info["name"] as? String, !name.isEmpty {
                names[bundleID] = name
            }
        }
        return (names, Set(raw.keys))
    }

    private func namesForLayout(_ layout: FXLayoutCore.Layout) -> [String: String] {
        var (names, _) = installedAppContext()
        for slot in FXLayoutCore.allStringSlotsIncludingFolders(in: layout) where names[slot] == nil {
            if let info = appInfoForBundleID(slot) as? [String: Any],
               let name = info["name"] as? String, !name.isEmpty {
                names[slot] = name
            }
        }
        return names
    }

    // MARK: - Reads

    private func readCurrentIconState() throws -> (data: Data, layout: FXLayoutCore.Layout) {
        let url = URL(fileURLWithPath: Self.iconStatePath)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            throw HLXStoreError.readFailed
        }
        guard let layout = FXLayoutCore.layout(from: data) else {
            throw HLXStoreError.parseFailed
        }
        return (data, layout)
    }

    func loadOverview() throws -> HLXLayoutOverview {
        try SandboxAccess.withGrant(directory: Self.springBoardDirectory, writable: false) {
            let layout = try readCurrentIconState().layout
            let pages = (layout["iconLists"] as? [Any]) ?? []
            var folderCount = 0
            for pageValue in pages {
                for item in (pageValue as? [Any]) ?? [] where HLXCore.isFolderDictionary(item) {
                    folderCount += 1
                }
            }
            return HLXLayoutOverview(
                pages: pages.count,
                appCount: HLXCore.appCountOnMainScreen(in: layout),
                folderCount: folderCount,
                structureProblem: FXLayoutCore.structureProblem(layout)
            )
        }
    }

    // MARK: - Local transforms

    func applyTransform(_ kind: HLXTransformKind) throws {
        // Transform and apply inside a single writable grant so the pre-write
        // automatic snapshot always matches the exact layout being replaced.
        try SandboxAccess.withGrant(directory: Self.springBoardDirectory, writable: true) {
            let current = try readCurrentIconState()
            let names = namesForLayout(current.layout)
            guard let newRoot = HLXCore.transform(kind, in: current.layout, namesByBundleID: names) else {
                throw HLXStoreError.conservationFailed
            }
            guard FXLayoutCore.structureProblem(newRoot) == nil else {
                throw HLXStoreError.invalidStructure
            }
            let binary = try PropertyListSerialization.data(fromPropertyList: newRoot, format: .binary, options: 0)
            try createAutomaticSnapshot(layout: current.layout)
            try writeLayoutPairTransactionally(binary, reason: "HLX transform \(kind.rawValue)")
        }
    }

    // MARK: - Dual-file transaction (IconState then DesiredIconState)

    private static func lstatExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func isPathWriteAllowed(_ path: String) -> Bool {
        guard FileEditSafetyPolicy.blockedReason(for: path) == nil else { return false }
        let canonical = FileEditSafetyPolicy.canonicalizedPath(path)
        if canonical != path && FileEditSafetyPolicy.blockedReason(for: canonical) != nil {
            return false
        }
        return true
    }

    /// Caller must already be inside `SandboxAccess.withGrant(..., writable: true)`.
    /// IconState.plist is written first; DesiredIconState.plist is written only
    /// when lstat confirms it already existed. A second-write failure rolls
    /// IconState back via `BackupCenter.shared.restore(firstBackupRecord)`.
    private func writeLayoutPairTransactionally(_ data: Data, reason: String) throws {
        guard Self.isPathWriteAllowed(Self.iconStatePath) else { throw HLXStoreError.writeBlocked }
        let iconURL = URL(fileURLWithPath: Self.iconStatePath)
        let desiredExists = Self.lstatExists(Self.desiredIconStatePath)
        if desiredExists {
            guard Self.isPathWriteAllowed(Self.desiredIconStatePath) else { throw HLXStoreError.writeBlocked }
        }

        let firstBackup: BackupRecord?
        do {
            firstBackup = try VerifiedFileWriter.write(
                data,
                to: iconURL,
                feature: .file,
                reason: reason,
                atomicReplace: false
            )
        } catch {
            throw HLXStoreError.writeFailed
        }

        guard desiredExists else { return }
        do {
            _ = try VerifiedFileWriter.write(
                data,
                to: URL(fileURLWithPath: Self.desiredIconStatePath),
                feature: .file,
                reason: reason + " desired sync",
                atomicReplace: false
            )
        } catch {
            if let firstBackup {
                do {
                    try BackupCenter.shared.restore(firstBackup)
                } catch {
                    throw HLXStoreError.rollbackFailed
                }
                throw HLXStoreError.secondWriteRolledBack
            }
            throw HLXStoreError.rollbackFailed
        }
    }

    // MARK: - Snapshot storage (App sandbox)

    private func ensureSnapshotsDirectory() throws {
        let url = snapshotsDirectoryURL
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var excludedURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedURL.setResourceValues(values)
    }

    private func decodeIndex(at url: URL) -> [HLXLayoutSnapshotMeta] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([HLXLayoutSnapshotMeta].self, from: data) else {
            return []
        }
        let fm = FileManager.default
        return decoded.filter { meta in
            HLXCore.isSafeSnapshotFileName(meta.fileName) &&
                fm.fileExists(atPath: snapshotsDirectoryURL.appendingPathComponent(meta.fileName).path)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private func writeIndex(_ metas: [HLXLayoutSnapshotMeta], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(metas)
        try data.write(to: url, options: .atomic)
    }

    func loadSnapshots() -> (user: [HLXLayoutSnapshotMeta], auto: [HLXLayoutSnapshotMeta]) {
        return (decodeIndex(at: userIndexURL), decodeIndex(at: autoIndexURL))
    }

    private func storedMeta(id: UUID) -> HLXLayoutSnapshotMeta? {
        decodeIndex(at: userIndexURL).first(where: { $0.id == id })
            ?? decodeIndex(at: autoIndexURL).first(where: { $0.id == id })
    }

    private func isReferencedByAnyIndex(fileName: String, excludingMetaID: UUID? = nil) -> Bool {
        decodeIndex(at: userIndexURL).contains { $0.fileName == fileName && $0.id != excludingMetaID }
            || decodeIndex(at: autoIndexURL).contains { $0.fileName == fileName && $0.id != excludingMetaID }
    }

    private func removeSnapshotFileIfUnreferenced(_ meta: HLXLayoutSnapshotMeta) {
        guard HLXCore.isSafeSnapshotFileName(meta.fileName) else { return }
        guard !isReferencedByAnyIndex(fileName: meta.fileName) else { return }
        let fileURL = snapshotsDirectoryURL.appendingPathComponent(meta.fileName)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    @discardableResult
    private func createAutomaticSnapshot(layout: FXLayoutCore.Layout) throws -> HLXLayoutSnapshotMeta {
        do {
            try ensureSnapshotsDirectory()
            var existing = decodeIndex(at: autoIndexURL)
            let id = UUID()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HHmmss"
            let baseName = "Auto " + formatter.string(from: Date())
            let displayName = HLXCore.uniqueSnapshotName(baseName, existingNames: existing.map(\.name))
            let fileName = HLXCore.snapshotFileName(for: id)
            let fileURL = snapshotsDirectoryURL.appendingPathComponent(fileName)
            // Persist a binary plist copy of the pre-write layout.
            let binary = try PropertyListSerialization.data(fromPropertyList: layout, format: .binary, options: 0)
            try binary.write(to: fileURL, options: .atomic)
            let meta = HLXLayoutSnapshotMeta(
                id: id,
                name: displayName,
                createdAt: Date(),
                fileName: fileName,
                appCount: HLXCore.appCountOnMainScreen(in: layout)
            )
            existing.append(meta)
            existing.sort { $0.createdAt < $1.createdAt }
            let keep = existing.count > Self.maxAutoSnapshots
                ? Array(existing.suffix(Self.maxAutoSnapshots))
                : existing
            do {
                try writeIndex(keep, to: autoIndexURL)
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }
            let keptIDs = Set(keep.map(\.id))
            for dropped in existing where !keptIDs.contains(dropped.id) {
                removeSnapshotFileIfUnreferenced(dropped)
            }
            return meta
        } catch {
            throw HLXStoreError.autoBackupFailed
        }
    }

    func saveCurrentSnapshot(named rawName: String) throws -> HLXLayoutSnapshotMeta {
        guard let cleanName = HLXCore.sanitizedSnapshotName(rawName) else {
            throw HLXStoreError.invalidSnapshotName
        }
        let layout = try SandboxAccess.withGrant(directory: Self.springBoardDirectory, writable: false) {
            try readCurrentIconState().layout
        }
        guard FXLayoutCore.structureProblem(layout) == nil else {
            throw HLXStoreError.invalidStructure
        }

        do {
            try ensureSnapshotsDirectory()
            var user = decodeIndex(at: userIndexURL)
            guard user.count < Self.maxUserSnapshots else {
                throw HLXStoreError.snapshotLimitReached
            }
            let id = UUID()
            let uniqueName = HLXCore.uniqueSnapshotName(cleanName, existingNames: user.map(\.name))
            let fileName = HLXCore.snapshotFileName(for: id)
            let fileURL = snapshotsDirectoryURL.appendingPathComponent(fileName)
            let binary = try PropertyListSerialization.data(fromPropertyList: layout, format: .binary, options: 0)
            try binary.write(to: fileURL, options: .atomic)
            let meta = HLXLayoutSnapshotMeta(
                id: id,
                name: uniqueName,
                createdAt: Date(),
                fileName: fileName,
                appCount: HLXCore.appCountOnMainScreen(in: layout)
            )
            user.append(meta)
            user.sort { $0.createdAt > $1.createdAt }
            do {
                try writeIndex(user, to: userIndexURL)
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }
            return meta
        } catch let error as HLXStoreError {
            throw error
        } catch {
            throw HLXStoreError.snapshotSaveFailed
        }
    }

    func deleteUserSnapshot(id: UUID) throws {
        let allUser = decodeIndex(at: userIndexURL)
        guard let target = allUser.first(where: { $0.id == id }) else { return }
        let remaining = allUser.filter { $0.id != id }
        do {
            try writeIndex(remaining, to: userIndexURL)
        } catch {
            throw HLXStoreError.writeFailed
        }
        removeSnapshotFileIfUnreferenced(target)
    }

    // MARK: - Snapshot restore

    private func validatedLayout(from meta: HLXLayoutSnapshotMeta) throws -> FXLayoutCore.Layout {
        guard HLXCore.isSafeSnapshotFileName(meta.fileName) else { throw HLXStoreError.snapshotMissing }
        let fileURL = snapshotsDirectoryURL.appendingPathComponent(meta.fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let layout = FXLayoutCore.layout(from: data) else {
            throw HLXStoreError.snapshotMissing
        }
        guard FXLayoutCore.structureProblem(layout) == nil else {
            throw HLXStoreError.invalidStructure
        }
        return layout
    }

    func previewUninstalledRemovalCount(id: UUID, removeUninstalled: Bool) throws -> Int {
        guard removeUninstalled else { return 0 }
        guard let meta = storedMeta(id: id) else { throw HLXStoreError.snapshotMissing }
        let layout = try validatedLayout(from: meta)
        let (_, installedIDs) = installedAppContext()
        return HLXCore.removingUninstalledApps(from: layout, installedBundleIDs: installedIDs).removedCount
    }

    /// Restores a named or automatic snapshot. Before writing it always takes an
    /// automatic snapshot of the live layout, so the restore itself is undoable.
    /// Returns the number of uninstalled-app String slots removed (0 if toggle off).
    @discardableResult
    func restoreSnapshot(id: UUID, removeUninstalled: Bool) throws -> Int {
        guard let meta = storedMeta(id: id) else { throw HLXStoreError.snapshotMissing }
        let snapshotLayout = try validatedLayout(from: meta)
        var targetLayout = snapshotLayout
        var removedCount = 0
        if removeUninstalled {
            let (_, installedIDs) = installedAppContext()
            let filtered = HLXCore.removingUninstalledApps(from: snapshotLayout, installedBundleIDs: installedIDs)
            targetLayout = filtered.layout
            removedCount = filtered.removedCount
        }
        guard FXLayoutCore.structureProblem(targetLayout) == nil else {
            throw HLXStoreError.invalidStructure
        }
        let data = try PropertyListSerialization.data(fromPropertyList: targetLayout, format: .binary, options: 0)

        return try SandboxAccess.withGrant(directory: Self.springBoardDirectory, writable: true) {
            let current = try readCurrentIconState()
            try createAutomaticSnapshot(layout: current.layout)
            try writeLayoutPairTransactionally(data, reason: "HLX restore snapshot \(meta.id.uuidString.prefix(8))")
            return removedCount
        }
    }

    // MARK: - Factory original backup

    func originalBackupRecord() -> BackupRecord? {
        let canonical = FileEditSafetyPolicy.canonicalizedPath(Self.iconStatePath)
        return BackupCenter.shared.records(feature: .file)
            .filter { record in
                record.kind == .original &&
                    (record.targetPath == Self.iconStatePath ||
                        FileEditSafetyPolicy.canonicalizedPath(record.targetPath) == canonical)
            }
            .sorted { $0.createdAt < $1.createdAt }
            .first
    }

    func restoreFactoryOriginal() throws {
        guard let record = originalBackupRecord() else { throw HLXStoreError.noOriginalBackup }
        try SandboxAccess.withGrant(directory: Self.springBoardDirectory, writable: true) {
            let current = try readCurrentIconState()
            try createAutomaticSnapshot(layout: current.layout)
            guard Self.isPathWriteAllowed(Self.iconStatePath) else { throw HLXStoreError.writeBlocked }
            do {
                try BackupCenter.shared.restore(record)
            } catch {
                throw HLXStoreError.factoryRestoreFailed
            }
            if Self.lstatExists(Self.desiredIconStatePath) {
                guard Self.isPathWriteAllowed(Self.desiredIconStatePath) else { throw HLXStoreError.writeBlocked }
                let restoredURL = URL(fileURLWithPath: Self.iconStatePath)
                guard let restoredData = try? Data(contentsOf: restoredURL),
                      FXLayoutCore.layout(from: restoredData) != nil else {
                    throw HLXStoreError.parseFailed
                }
                do {
                    _ = try VerifiedFileWriter.write(
                        restoredData,
                        to: URL(fileURLWithPath: Self.desiredIconStatePath),
                        feature: .file,
                        reason: "HLX factory original desired sync",
                        atomicReplace: false
                    )
                } catch {
                    throw HLXStoreError.writeFailed
                }
            }
        }
    }
}
