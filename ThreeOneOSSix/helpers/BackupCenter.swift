import Foundation
import CryptoKit
import Darwin

// MARK: - Models

enum BackupFeature: String, Codable, CaseIterable, Identifiable {
    case patch
    case gestalt
    case keypad
    case file
    case wallpaper
    case manual
    /// Migration engine (folder copy, config-apply, launch artwork).
    case migration

    var id: String { rawValue }
}

enum BackupKind: String, Codable, CaseIterable {
    /// The first version of a target this app ever saw. Never overwritten.
    case original
    /// A snapshot taken immediately before a write.
    case version
    /// A user-created restore point.
    case manual
}

struct BackupRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let kind: BackupKind
    let feature: BackupFeature
    /// Absolute path of the file this record protects.
    let targetPath: String
    let containerPath: String?
    let bundleID: String?
    /// Path relative to the backup root, e.g. `Versions/.../payload`.
    let payloadRelativePath: String
    let sha256: String
    let byteCount: Int64
    let fileDevice: UInt64?
    let fileInode: UInt64?
    let createdAt: Date
    let reason: String
    let appVersion: String
    let osBuild: String
    var pinned: Bool

    var fileName: String {
        (targetPath as NSString).lastPathComponent
    }

    func payloadURL(rootURL: URL) -> URL {
        rootURL.appendingPathComponent(payloadRelativePath)
    }
}

struct BackupJournal: Codable, Identifiable, Equatable {
    let id: UUID
    let targetPath: String
    let feature: BackupFeature
    let backupRecordID: UUID
    let createdAt: Date
    let reason: String
}

private struct BackupManifest: Codable {
    var version: Int
    var records: [BackupRecord]

    static let empty = BackupManifest(version: 1, records: [])
}

enum BackupError: Error, Equatable {
    case targetMissing(String)
    case targetNotRegularFile(String)
    case targetIsSymbolicLink(String)
    case backupFailed(String)
    case backupVerificationFailed(String)
    case restoreFailed(String)
    case writeFailed(String)
    case readBackMismatch(String)
    case originalIsProtected(String)
    case recordMissing(String)
    case journalFailed(String)
}

extension BackupError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .targetMissing(let path): return "Target does not exist: \(path)"
        case .targetNotRegularFile(let path): return "Target is not a regular file: \(path)"
        case .targetIsSymbolicLink(let path): return "Symbolic links are not supported: \(path)"
        case .backupFailed(let detail): return "Backup failed: \(detail)"
        case .backupVerificationFailed(let detail): return "Backup verification failed: \(detail)"
        case .restoreFailed(let detail): return "Restore failed: \(detail)"
        case .writeFailed(let detail): return "Write failed: \(detail)"
        case .readBackMismatch(let path): return "Written contents did not verify: \(path)"
        case .originalIsProtected(let path): return "Original backups cannot be deleted: \(path)"
        case .recordMissing(let id): return "Backup record not found: \(id)"
        case .journalFailed(let detail): return "Journal operation failed: \(detail)"
        }
    }

    var localizationKey: String {
        switch self {
        case .targetMissing: return "backup.error.target_missing"
        case .targetNotRegularFile: return "backup.error.not_regular"
        case .targetIsSymbolicLink: return "backup.error.symlink"
        case .backupFailed: return "backup.error.backup_failed"
        case .backupVerificationFailed: return "backup.error.verify_failed"
        case .restoreFailed: return "backup.error.restore_failed"
        case .writeFailed: return "backup.error.write_failed"
        case .readBackMismatch: return "backup.error.readback"
        case .originalIsProtected: return "backup.error.original_protected"
        case .recordMissing: return "backup.error.record_missing"
        case .journalFailed: return "backup.error.journal"
        }
    }
}

// MARK: - Backup center

/// Storage for originals, per-write versions and manual restore points.
///
/// All writes in the app are expected to go through `VerifiedFileWriter`,
/// which snapshots the target before touching it. The center is deliberately
/// Foundation-only so the policy can be exercised by the macOS test harness.
final class BackupCenter {
    static let shared = BackupCenter()

    /// Hook registered by MobileGestaltService for live-library MG layout,
    /// osBuild and identity compatibility checks before MG restores/journals.
    /// Kept as a closure so BackupCenter stays self-contained in the harness.
    static var preRestoreValidator: ((BackupRecord, Data) throws -> Void)?

    /// True only for an actual MobileGestalt cache plist path, never for other
    /// files that merely use the `.gestalt` backup feature label.
    static func isMobileGestaltTarget(_ path: String) -> Bool {
        (path as NSString).lastPathComponent.lowercased() == "com.apple.mobilegestalt.plist"
    }

    static var currentOSBuild: String { osBuild }

