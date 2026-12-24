import Foundation
import Darwin
import CryptoKit

/// Arbitrary file replacement (Erosion-CN OperationsView parity, extended
/// per the operator's flow): pick an app, pick a file, optionally back up
/// the original, replace — with a persistent replace log so a backup can be
/// restored later, even after relaunch.
///
/// Safety rails: `FileEditSafetyPolicy` (raw + canonical) is merged with the
/// system-path blacklist; every write goes through `VerifiedFileWriter` and
/// ALSO stores a forced recovery backup in 3106's private directory. Restore
/// stages + fsyncs + hashes before an atomic `RENAME_SWAP` / `rename` publish
/// so the target path never disappears.
enum FileReplaceService {

    // MARK: - Replace log model

    struct ReplaceRecord: Codable, Identifiable, Equatable {
        let id: UUID
        let date: Date
        /// App display name at replace time (bundle ID is the stable key).
        let bundleID: String
        let appName: String
        /// Absolute path of the replaced/deleted target.
        let targetPath: String
        let operation: Operation
        /// Path of the pre-replace backup, when a backup was taken.
        let backupPath: String?
        let replacementSizeBytes: Int64
        /// OS build (`kern.osversion`) when the record was created. Defaults to
        /// "" for records persisted before this field existed.
        var osBuild: String

        enum Operation: String, Codable {
            case replace
            case delete
            case writeNew
        }

        enum CodingKeys: String, CodingKey {
            case id, date, bundleID, appName, targetPath, operation
            case backupPath, replacementSizeBytes, osBuild
        }

        init(
            id: UUID,
            date: Date,
            bundleID: String,
            appName: String,
            targetPath: String,
            operation: Operation,
            backupPath: String?,
            replacementSizeBytes: Int64,
            osBuild: String = FileReplaceService.currentOSBuild()
        ) {
            self.id = id
            self.date = date
            self.bundleID = bundleID
            self.appName = appName
            self.targetPath = targetPath
            self.operation = operation
            self.backupPath = backupPath
            self.replacementSizeBytes = replacementSizeBytes
            self.osBuild = osBuild
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try container.decode(UUID.self, forKey: .id)
            self.date = try container.decode(Date.self, forKey: .date)
            self.bundleID = try container.decode(String.self, forKey: .bundleID)
            self.appName = try container.decode(String.self, forKey: .appName)
            self.targetPath = try container.decode(String.self, forKey: .targetPath)
            self.operation = try container.decode(Operation.self, forKey: .operation)
            self.backupPath = try container.decodeIfPresent(String.self, forKey: .backupPath)
            self.replacementSizeBytes = try container.decode(Int64.self, forKey: .replacementSizeBytes)
            self.osBuild = try container.decodeIfPresent(String.self, forKey: .osBuild) ?? ""
        }
    }

    enum FileReplaceError: Error, Equatable, LocalizedError {
        case protectedSystemPath(reason: String)
        case targetMissing
        case sourceMissing
        case backupFailed
        case sidecarNotRegularFile(String)
        case osBuildMismatch
        case restoreFailed(String)

        var errorDescription: String? {
            switch self {
            case .protectedSystemPath: return "filereplace.error.protected"
            case .targetMissing: return "filereplace.error.target_missing"
            case .sourceMissing: return "filereplace.error.source_missing"
            case .backupFailed: return "filereplace.error.backup_failed"
            case .sidecarNotRegularFile: return "filereplace.error.sidecar_not_regular"
            case .osBuildMismatch: return "filereplace.error.os_build_mismatch"
            case .restoreFailed: return "filereplace.error.restore_failed"
            }
        }
    }

    // MARK: - Safety rails (Erosion parity + FileEditSafetyPolicy)

    static let protectedFileNames: Set<String> = [
        "com.apple.mobilegestalt.plist",
        "cloudconfigurationdetails.plist",
        "keychain-2.db",
        "truststore.sqlite3",
    ]

    static let protectedPathPrefixes: [String] = [
        "/system", "/private/preboot", "/usr", "/bin", "/sbin", "/dev",
        "/var/keychains", "/private/var/keychains",
        "/var/db", "/private/var/db",
        "/var/MobileAsset", "/private/var/MobileAsset",
        "/var/containers/Shared/SystemGroup", "/private/var/containers/Shared/SystemGroup",
    ]