    static func propertyListValuesEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (let l?, let r?):
            if let ln = l as? NSNumber, let rn = r as? NSNumber {
                let lBool = CFGetTypeID(ln) == CFBooleanGetTypeID()
                let rBool = CFGetTypeID(rn) == CFBooleanGetTypeID()
                guard lBool == rBool else { return false }
            }
            return (l as? NSObject)?.isEqual(r) ?? false
        default: return false
        }
    }

    /// Fallback MG check used when no service hook is registered (tests/tools).
    static func basicMGCompatibilityCheck(_ data: Data, againstCurrentDiskAt target: URL) throws {
        guard let restored = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let currentData = try? Data(contentsOf: target),
              let current = try? PropertyListSerialization.propertyList(from: currentData, options: [], format: nil) as? [String: Any],
              let uuid = restored["CacheUUID"] as? String,
              let currentUUID = current["CacheUUID"] as? String,
              uuid.caseInsensitiveCompare(currentUUID) == .orderedSame,
              let cacheData = restored["CacheData"] as? Data,
              let currentCacheData = current["CacheData"] as? Data,
              cacheData.count == currentCacheData.count,
              propertyListValuesEqual(restored["CacheVersion"], current["CacheVersion"]) else {
            throw BackupError.restoreFailed("MobileGestalt backup is incompatible with the current cache layout")
        }
    }

    let rootURL: URL
    private let fileManager: FileManager
    private let lock = NSRecursiveLock()
    private var manifest = BackupManifest.empty

    private static let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
    private static let osBuild: String = {
        func sysctlString(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var buffer = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
            return String(cString: buffer)
        }
        let machine = sysctlString("hw.machine") ?? "unknown"
        let build = sysctlString("kern.osversion") ?? ProcessInfo.processInfo.operatingSystemVersionString
        return "\(machine) \(build)"
    }()

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let base = (try? fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.rootURL = base
                .appendingPathComponent("3106", isDirectory: true)
                .appendingPathComponent("Backups", isDirectory: true)
        }
        prepareDirectories()
        loadManifest()
    }

    private var originalsURL: URL { rootURL.appendingPathComponent("Originals", isDirectory: true) }
    private var versionsURL: URL { rootURL.appendingPathComponent("Versions", isDirectory: true) }
    private var manualURL: URL { rootURL.appendingPathComponent("Manual", isDirectory: true) }
    private var journalsURL: URL { rootURL.appendingPathComponent("Journals", isDirectory: true) }
    private var manifestURL: URL { rootURL.appendingPathComponent("manifest.json") }

    private func prepareDirectories() {
        for directory in [rootURL, originalsURL, versionsURL, manualURL, journalsURL] {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableRoot = rootURL
        try? mutableRoot.setResourceValues(values)
    }

    // MARK: Queries

    /// Re-read the manifest from disk. Full-backup restore overwrites
    /// manifest.json behind this instance's back; without this call the
    /// stale in-memory manifest would be persisted over the restored one
    /// by the next verified write, silently dropping every reinstalled
    /// record.
    func reloadFromDisk() {
        lock.lock()
        defer { lock.unlock() }
        loadManifest()
    }

    func records(feature: BackupFeature? = nil) -> [BackupRecord] {
        lock.lock()
        defer { lock.unlock() }
        let records = feature.map { value in manifest.records.filter { $0.feature == value } }
            ?? manifest.records
        return records.sorted { $0.createdAt > $1.createdAt }
    }

    func record(id: UUID) -> BackupRecord? {
        lock.lock()
        defer { lock.unlock() }
        return manifest.records.first { $0.id == id }
    }

    func storageUsage() -> Int64 {
        lock.lock()
        let records = manifest.records
        lock.unlock()
        return records.reduce(0) { $0 + $1.byteCount }
    }

    // MARK: Snapshotting

    @discardableResult
    func recordOriginalIfNeeded(
        target: URL,
        feature: BackupFeature,
        containerPath: String? = nil,
        bundleID: String? = nil,
        reason: String
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }
        return try recordOriginalLocked(
            target: target,
            feature: feature,
            containerPath: containerPath,
            bundleID: bundleID,
            reason: reason
        )
    }

    private func recordOriginalLocked(
        target: URL,
        feature: BackupFeature,
        containerPath: String?,
        bundleID: String?,
        reason: String
    ) throws -> BackupRecord {
        let path = target.standardizedFileURL.path
        if let existing = manifest.records.first(where: {
            $0.kind == .original && $0.feature == feature && $0.targetPath == path
        }) {
            return existing
        }

        let identity = try regularFileIdentity(target)
        let directory = originalsURL
            .appendingPathComponent(feature.rawValue, isDirectory: true)
            .appendingPathComponent(targetKey(for: path), isDirectory: true)
        let payload = directory.appendingPathComponent("payload")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: payload.path) {
            try? fileManager.removeItem(at: payload)
        }
        try cloneOrCopy(from: target, to: payload)
        let hash = try hashFile(payload)
        let sourceHash = try hashFile(target)
        guard hash == sourceHash else {
            throw BackupError.backupVerificationFailed("original copy hash mismatch \(path)")
        }

        let record = BackupRecord(
            id: UUID(),
            kind: .original,
            feature: feature,
            targetPath: path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: hash,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: reason,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: true
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        try saveManifestLocked()
        return record
    }

    @discardableResult
    func createVersionSnapshot(
        target: URL,
        feature: BackupFeature,
        containerPath: String? = nil,
        bundleID: String? = nil,
        reason: String
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }
        return try createVersionLocked(
            target: target,
            feature: feature,
            containerPath: containerPath,
            bundleID: bundleID,
            reason: reason
        )
    }

    private func createVersionLocked(
        target: URL,
        feature: BackupFeature,
        containerPath: String?,
        bundleID: String?,
        reason: String
    ) throws -> BackupRecord {
        _ = try recordOriginalLocked(
            target: target,
            feature: feature,
            containerPath: containerPath,
            bundleID: bundleID,
            reason: "original before \(reason)"
        )

        let identity = try regularFileIdentity(target)
        let stamp = Self.timestampFormatter.string(from: Date())
        let suffix = String(UUID().uuidString.prefix(8))
        let directory = versionsURL.appendingPathComponent(
            "\(stamp)-\(targetKey(for: target.standardizedFileURL.path))-\(suffix)",
            isDirectory: true
        )
        let payload = directory.appendingPathComponent("payload")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try cloneOrCopy(from: target, to: payload)
        let hash = try hashFile(payload)
        let sourceHash = try hashFile(target)
        guard hash == sourceHash else {
            throw BackupError.backupVerificationFailed("version copy hash mismatch \(target.path)")
        }

        let record = BackupRecord(
            id: UUID(),
            kind: .version,
            feature: feature,
            targetPath: target.standardizedFileURL.path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: hash,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: reason,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: false
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        try saveManifestLocked()
        purgeVersionsLocked()
        return record
    }

    @discardableResult
    func manualBackup(
        target: URL,
        feature: BackupFeature,
        label: String,
        containerPath: String? = nil,
        bundleID: String? = nil
    ) throws -> BackupRecord {
        lock.lock()
        defer { lock.unlock() }

        let identity = try regularFileIdentity(target)
        let stamp = Self.timestampFormatter.string(from: Date())
        let safeLabel = label
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .prefix(48)
        let suffix = String(UUID().uuidString.prefix(8))
        let directory = manualURL.appendingPathComponent(
            "\(stamp)-\(safeLabel)-\(suffix)",
            isDirectory: true
        )
        let payload = directory.appendingPathComponent("payload")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try cloneOrCopy(from: target, to: payload)
        let hash = try hashFile(payload)
        let sourceHash = try hashFile(target)
        guard hash == sourceHash else {
            throw BackupError.backupVerificationFailed("manual copy hash mismatch \(target.path)")
        }

        let record = BackupRecord(
            id: UUID(),
            kind: .manual,
            feature: feature,
            targetPath: target.standardizedFileURL.path,
            containerPath: containerPath,
            bundleID: bundleID,
            payloadRelativePath: relativePath(of: payload),
            sha256: hash,
            byteCount: identity.size,
            fileDevice: identity.device,
            fileInode: identity.inode,
            createdAt: Date(),
            reason: label,
            appVersion: Self.appVersion,
            osBuild: Self.osBuild,
            pinned: false
        )
        try writeRecordFile(record, in: directory)
        manifest.records.append(record)
        try saveManifestLocked()
        return record
    }

    // MARK: Restore / delete / pin

    func restore(_ record: BackupRecord) throws {
        lock.lock()
        defer { lock.unlock() }

        guard manifest.records.contains(where: { $0.id == record.id }) else {
            throw BackupError.recordMissing(record.id.uuidString)
        }
        let payload = record.payloadURL(rootURL: rootURL)
        let payloadInfo = try regularFileIdentity(payload)
        guard payloadInfo.size == record.byteCount else {
            throw BackupError.restoreFailed("payload size mismatch \(record.id.uuidString)")
        }
        let data = try readRegularFile(at: payload)
        guard (try? hashFile(payload)) == record.sha256, Self.hashData(data) == record.sha256 else {
            throw BackupError.restoreFailed("payload hash mismatch \(record.id.uuidString)")
        }

        let target = URL(fileURLWithPath: record.targetPath).standardizedFileURL
        // Target must exist, be non-symlink and be a regular file.
        let originalTargetData = try readRegularFile(at: target)
        let isMG = Self.isMobileGestaltTarget(target.path)

        if isMG {
            guard record.osBuild.isEmpty || record.osBuild == Self.currentOSBuild else {
                throw BackupError.restoreFailed("MobileGestalt backup osBuild mismatch: \(record.osBuild)")
            }
            if let validator = Self.preRestoreValidator {
                try validator(record, data)
            } else {
                try Self.basicMGCompatibilityCheck(data, againstCurrentDiskAt: target)
            }
        }

        // Make the restore itself undoable before touching the target.
        _ = try createVersionLocked(
            target: target,
            feature: record.feature,
            containerPath: record.containerPath,
            bundleID: record.bundleID,
            reason: "before restore of \(record.id.uuidString.prefix(8))"
        )

        if isSQLiteTarget(target: target, data: originalTargetData) {
            try restoreSQLiteDatabaseLocked(
                data: data,
                target: target,
                expectedHash: record.sha256,
                record: record
            )
            return
        }

        do {
            try writeDataInPlace(data, to: target)
            guard (try? hashFile(target)) == record.sha256 else {
                throw BackupError.restoreFailed("restored file hash mismatch \(record.targetPath)")
            }
        } catch {
            do {
                try writeDataInPlace(originalTargetData, to: target)
            } catch let rollbackError {
                throw BackupError.restoreFailed(
                    "restore failed (\(error.localizedDescription)) and rollback failed (\(rollbackError.localizedDescription))"
                )
            }
            throw error is BackupError ? error : BackupError.restoreFailed(error.localizedDescription)
        }
    }

    private func isSQLiteTarget(target: URL, data: Data) -> Bool {
        if data.count >= SQLiteSidecarPolicy.header.count,
           SQLiteSidecarPolicy.hasSQLiteHeader(data) {
            return true
        }
        let ext = (target.path as NSString).pathExtension.lowercased()
        return ext == "db" || ext == "sqlite" || ext == "sqlite3"
    }

    /// Four-file SQLite restore transaction (main + -wal/-shm/-journal):
    /// refuses databases currently locked by another process, moves old
    /// generation files aside via same-volume rename, installs the restored
    /// main file with no fake sidecars, fsyncs the directory, and restores
    /// every original file from aside on any failure.
    private func restoreSQLiteDatabaseLocked(
        data: Data,
        target: URL,
        expectedHash: String,
        record: BackupRecord
    ) throws {
        let mainPath = target.path
        let suffixes = ["-wal", "-shm", "-journal"]
        let names = [target.lastPathComponent] + suffixes.map { target.lastPathComponent + $0 }
        let paths = [mainPath] + suffixes.map { mainPath + $0 }

        for p in paths where lstatExists(p) {
            var info = stat()
            guard lstat(p, &info) == 0 else { throw BackupError.restoreFailed("lstat failed: \(p)") }
            guard (info.st_mode & S_IFMT) != S_IFLNK else { throw BackupError.targetIsSymbolicLink(p) }
            guard (info.st_mode & S_IFMT) == S_IFREG else { throw BackupError.targetNotRegularFile(p) }
        }

        let lockFD = open(mainPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard lockFD >= 0 else {
            throw BackupError.restoreFailed("cannot open database for locking \(mainPath) errno \(errno)")
        }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            throw BackupError.restoreFailed("database is currently in use; close its app before restoring (\(mainPath))")
        }
        defer { flock(lockFD, LOCK_UN) }

        for p in paths.dropFirst() where lstatExists(p) {
            _ = try? createVersionLocked(
                target: URL(fileURLWithPath: p), feature: record.feature,
                containerPath: record.containerPath, bundleID: record.bundleID,
                reason: "sidecar before sqlite restore"
            )
        }

        let parent = target.deletingLastPathComponent()
        let parentPath = parent.path
        let asideDir = parent.appendingPathComponent(".3106-sqlite-aside-\(UUID().uuidString)", isDirectory: true)
        let stagedNew = parent.appendingPathComponent(".3106-sqlite-new-\(UUID().uuidString)", isDirectory: false)
        try fileManager.createDirectory(at: asideDir, withIntermediateDirectories: false)
        fsyncDirectory(parentPath)

        var committed = false
        defer {
            if !committed {
                if lstatExists(stagedNew.path) { unlink(stagedNew.path) }
                for name in names {
                    let dest = parent.appendingPathComponent(name).path
                    let from = asideDir.appendingPathComponent(name).path
                    if lstatExists(from) {
                        if lstatExists(dest) { unlink(dest) }
                        rename(from, dest)
                    } else if name != target.lastPathComponent && lstatExists(dest) {
                        // Remove sidecars newly introduced by this failed pass.
                        unlink(dest)
                    }
                }
                fsyncDirectory(parentPath)
                try? fileManager.removeItem(at: asideDir)
                fsyncDirectory(parentPath)
            }
        }

        do {
            try prepareStagedFile(data, at: stagedNew, template: target)
            fsyncDirectory(parentPath)

            for (name, path) in zip(names, paths) where lstatExists(path) {
                let asidePath = asideDir.appendingPathComponent(name).path
                guard rename(path, asidePath) == 0 else {
                    throw BackupError.restoreFailed("rename to sqlite aside failed errno \(errno)")
                }
            }
            fsyncDirectory(parentPath)

            guard rename(stagedNew.path, mainPath) == 0 else {
                throw BackupError.restoreFailed("install restored sqlite main file failed errno \(errno)")
            }
            fsyncDirectory(parentPath)

            guard (try? hashFile(target)) == expectedHash else {
                throw BackupError.restoreFailed("restored sqlite hash mismatch")
            }
            for p in paths.dropFirst() where lstatExists(p) {
                throw BackupError.restoreFailed("unexpected sqlite sidecar survived: \(p)")
            }

            committed = true
            try? fileManager.removeItem(at: asideDir)
            fsyncDirectory(parentPath)
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.restoreFailed(error.localizedDescription)
        }
    }

    private func lstatExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private func fsyncDirectory(_ path: String) {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return }
        fsync(fd)
        close(fd)
    }

    private func prepareStagedFile(_ data: Data, at staged: URL, template: URL) throws {
        let path = staged.path
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BackupError.writeFailed("open staged errno \(errno)") }
        defer { close(fd) }
        var t = stat()
        guard stat(template.path, &t) == 0 else { throw BackupError.writeFailed("stat template failed") }
        _ = fchmod(fd, t.st_mode & 0o7777)
        if fchown(fd, t.st_uid, t.st_gid) != 0 && geteuid() == 0 {
            throw BackupError.writeFailed("cannot preserve owner errno \(errno)")
        }
        var o = stat()
        guard fstat(fd, &o) == 0, o.st_uid == t.st_uid || (o.st_uid == geteuid() && t.st_uid == geteuid()) else {
            throw BackupError.writeFailed("staged owner mismatch")
        }
        try pwriteAll(data, to: fd)
        try fullFsync(fd)
        guard ftruncate(fd, off_t(data.count)) == 0 else {
            throw BackupError.writeFailed("ftruncate staged errno \(errno)")
        }
        try fullFsync(fd)
    }

    func setPinned(_ pinned: Bool, recordID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let index = manifest.records.firstIndex(where: { $0.id == recordID }) else {
            throw BackupError.recordMissing(recordID.uuidString)
        }
        manifest.records[index].pinned = pinned
        try saveManifestLocked()
    }

    func delete(_ record: BackupRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        guard record.kind != .original else {
            throw BackupError.originalIsProtected(record.targetPath)
        }
        guard manifest.records.contains(where: { $0.id == record.id }) else {
            throw BackupError.recordMissing(record.id.uuidString)
        }
        let payload = record.payloadURL(rootURL: rootURL)
        let directory = payload.deletingLastPathComponent()
        if fileManager.fileExists(atPath: directory.path) {
            try? fileManager.removeItem(at: directory)
        }
        manifest.records.removeAll { $0.id == record.id }
        try saveManifestLocked()
    }

    // MARK: Journals

    func beginJournal(
        target: URL,
        feature: BackupFeature,
        backupRecordID: UUID,
        reason: String
    ) throws -> UUID {
        let journal = BackupJournal(
            id: UUID(),
            targetPath: target.standardizedFileURL.path,
            feature: feature,
            backupRecordID: backupRecordID,
            createdAt: Date(),
            reason: reason
        )
        do {
            let data = try Self.encoder.encode(journal)
            let url = journalsURL.appendingPathComponent("\(journal.id.uuidString).json")
            try data.write(to: url, options: .atomic)
            return journal.id
        } catch {
            throw BackupError.journalFailed(error.localizedDescription)
        }
    }

    func commitJournal(_ id: UUID) {
        let url = journalsURL.appendingPathComponent("\(id.uuidString).json")
        try? fileManager.removeItem(at: url)
    }

    func pendingJournals() -> [BackupJournal] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: journalsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let journal = try? Self.decoder.decode(BackupJournal.self, from: data) else {
                return nil
            }
            return journal
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Replays unfinished journals through the verified restore path (safe
    /// non-pretruncating in-place write, MG compatibility hook / basic layout
    /// check, osBuild check and rollback). Incompatible MG journals fail closed
    /// and are KEPT on disk for diagnostics. Safe to call once early at launch:
    /// `BackupCenter.shared.recoverPendingJournals()`.
    @discardableResult
    func recoverPendingJournals() -> Int {
        var restored = 0
        for journal in pendingJournals() {
            guard let record = record(id: journal.backupRecordID) else { continue }
            guard record.targetPath == (journal.targetPath as NSString).standardizingPath else { continue }
            if (try? restore(record)) != nil {
                commitJournal(journal.id)
                restored += 1
            }
        }
        return restored
    }

    // MARK: Writing

    /// Safe NON-pretruncating in-place write preserving inode, owner, mode
    /// and xattrs: pwrite from offset 0 -> F_FULLFSYNC (fallback fsync) ->
    /// ftruncate to exact newSize -> F_FULLFSYNC -> close -> full read-back.
    /// Never starts with ftruncate(0). Any failure immediately restores the
    /// in-memory pre-write `originalData` with the same sequence and verifies it.
    /// Missing targets are created exclusively (O_CREAT|O_EXCL|O_NOFOLLOW).
    func writeDataInPlace(_ data: Data, to target: URL) throws {
        let path = target.standardizedFileURL.path
        var existing = stat()
        let exists = lstat(path, &existing) == 0

        if exists {
            guard (existing.st_mode & S_IFMT) != S_IFLNK else {
                throw BackupError.targetIsSymbolicLink(path)
            }
            guard (existing.st_mode & S_IFMT) == S_IFREG else {
                throw BackupError.targetNotRegularFile(path)
            }
            let originalData = try readRegularFile(at: target)
            do {
                try performInPlacePass(data, path: path, device: UInt64(existing.st_dev), inode: UInt64(existing.st_ino))
                guard try readRegularFile(at: target) == data else {
                    throw BackupError.readBackMismatch(path)
                }
            } catch {
                do {
                    try performInPlacePass(originalData, path: path, device: UInt64(existing.st_dev), inode: UInt64(existing.st_ino))
                    guard try readRegularFile(at: target) == originalData else {
                        throw BackupError.readBackMismatch(path)
                    }
                } catch let rollbackError {
                    throw BackupError.restoreFailed(
                        "write failed (\(error.localizedDescription)) and in-memory rollback failed (\(rollbackError.localizedDescription)) for \(path)"
                    )
                }
                throw error is BackupError ? error : BackupError.writeFailed(error.localizedDescription)
            }
        } else {
            do {
                try fileManager.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            } catch {
                throw BackupError.writeFailed("create parent directory failed: \(error.localizedDescription)")
            }
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw BackupError.writeFailed("create \(path) errno \(errno)") }
            var opened = stat()
            guard fstat(fd, &opened) == 0 else {
                close(fd)
                throw BackupError.writeFailed("fstat new file failed")
            }
            let dev = UInt64(opened.st_dev), ino = UInt64(opened.st_ino)
            close(fd)
            do {
                try performInPlacePass(data, path: path, device: dev, inode: ino)
                guard try readRegularFile(at: target) == data else {
                    throw BackupError.readBackMismatch(path)
                }
            } catch {
                var now = stat()
                if lstat(path, &now) == 0, UInt64(now.st_dev) == dev, UInt64(now.st_ino) == ino {
                    unlink(path)
                    fsyncDirectory(target.deletingLastPathComponent().path)
                }
                throw error is BackupError ? error : BackupError.writeFailed(error.localizedDescription)
            }
        }
    }

    private func performInPlacePass(_ data: Data, path: String, device: UInt64, inode: UInt64) throws {
        let fd = open(path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BackupError.writeFailed("open \(path) errno \(errno)") }
        defer { close(fd) }

        var opened = stat()
        guard fstat(fd, &opened) == 0,
              UInt64(opened.st_dev) == device, UInt64(opened.st_ino) == inode else {
            throw BackupError.writeFailed("target changed while opening \(path)")
        }

        // New bytes land first and hit stable storage before trimming the tail,
        // so binary-plist trailers are never 0-byte-truncated up front.
        try pwriteAll(data, to: fd)
        try fullFsync(fd)
        guard ftruncate(fd, off_t(data.count)) == 0 else {
            throw BackupError.writeFailed("ftruncate \(path) errno \(errno)")
        }
        try fullFsync(fd)
    }

    /// Strict atomic replacement for non-MG callers that explicitly request
    /// it. Creates a private O_CREAT|O_EXCL|O_NOFOLLOW sibling via openat,
    /// preserves uid/gid/mode/xattrs (failing closed if ownership cannot be
    /// preserved), F_FULLFSYNCs, renames, fsyncs the parent dir and verifies.
    /// NEVER falls back to in-place or truncating writes on EPERM/EACCES/rename.
    /// MobileGestalt callers pass atomicReplace: false to keep its inode.
    func writeDataAtomically(_ data: Data, to target: URL) throws {
        let standardized = target.standardizedFileURL
        let path = standardized.path
        let parent = standardized.deletingLastPathComponent()
        var existing = stat()
        let targetExisted = lstat(path, &existing) == 0
        var originalData: Data?
        if targetExisted {
            guard (existing.st_mode & S_IFMT) != S_IFLNK else { throw BackupError.targetIsSymbolicLink(path) }
            guard (existing.st_mode & S_IFMT) == S_IFREG else { throw BackupError.targetNotRegularFile(path) }
            originalData = try readRegularFile(at: standardized)
        } else {
            do { try fileManager.createDirectory(at: parent, withIntermediateDirectories: true) }
            catch { throw BackupError.writeFailed("create parent failed: \(error.localizedDescription)") }
        }

        let parentPath = parent.path
        let dirFD = open(parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dirFD >= 0 else { throw BackupError.writeFailed("open parent dir errno \(errno)") }
        defer { close(dirFD) }

        let tempName = ".3106-atomic-\(UUID().uuidString).tmp"
        let tempPath = parent.appendingPathComponent(tempName).path
        let fd = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BackupError.writeFailed("openat temp errno \(errno)") }

        var tempClosed = false
        var renamed = false
        defer {
            if !tempClosed { close(fd) }
            if !renamed { unlinkat(dirFD, tempName, 0) }
        }

        do {
            if targetExisted {
                guard fchmod(fd, existing.st_mode & 0o7777) == 0 else {
                    throw BackupError.writeFailed("fchmod temp errno \(errno)")
                }
                let sourceFD = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                if sourceFD >= 0 {
                    copyXattrs(from: sourceFD, to: fd)
                    close(sourceFD)
                }
                if fchown(fd, existing.st_uid, existing.st_gid) != 0 {
                    if geteuid() == 0 || existing.st_uid != geteuid() {
                        throw BackupError.writeFailed("fchown failed; refusing rename errno \(errno)")
                    }
                }
                var after = stat()
                guard fstat(fd, &after) == 0 else { throw BackupError.writeFailed("fstat temp failed") }
                guard after.st_uid == existing.st_uid else {
                    throw BackupError.writeFailed("refusing rename: uid would change from \(existing.st_uid) to \(after.st_uid)")
                }
            } else {
                _ = fchmod(fd, 0o644)
            }

            try pwriteAll(data, to: fd)
            guard ftruncate(fd, off_t(data.count)) == 0 else {
                throw BackupError.writeFailed("ftruncate temp errno \(errno)")
            }
            if targetExisted { _ = fchmod(fd, existing.st_mode & 0o7777) }
            try fullFsync(fd)
            close(fd); tempClosed = true

            guard rename(tempPath, path) == 0 else {
                throw BackupError.writeFailed("atomic rename failed errno \(errno)")
            }
            renamed = true
            guard fsync(dirFD) == 0 else {
                throw BackupError.writeFailed("fsync parent dir errno \(errno)")
            }
            guard try readRegularFile(at: standardized) == data else {
                throw BackupError.readBackMismatch(path)
            }
        } catch {
            if renamed {
                if let originalData {
                    var now = stat()
                    if lstat(path, &now) == 0 {
                        try? performInPlacePass(originalData, path: path, device: UInt64(now.st_dev), inode: UInt64(now.st_ino))
                    }
                } else {
                    unlink(path)
                }
                fsyncDirectory(parentPath)
            }
            throw error is BackupError ? error : BackupError.writeFailed(error.localizedDescription)
        }
    }

    private func fullFsync(_ fd: Int32) throws {
        if fcntl(fd, F_FULLFSYNC) == 0 { return }
        guard fsync(fd) == 0 else { throw BackupError.writeFailed("fsync errno \(errno)") }
    }

    private func pwriteAll(_ data: Data, to fd: Int32) throws {
        if data.isEmpty { return }
        var offset: Int = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < raw.count {
                let n = pwrite(fd, base.advanced(by: offset), raw.count - offset, off_t(offset))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw BackupError.writeFailed("pwrite errno \(errno)")
                }
                if n == 0 { throw BackupError.writeFailed("pwrite returned 0") }
                offset += n
            }
        }
    }

    private func readRegularFile(at url: URL) throws -> Data {
        let path = url.standardizedFileURL.path
        var lst = stat()
        guard lstat(path, &lst) == 0 else { throw BackupError.targetMissing(path) }
        guard (lst.st_mode & S_IFMT) != S_IFLNK else { throw BackupError.targetIsSymbolicLink(path) }
        guard (lst.st_mode & S_IFMT) == S_IFREG else { throw BackupError.targetNotRegularFile(path) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BackupError.writeFailed("read open \(path) errno \(errno)") }
        defer { close(fd) }
        var fst = stat()
        guard fstat(fd, &fst) == 0,
              fst.st_dev == lst.st_dev, fst.st_ino == lst.st_ino,
              (fst.st_mode & S_IFMT) == S_IFREG else {
            throw BackupError.writeFailed("target changed before read \(path)")
        }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 1_048_576)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw BackupError.writeFailed("read \(path) errno \(errno)")
            }
            if n == 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private func copyXattrs(from src: Int32, to dst: Int32) {
        let count = flistxattr(src, nil, 0, 0)
        guard count > 0 else { return }
        var names = [CChar](repeating: 0, count: count)
        let readCount = flistxattr(src, &names, count, 0)
        guard readCount > 0 else { return }
        var idx = 0
        while idx < readCount {
            let name = names.withUnsafeBufferPointer { buffer -> String in
                String(cString: buffer.baseAddress!.advanced(by: idx))
            }
            idx += name.utf8.count + 1
            let size = fgetxattr(src, name, nil, 0, 0, 0)
            guard size >= 0 else { continue }
            if size == 0 {
                _ = fsetxattr(dst, name, nil, 0, 0, 0)
            } else {
                var data = [UInt8](repeating: 0, count: size)
                let got = fgetxattr(src, name, &data, size, 0, 0)
                if got >= 0 { _ = fsetxattr(dst, name, data, got, 0, 0) }
            }
        }
    }

    // MARK: Internals

    struct FileIdentity {
        let device: UInt64
        let inode: UInt64
        let size: Int64
    }

    private func regularFileIdentity(_ url: URL) throws -> FileIdentity {
        let path = url.standardizedFileURL.path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw BackupError.targetMissing(path)
        }
        guard (info.st_mode & S_IFMT) != S_IFLNK else {
            throw BackupError.targetIsSymbolicLink(path)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw BackupError.targetNotRegularFile(path)
        }
        return FileIdentity(
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino),
            size: Int64(info.st_size)
        )
    }

    private func targetKey(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.compactMap { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    private func relativePath(of url: URL) -> String {
        let root = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(root.count + 1))
    }

    private func cloneOrCopy(from source: URL, to destination: URL) throws {
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        var cloned = false
        source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return }
                cloned = clonefile(sourcePath, destinationPath, 0) == 0
            }
        }
        if !cloned {
            do {
                try fileManager.copyItem(at: source, to: destination)
            } catch {
                throw BackupError.backupFailed(error.localizedDescription)
            }
        }
    }

    func hashFile(_ url: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw BackupError.backupFailed("open \(url.path): \(error.localizedDescription)")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
                hasher.update(data: data)
            }
        } catch {
            throw BackupError.backupFailed("read \(url.path): \(error.localizedDescription)")
        }
        return hasher.finalize().compactMap { String(format: "%02x", $0) }.joined()
    }

    static func hashData(_ data: Data) -> String {
        SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
    }

    private func writeRecordFile(_ record: BackupRecord, in directory: URL) throws {
        do {
            let data = try Self.encoder.encode(record)
            try data.write(
                to: directory.appendingPathComponent("record.json"),
                options: .atomic
            )
        } catch {
            throw BackupError.backupFailed("write record: \(error.localizedDescription)")
        }
    }

    private func loadManifest() {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? Self.decoder.decode(BackupManifest.self, from: data) else {
            manifest = .empty
            return
        }
        manifest = decoded
    }

    private func saveManifestLocked() throws {
        do {
            let data = try Self.encoder.encode(manifest)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            throw BackupError.backupFailed("write manifest: \(error.localizedDescription)")
        }
    }

    private func purgeVersionsLocked() {
        let versions = manifest.records
            .filter { $0.kind == .version }
            .sorted { $0.createdAt > $1.createdAt }
        var keptPerTarget: [String: Int] = [:]
        var removal: [BackupRecord] = []
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)

        for record in versions {
            guard !record.pinned else { continue }
            let key = "\(record.feature.rawValue)|\(record.targetPath)"
            let count = keptPerTarget[key, default: 0]
            let expired = record.createdAt < cutoff
            if count >= 20 || expired {
                removal.append(record)
            } else {
                keptPerTarget[key] = count + 1
            }
        }
        guard !removal.isEmpty else { return }
        for record in removal {
            let directory = record.payloadURL(rootURL: rootURL).deletingLastPathComponent()
            try? fileManager.removeItem(at: directory)
        }
        let ids = Set(removal.map(\.id))
        manifest.records.removeAll { ids.contains($0.id) }
        try? saveManifestLocked()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}