    static func blockedSystemPathReason(for path: String) -> String? {
        if !path.hasPrefix("/") { return "filereplace.blocked.prefix" }
        if let reason = FileEditSafetyPolicy.blockedReason(for: path) { return reason }
        let canonical = FileEditSafetyPolicy.canonicalizedPath(path)
        if let reason = FileEditSafetyPolicy.blockedReason(for: canonical) { return reason }

        let prefixes = protectedPathPrefixes.map { ($0 as NSString).standardizingPath.lowercased() }
        for candidate in [path, canonical] {
            let standardized = (candidate as NSString).standardizingPath
            var lower = standardized.lowercased()
            if lower == "/var" || lower.hasPrefix("/var/") {
                lower = "/private" + lower
            }
            if protectedFileNames.contains((standardized as NSString).lastPathComponent.lowercased()) {
                return "filereplace.blocked.file_name"
            }
            if lower == "/" { return "filereplace.blocked.prefix" }
            for prefix in prefixes
            where lower == prefix || lower.hasPrefix(prefix + "/") {
                return "filereplace.blocked.prefix"
            }
        }
        return nil
    }

    static func currentOSBuild() -> String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else {
            return ""
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else {
            return ""
        }
        return String(cString: buffer)
    }

    /// Sensitive = anything outside third-party user-app data containers and
    /// user ringtones. Cross-build restore on these is refused fail-closed.
    private static func isSystemOrSensitivePath(_ canonicalPath: String) -> Bool {
        let lower = canonicalPath.lowercased()
        if lower.hasPrefix("/private/var/mobile/containers/data/application/") { return false }
        if lower.hasPrefix("/private/var/mobile/library/sounds/") { return false }
        return true
    }

    // MARK: - Replace presets (operator request: save a picked app+path as
    // a named recipe; next time, pick the recipe and the target is set)

    struct ReplacePreset: Codable, Identifiable, Equatable {
        let id: UUID
        let name: String
        let bundleID: String
        let appName: String
        let targetPath: String
        let backupRequested: Bool
        let createdAt: Date
    }

    private static let presetLock = NSLock()
    private static let maxPresets = 50