// MARK: - Verified writer

enum VerifiedFileWriter {
    /// Backs up the current file, writes via the selected safe pipeline
    /// (`atomicReplace: false` = non-pretruncating pwrite in place preserving
    /// inode; `atomicReplace: true` = strict attribute-preserving atomic rename
    /// with no silent fallback), verifies SHA-256, and on failure rolls back
    /// directly from the pre-write version payload (committing the journal
    /// only after rollback itself verifies). Returns the pre-write version.
    @discardableResult
    static func write(
        _ data: Data,
        to target: URL,
        feature: BackupFeature,
        reason: String,
        containerPath: String? = nil,
        bundleID: String? = nil,
        center: BackupCenter = .shared,
        atomicReplace: Bool = false
    ) throws -> BackupRecord? {
        let targetPath = target.standardizedFileURL.path
        var info = stat()
        let exists = lstat(targetPath, &info) == 0

        var version: BackupRecord?
        if exists {
            guard (info.st_mode & S_IFMT) != S_IFLNK else {
                throw BackupError.targetIsSymbolicLink(targetPath)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw BackupError.targetNotRegularFile(targetPath)
            }
            version = try center.createVersionSnapshot(
                target: target,
                feature: feature,
                containerPath: containerPath,
                bundleID: bundleID,
                reason: reason
            )
        }

        let journalID: UUID?
        if let version {
            journalID = try center.beginJournal(
                target: target,
                feature: feature,
                backupRecordID: version.id,
                reason: reason
            )
        } else {
            journalID = nil
        }

        do {
            if atomicReplace {
                try center.writeDataAtomically(data, to: target)
            } else {
                try center.writeDataInPlace(data, to: target)
            }
            let written = try center.hashFile(target)
            let expected = BackupCenter.hashData(data)
            guard written == expected else {
                throw BackupError.readBackMismatch(targetPath)
            }
            if let journalID { center.commitJournal(journalID) }
            return version
        } catch {
            if let version {
                do {
                    let payload = version.payloadURL(rootURL: center.rootURL)
                    let originalData = try Data(contentsOf: payload)
                    guard BackupCenter.hashData(originalData) == version.sha256 else {
                        throw BackupError.backupVerificationFailed("pre-write version payload hash mismatch")
                    }
                    try center.writeDataInPlace(originalData, to: target)
                    guard try center.hashFile(target) == version.sha256 else {
                        throw BackupError.readBackMismatch(targetPath)
                    }
                    if let journalID { center.commitJournal(journalID) }
                } catch {
                    // Keep the journal so startup recovery can replay it.
                }
            } else if let journalID {
                center.commitJournal(journalID)
            }
            throw error
        }
    }
}