    static var presetsFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("3106/FileReplacePresets.plist", isDirectory: false)
    }

    static func loadPresets() -> [ReplacePreset] {
        presetLock.lock()
        defer { presetLock.unlock() }
        return loadPresetsLocked()
    }

    private static func loadPresetsLocked() -> [ReplacePreset] {
        guard let data = try? Data(contentsOf: presetsFileURL),
              let decoded = try? PropertyListDecoder().decode([ReplacePreset].self, from: data)
        else { return [] }
        return decoded.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    static func savePreset(
        name: String,
        bundleID: String,
        appName: String,
        targetPath: String,
        backupRequested: Bool
    ) -> [ReplacePreset] {
        presetLock.lock()
        defer { presetLock.unlock() }
        var presets = loadPresetsLocked()
        presets.removeAll {
            $0.targetPath.caseInsensitiveCompare(targetPath) == .orderedSame
        }
        presets.insert(
            ReplacePreset(
                id: UUID(),
                name: name,
                bundleID: bundleID,
                appName: appName,
                targetPath: targetPath,
                backupRequested: backupRequested,
                createdAt: Date()
            ),
            at: 0
        )
        if presets.count > maxPresets {
            presets.removeLast(presets.count - maxPresets)
        }
        if let data = try? PropertyListEncoder().encode(presets) {
            try? data.write(to: presetsFileURL, options: .atomic)
        }
        return presets
    }

    static func deletePreset(id: UUID) {
        presetLock.lock()
        defer { presetLock.unlock() }
        var presets = loadPresetsLocked()
        presets.removeAll { $0.id == id }
        if let data = try? PropertyListEncoder().encode(presets) {
            try? data.write(to: presetsFileURL, options: .atomic)
        }
    }

    // MARK: - Log persistence

    private static let maxEntries = 200
    private static let logLock = NSLock()

    static var logFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("3106/FileReplaceLog.plist", isDirectory: false)
    }

    static func loadLog() -> [ReplaceRecord] {
        logLock.lock()
        defer { logLock.unlock() }
        return loadLogLocked()
    }

    private static func loadLogLocked() -> [ReplaceRecord] {
        guard
            let data = try? Data(contentsOf: logFileURL),
            let plist = try? PropertyListDecoder().decode([ReplaceRecord].self, from: data)
        else { return [] }
        return plist.sorted { $0.date > $1.date }
    }

    @discardableResult
    static func appendLog(_ record: ReplaceRecord) -> [ReplaceRecord] {
        logLock.lock()
        defer { logLock.unlock() }
        var entries = loadLogLocked()
        entries.insert(record, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        persistLocked(entries)
        return entries
    }

    static func clearLog() {
        logLock.lock()
        defer { logLock.unlock() }
        try? FileManager.default.removeItem(at: logFileURL)
    }

    static func clearLogEntry(id: UUID) {
        logLock.lock()
        defer { logLock.unlock() }
        var entries = loadLogLocked()
        entries.removeAll { $0.id == id }
        persistLocked(entries)
    }

    private static func persistLocked(_ entries: [ReplaceRecord]) {
        guard let data = try? PropertyListEncoder().encode(entries) else { return }
        try? data.write(to: logFileURL, options: .atomic)
    }

    // MARK: - Backups

    static var backupDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("3106/FileReplaceBackups", isDirectory: true)
    }

    static var quarantineTrashDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("3106/FileReplaceTrash", isDirectory: true)
    }

    /// Copy the current target into the backup dir under a timestamped name.
    /// Never follows a symlink. Returns nil only when the target does not exist.
    static func backupTarget(_ targetPath: String) throws -> String? {
        var st = stat()
        if lstat(targetPath, &st) != 0 {
            if errno == ENOENT { return nil }
            throw FileReplaceError.backupFailed
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw FileReplaceError.protectedSystemPath(reason: "filereplace.blocked.file_name")
        }
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let safeName = ((targetPath as NSString).lastPathComponent)
            .replacingOccurrences(of: "/", with: "_")
        let backupURL = backupDirectory
            .appendingPathComponent("\(stamp)_\(UUID().uuidString.prefix(6))_\(safeName)")
        do {
            try FileManager.default.copyItem(
                at: URL(fileURLWithPath: targetPath),
                to: backupURL
            )
            return backupURL.path
        } catch {
            throw FileReplaceError.backupFailed
        }
    }

    /// Atomically restore a recorded backup; never leaves `targetPath` absent.
    static func restore(record: ReplaceRecord) throws {
        if let reason = blockedSystemPathReason(for: record.targetPath) {
            throw FileReplaceError.protectedSystemPath(reason: reason)
        }
        let targetPath = (record.targetPath as NSString).standardizingPath
        let directory = (targetPath as NSString).deletingLastPathComponent

        try SandboxAccess.withGrant(directory: directory, writable: true) {
            var targetInfo = stat()
            let targetExists = lstat(targetPath, &targetInfo) == 0
            if targetExists {
                guard (targetInfo.st_mode & S_IFMT) == S_IFREG else {
                    throw FileReplaceError.protectedSystemPath(reason: "filereplace.blocked.file_name")
                }
            }

            // Undo "write new": move the created file (and any sidecars) into
            // 3106's private trash with a manifest — never permanently delete.
            if record.operation == .writeNew {
                guard targetExists else { return }
                try moveTargetToQuarantineTrash(
                    targetPath: targetPath,
                    recordID: record.id
                )
                return
            }

            let canonical = FileEditSafetyPolicy.canonicalizedPath(targetPath)
            if !record.osBuild.isEmpty,
               record.osBuild != currentOSBuild(),
               isSystemOrSensitivePath(canonical) {
                throw FileReplaceError.osBuildMismatch
            }

            guard let backupPath = record.backupPath else {
                throw FileReplaceError.sourceMissing
            }
            var backupInfo = stat()
            guard lstat(backupPath, &backupInfo) == 0,
                  (backupInfo.st_mode & S_IFMT) == S_IFREG,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: backupPath), options: .mappedIfSafe)
            else {
                throw FileReplaceError.sourceMissing
            }
            let asidePath = try atomicRestoreBytes(data, to: targetPath)
            do {
                try neutralizeSQLiteSidecars(targetPath: targetPath)
            } catch {
                rollbackAfterSidecarFailure(
                    targetPath: targetPath,
                    asidePath: asidePath
                )
                throw error
            }
        }
    }

    private static func neutralizeSQLiteSidecars(targetPath: String) throws {
        guard SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: targetPath)
            || SQLiteSidecarPolicy.isSQLiteFile(path: targetPath) else { return }
        for sidecarPath in SQLiteSidecarPolicy.familySuffixes.map({ targetPath + $0 }) {
            var info = stat()
            guard lstat(sidecarPath, &info) == 0 else { continue }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw FileReplaceError.sidecarNotRegularFile(sidecarPath)
            }
            // Move stale sidecars aside atomically instead of truncating live
            // files in place (never leaves a half-truncated WAL). Original
            // content was preserved via backup / displaced target aside.
            let aside = sidecarPath + ".pre-restore-" + String(UUID().uuidString.prefix(8))
            guard sidecarPath.withCString({ s in aside.withCString { a in rename(s, a) } }) == 0 else {
                throw FileReplaceError.sidecarNotRegularFile(sidecarPath)
            }
        }
    }

    /// The aside left behind by restore() accumulates; prune to newest 4.
    static func pruneRestoreAsides(inContainerPath containerPath: String) {
        let parent = (containerPath as NSString).deletingLastPathComponent
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: parent),
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        let asides = contents.filter { $0.lastPathComponent.hasPrefix(".pre-restore-") }
        guard asides.count > 4 else { return }
        let sorted = asides.sorted { left, right in
            let leftDate = (try? left.resourceValues(forKeys:
                [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let rightDate = (try? right.resourceValues(forKeys:
                [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return leftDate > rightDate
        }
        for stale in sorted.dropFirst(4) {
            try? fm.removeItem(at: stale)
        }
    }

    // MARK: - Core operations

    /// Replace (or create) the target with the given payload. Always creates a
    /// forced recovery snapshot in 3106's private directory in addition to the
    /// BackupCenter version snapshot inside `VerifiedFileWriter`, even when
    /// `backupRequested` is false — every replacement stays reversible.
    static func replace(
        targetPath: String,
        payload: Data,
        bundleID: String,
        appName: String,
        backupRequested: Bool
    ) throws -> ReplaceRecord {
        if let reason = blockedSystemPathReason(for: targetPath) {
            throw FileReplaceError.protectedSystemPath(reason: reason)
        }

        let standardizedTarget = (targetPath as NSString).standardizingPath
        let directory = (standardizedTarget as NSString).deletingLastPathComponent
        var backupPath: String?
        var existed = false
        try SandboxAccess.withGrant(directory: directory, writable: true) {
            var st = stat()
            if lstat(standardizedTarget, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFREG else {
                    throw FileReplaceError.protectedSystemPath(reason: "filereplace.blocked.file_name")
                }
                existed = true
            }
            // Forced safety backup for one-tap undo, independent of the toggle.
            if backupPath == nil, existed {
                backupPath = try backupTarget(standardizedTarget)
            }
            _ = try VerifiedFileWriter.write(
                payload,
                to: URL(fileURLWithPath: standardizedTarget),
                feature: .file,
                reason: "filereplace.replace",
                containerPath: directory,
                bundleID: bundleID
            )
        }

        let record = ReplaceRecord(
            id: UUID(),
            date: Date(),
            bundleID: bundleID,
            appName: appName,
            targetPath: standardizedTarget,
            operation: existed ? .replace : .writeNew,
            backupPath: backupPath,
            replacementSizeBytes: Int64(payload.count)
        )
        appendLog(record)
        ActivityHistory.log(
            .write, feature: "filereplace",
            "\(appName) · \(existed ? "replace" : "write new")"
        )
        SoundEffects.play(.success)
        return record
    }

    static func deleteTarget(
        targetPath: String,
        bundleID: String,
        appName: String
    ) throws -> ReplaceRecord {
        if let reason = blockedSystemPathReason(for: targetPath) {
            throw FileReplaceError.protectedSystemPath(reason: reason)
        }

        let standardizedTarget = (targetPath as NSString).standardizingPath
        let directory = (standardizedTarget as NSString).deletingLastPathComponent
        var backupPath: String?
        try SandboxAccess.withGrant(directory: directory, writable: true) {
            var st = stat()
            guard lstat(standardizedTarget, &st) == 0 else {
                throw FileReplaceError.targetMissing
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw FileReplaceError.protectedSystemPath(reason: "filereplace.blocked.file_name")
            }
            if backupPath == nil {
                backupPath = try backupTarget(standardizedTarget)
            }
            guard backupPath != nil else { throw FileReplaceError.targetMissing }
            guard standardizedTarget.withCString({ unlink($0) }) == 0 else {
                throw FileReplaceError.restoreFailed("unlink failed")
            }
        }

        let record = ReplaceRecord(
            id: UUID(),
            date: Date(),
            bundleID: bundleID,
            appName: appName,
            targetPath: standardizedTarget,
            operation: .delete,
            backupPath: backupPath,
            replacementSizeBytes: 0
        )
        appendLog(record)
        ActivityHistory.log(.write, feature: "filereplace", "\(appName) · delete")
        SoundEffects.play(.warning)
        return record
    }

    /// Export the current target to a temp file for the share sheet.
    static func exportTarget(targetPath: String) throws -> URL {
        guard FileManager.default.fileExists(atPath: targetPath) else {
            throw FileReplaceError.targetMissing
        }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("3106-Export-\(UUID().uuidString)")
            .appendingPathComponent((targetPath as NSString).lastPathComponent)
        try FileManager.default.createDirectory(
            at: temp.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: targetPath),
            to: temp
        )
        return temp
    }

    // MARK: - Atomic restore internals

    private static func fileSHA256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func fileSHA256Hex(atPath path: String) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
            return nil
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func writeStagingFile(data: Data, to stagingPath: String) throws {
        let fd = stagingPath.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { throw FileReplaceError.backupFailed }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 { throw FileReplaceError.backupFailed }
                written += n
            }
        }
        guard fsync(fd) == 0 else { throw FileReplaceError.backupFailed }
    }

    /// Restore bytes into a staged file on the target's volume, fsync + verify
    /// SHA-256, then atomically swap (`RENAME_SWAP`) or rename over target. A
    /// hard-link/copy `aside` copy is kept until success and used for rollback
    /// on ANY post-publish failure; the target path never ceases to exist.
    @discardableResult
    private static func atomicRestoreBytes(_ data: Data, to targetPath: String) throws -> String? {
        let expectedSHA = fileSHA256Hex(data)
        let directory = (targetPath as NSString).deletingLastPathComponent
        let name = (targetPath as NSString).lastPathComponent
        let stagingPath = (directory as NSString).appendingPathComponent(
            ".restore-staging-\(UUID().uuidString)"
        )
        try writeStagingFile(data: data, to: stagingPath)
        defer { _ = stagingPath.withCString { unlink($0) } }

        var targetStat = stat()
        let targetExists = lstat(targetPath, &targetStat) == 0
        let stagedFD = open(stagingPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard stagedFD >= 0 else { throw FileReplaceError.backupFailed }
        if targetExists {
            fchmod(stagedFD, mode_t(targetStat.st_mode & 0o7777))
            fchown(stagedFD, targetStat.st_uid, targetStat.st_gid)
            copyXattrs(fromPath: targetPath, toFD: stagedFD)
        } else {
            fchmod(stagedFD, mode_t(0o644))
        }
        fsync(stagedFD)
        close(stagedFD)

        guard fileSHA256Hex(atPath: stagingPath) == expectedSHA else {
            throw FileReplaceError.restoreFailed("staging hash mismatch")
        }

        guard targetExists else {
            guard rename(stagingPath, targetPath) == 0 else {
                throw FileReplaceError.restoreFailed("rename publish failed")
            }
            guard fileSHA256Hex(atPath: targetPath) == expectedSHA else {
                throw FileReplaceError.restoreFailed("post-publish hash mismatch")
            }
            return nil
        }

        // Keep an aside anchor of the live target BEFORE publishing.
        let asidePath = (directory as NSString).appendingPathComponent(
            ".pre-restore-\(Int(Date().timeIntervalSince1970 * 1000))-\(name)-\(UUID().uuidString.prefix(4))"
        )
        if link(targetPath, asidePath) != 0 {
            try? FileManager.default.copyItem(
                at: URL(fileURLWithPath: targetPath),
                to: URL(fileURLWithPath: asidePath)
            )
        }
        let hasAside = lstatPathIsFile(asidePath)

        // Prefer atomic RENAME_SWAP (both paths exist throughout).
        if renameatx_np(AT_FDCWD, stagingPath, AT_FDCWD, targetPath, UInt32(RENAME_SWAP)) == 0 {
            // stagingPath now holds the previous live bytes.
            if fileSHA256Hex(atPath: targetPath) == expectedSHA {
                return hasAside ? asidePath : nil
            }
            // Roll back by swapping back — target path exists throughout.
            _ = renameatx_np(AT_FDCWD, stagingPath, AT_FDCWD, targetPath, UInt32(RENAME_SWAP))
            throw FileReplaceError.restoreFailed("swap verification failed")
        }

        // Fallback: atomic rename(2) directly over target — never move target away first.
        guard rename(stagingPath, targetPath) == 0 else {
            // rename(2) failed atomically: original target is untouched in place.
            throw FileReplaceError.restoreFailed("atomic rename failed")
        }
        if fileSHA256Hex(atPath: targetPath) != expectedSHA, hasAside {
            // Roll back atomically by renaming the intact aside copy over target.
            _ = rename(asidePath, targetPath)
            throw FileReplaceError.restoreFailed("post-rename hash mismatch")
        }
        return hasAside ? asidePath : nil
    }

    private static func rollbackAfterSidecarFailure(
        targetPath: String,
        asidePath: String?
    ) {
        if let asidePath, lstatPathIsFile(asidePath) {
            _ = asidePath.withCString { a in targetPath.withCString { t in rename(a, t) } }
        }
        let directory = (targetPath as NSString).deletingLastPathComponent
        for suffix in SQLiteSidecarPolicy.familySuffixes {
            let sidecar = targetPath + suffix
            let prefix = (sidecar as NSString).lastPathComponent + ".pre-restore-"
            guard let candidates = try? FileManager.default.contentsOfDirectory(atPath: directory)
            else { continue }
            let matches = candidates.filter { $0.hasPrefix(prefix) }
            if let latest = matches.sorted().last {
                let from = (directory as NSString).appendingPathComponent(latest)
                _ = from.withCString { f in sidecar.withCString { s in rename(f, s) } }
            }
        }
    }

    private static func lstatPathIsFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func copyXattrs(fromPath: String, toFD fd: Int32) {
        let size = listxattr(fromPath, nil, 0, 0)
        guard size > 0 else { return }
        var names = [CChar](repeating: 0, count: size)
        let got = listxattr(fromPath, &names, size, 0)
        guard got > 0 else { return }
        var index = 0
        while index < got {
            let name = names.withUnsafeBufferPointer { buffer -> String in
                guard let base = buffer.baseAddress else { return "" }
                return String(cString: base + index)
            }
            if name.isEmpty { break }
            index += name.utf8.count + 1
            let valueSize = getxattr(fromPath, name, nil, 0, 0, 0)
            guard valueSize > 0 else { continue }
            var buffer = [UInt8](repeating: 0, count: valueSize)
            let readCount = buffer.withUnsafeMutableBytes { raw in
                getxattr(fromPath, name, raw.baseAddress, raw.count, 0, 0)
            }
            guard readCount > 0 else { continue }
            _ = buffer.withUnsafeBytes { raw in
                fsetxattr(fd, name, raw.baseAddress, readCount, 0, 0)
            }
        }
    }

    private static func moveTargetToQuarantineTrash(
        targetPath: String,
        recordID: UUID
    ) throws {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let dir = quarantineTrashDirectory
            .appendingPathComponent("\(stamp)-\(recordID.uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = (targetPath as NSString).lastPathComponent
        let members = SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: targetPath)
            ? SQLiteSidecarPolicy.sqliteFamilyMembers(mainPath: targetPath).filter { path in
                var st = stat(); return lstat(path, &st) == 0
            }
            : [targetPath]

        var moved: [(from: URL, to: URL)] = []
        for member in members {
            let memberName = (member as NSString).lastPathComponent
            let dest = dir.appendingPathComponent(memberName)
            do {
                if rename(member, dest.path) != 0 {
                    try FileManager.default.moveItem(
                        at: URL(fileURLWithPath: member),
                        to: dest
                    )
                }
                moved.append((URL(fileURLWithPath: member), dest))
            } catch {
                for pair in moved.reversed() {
                    _ = try? FileManager.default.moveItem(at: pair.to, to: pair.from)
                }
                throw FileReplaceError.backupFailed
            }
        }
        let manifest: [String: String] = [
            "originalPath": targetPath,
            "recordID": recordID.uuidString,
            "trashedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
        }
    }
}
