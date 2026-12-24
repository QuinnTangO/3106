import Foundation
import CryptoKit
import Darwin

/// Full-workspace backup (`.3106fullbackup`): one zip bundling every
/// critical workspace the app can modify, with a top-level manifest and
/// per-file SHA-256 hashes for verification. Restore writes everything back
/// through the verified pipeline. Scope (worse_query-reachable paths only):
/// - MobileGestalt cache plist
/// - ConfigurationProfiles (Supervised Mode source of truth)
/// - TelephonyUI keypad theme PNGs (current theme container)
/// - The patch workspace (Documents/3106/Patches)
/// - The BackupCenter snapshot index itself
enum FullBackupService {

    struct FullBackupManifest: Codable, Equatable {
        let version: Int
        let createdAt: Date
        let appVersion: String
        let osBuild: String
        let entries: [String]   // relative archive paths included
        /// Manifest v2 per-file SHA-256 keyed by archive-relative file path.
        let fileHashes: [String: String]

        init(
            version: Int = 2,
            createdAt: Date,
            appVersion: String,
            osBuild: String,
            entries: [String],
            fileHashes: [String: String] = [:]
        ) {
            self.version = version
            self.createdAt = createdAt
            self.appVersion = appVersion
            self.osBuild = osBuild
            self.entries = entries
            self.fileHashes = fileHashes
        }

        private enum CodingKeys: String, CodingKey {
            case version, createdAt, appVersion, osBuild, entries, fileHashes
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            createdAt = try c.decode(Date.self, forKey: .createdAt)
            appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? "?"
            osBuild = try c.decodeIfPresent(String.self, forKey: .osBuild) ?? ""
            entries = try c.decodeIfPresent([String].self, forKey: .entries) ?? []
            fileHashes = try c.decodeIfPresent([String: String].self, forKey: .fileHashes) ?? [:]
        }
    }

    struct Entry: Identifiable, Equatable {
        let id: String          // archive-relative path
        let sourceURL: URL?
        let exists: Bool
    }

    enum FullBackupError: Error, Equatable, LocalizedError {
        case nothingToBackUp
        case invalidArchive
        case manifestMissing
        case hashMismatch(String)
        case osBuildMismatch

        var errorDescription: String? {
            switch self {
            case .nothingToBackUp: return "fullbackup.error.empty"
            case .invalidArchive: return "fullbackup.error.invalid"
            case .manifestMissing: return "fullbackup.error.no_manifest"
            case .hashMismatch: return "fullbackup.error.hash_mismatch"
            case .osBuildMismatch: return "fullbackup.error.os_build_mismatch"
            }
        }
    }

    static var backupsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("3106/FullBackups", isDirectory: true)
    }

    // MARK: - Scope

    /// Collect the full-backup scope. Entries that do not exist right now
    /// are skipped (recorded in the manifest only if present). Device-side
    /// entries are probed UNDER a sandbox grant — on the worse_query backend
    /// an ungranted fileExists silently fails and the scope would lose the
    /// Gestalt and supervision entries without any error.
    static func collectScope() -> [(archivePath: String, sourceURL: URL)] {
        var scope: [(String, URL)] = []

        func grantedExists(_ path: String, grantDirectory: String?) -> Bool {
            let handle = grantDirectory.flatMap { ContainerStore.grantContainerAccess($0) }
            defer {
                if let handle, handle >= 0 { SandboxAccess.release(handle) }
            }
            return FileManager.default.fileExists(atPath: path)
        }

        // 1. MobileGestalt cache.
        let gestaltDir = (GestaltKeys.gestaltPath as NSString).deletingLastPathComponent
        if grantedExists(GestaltKeys.gestaltPath, grantDirectory: gestaltDir) {
            scope.append((
                "MobileGestalt/com.apple.MobileGestalt.plist",
                URL(fileURLWithPath: GestaltKeys.gestaltPath)
            ))
        }

        // 2. ConfigurationProfiles supervision plist.
        if grantedExists(
            SupervisedModeService.plistPath,
            grantDirectory: SupervisedModeService.containerPath
        ) {
            scope.append((
                "ConfigurationProfiles/CloudConfigurationDetails.plist",
                URL(fileURLWithPath: SupervisedModeService.plistPath)
            ))
        }

        // 3. Patch workspace (whole tree). Must be the Patches subtree, NOT
        // the Documents root: staging lives under Documents, so archiving
        // the root would self-nest (quadratic growth + archiveTooLarge).
        if let patchRoot = try? PatchWorkspaceService.patchesRootURL() {
            scope.append(("PatchWorkspace", patchRoot))
        }

        // 4. BackupCenter's own index — the LIVE root is
        // Application Support/3106/Backups (BackupCenter.rootURL), not the
        // Documents path this used to point at.
        let backupRoot = BackupCenter.shared.rootURL
        if FileManager.default.fileExists(atPath: backupRoot.path) {
            scope.append(("BackupCenter", backupRoot))
        }

        // Keypad theme PNGs and wallpaper containers are device-path based;
        // they are covered by the BackupCenter snapshots already taken at
        // theme-install time, so no duplicate device scan here.

        return scope.filter { FileManager.default.fileExists(atPath: $0.1.path) }
    }

    // MARK: - Backup

    @discardableResult
    static func createFullBackup() throws -> URL {
        let scope = collectScope()
        guard !scope.isEmpty else {
            throw FullBackupError.nothingToBackUp
        }

        try FileManager.default.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)

        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let archiveURL = backupsDirectory.appendingPathComponent("full-\(stamp).3106fullbackup")

        // The writer names archive entries after each source's last path
        // component; to keep stable archive paths, stage a mirrored tree.
        let staging = backupsDirectory.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        var items: [URL] = []
        for (archivePath, sourceURL) in scope {
            // Device-side entries need a sandbox grant for the copy on the
            // worse_query backend (same rule as the scope probe above).
            let grantDirectory: String?
            switch archivePath {
            case "MobileGestalt/com.apple.MobileGestalt.plist":
                grantDirectory = (GestaltKeys.gestaltPath as NSString).deletingLastPathComponent
            case "ConfigurationProfiles/CloudConfigurationDetails.plist":
                grantDirectory = SupervisedModeService.containerPath
            default:
                grantDirectory = nil
            }
            let handle = grantDirectory.flatMap { ContainerStore.grantContainerAccess($0) }
            defer {
                if let handle, handle >= 0 { SandboxAccess.release(handle) }
            }
            let destination = staging.appendingPathComponent(archivePath)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            items.append(destination)
        }
        // Manifest v2: per-file SHA-256 computed over staged regular files.
        let fileHashes = try computeHashes(under: staging, relativeTo: staging, excludingManifest: true)
        let manifest = FullBackupManifest(
            version: 2,
            createdAt: Date(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
            osBuild: AppInfo.osBuild,
            entries: scope.map(\.archivePath),
            fileHashes: fileHashes
        )
        let manifestData = try PropertyListSerialization.data(
            fromPropertyList: [
                "version": manifest.version,
                "createdAt": manifest.createdAt,
                "appVersion": manifest.appVersion,
                "osBuild": manifest.osBuild,
                "entries": manifest.entries,
                "fileHashes": manifest.fileHashes,
            ],
            format: .xml, options: 0
        )
        let stagedManifest = staging.appendingPathComponent("BackupManifest.plist")
        try manifestData.write(to: stagedManifest, options: .atomic)
        items.append(stagedManifest)

        let tempURL = backupsDirectory.appendingPathComponent(".tmp-\(UUID().uuidString)")
        _ = try ZIPArchiveWriter.write(items: items, to: tempURL)
        try FileManager.default.moveItem(at: tempURL, to: archiveURL)
        SoundEffects.play(.success)
        return archiveURL
    }

    // MARK: - Listing / delete

    struct ArchivedBackup: Identifiable, Equatable {
        let id: UUID
        let fileURL: URL
        let createdAt: Date
        let sizeBytes: Int64
        let entryCount: Int
    }

    static func listBackups() -> [ArchivedBackup] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: backupsDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        )) ?? []
        return urls
            .filter { $0.pathExtension.lowercased() == "3106fullbackup" }
            .map { url -> ArchivedBackup in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return ArchivedBackup(
                    id: UUID(),
                    fileURL: url,
                    createdAt: values?.contentModificationDate ?? Date.distantPast,
                    sizeBytes: Int64(values?.fileSize ?? 0),
                    entryCount: 0
                )
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func delete(_ backup: ArchivedBackup) {
        try? FileManager.default.removeItem(at: backup.fileURL)
    }

    // MARK: - Restore

    /// Restore a full backup: extract, verify the manifest, then write each
    /// archived tree back over the live paths. Device-side targets run under
    /// sandbox grants (worse_query per-operation tokens), files go through
    /// the verified pipeline, the Gestalt plist RMW holds the shared
    /// exclusive lock, directories use the rename-aside rollback primitive.
    static func restore(_ backup: ArchivedBackup) throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("3106-full-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // SecureZIPArchive validates EOCD/paths/symlinks/limits and extracts
        // into the exact scratch root. Undeclared archive paths are ignored
        // below because only manifest `entries` are ever visited.
        _ = try SecureZIPArchive.extract(archiveURL: backup.fileURL, destinationURL: scratch, limits: .fullBackup)

        let topLevelManifest = scratch.appendingPathComponent("BackupManifest.plist")
        guard FileManager.default.fileExists(atPath: topLevelManifest.path),
              let data = try? Data(contentsOf: topLevelManifest),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil
              ) as? [String: Any],
              let entries = plist["entries"] as? [String] else {
            throw FullBackupError.manifestMissing
        }
        let manifestURL = topLevelManifest
        let manifestDir = manifestURL.deletingLastPathComponent()
        let fileHashes = (plist["fileHashes"] as? [String: String]) ?? [:]
        let manifestOSBuild = (plist["osBuild"] as? String) ?? ""

        // Preflight ALL declared entries before touching live targets:
        // safe relative paths, per-file v2 SHA-256 (legacy manifests with no
        // hashes refuse restore), and osBuild match for MG/system config.
        try preflightRestore(
            entries: entries, manifestDir: manifestDir,
            fileHashes: fileHashes, manifestOSBuild: manifestOSBuild
        )

        var restoredBackupCenter = false
        // Track aside parents so each gets pruned (asides live next to their
        // target: system Caches dirs, container roots, Documents/3106).
        var asideParents = Set<String>()

        for entry in entries {
            let source = manifestDir.appendingPathComponent(entry)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            guard let target = restoreTarget(forArchivePath: entry) else { continue }

            let grantHandle = target.grantDirectory.flatMap {
                ContainerStore.grantContainerAccess($0)
            }
            defer {
                if let grantHandle, grantHandle >= 0 { SandboxAccess.release(grantHandle) }
            }

            if target.isBackupCenterIndex { restoredBackupCenter = true }
            try restoreEntry(
                source: source,
                targetPath: target.path,
                grantDirectory: target.grantDirectory,
                gestaltExclusive: target.isGestaltPlist,
                label: entry,
                asideParents: &asideParents
            )
        }

        for parent in asideParents {
            AppSaveBackupService.pruneRestoreAsides(near: URL(fileURLWithPath: parent))
        }
        // The restore overwrote manifest.json behind the shared center's
        // back; reload or the next verified write persists the stale
        // in-memory manifest over the freshly restored records.
        if restoredBackupCenter {
            BackupCenter.shared.reloadFromDisk()
        }
        SoundEffects.play(.success)
    }

    /// Restore one entry with a REAL rollback path. Directories are renamed
    /// aside (same-volume, O(1)); if the copy fails the aside is renamed
    /// BACK — the live path is never left missing. Regular files go through
    /// VerifiedFileWriter (auto-backup, in-place, read-back verified); the
    /// Gestalt plist additionally holds the shared exclusive lock so a
    /// concurrent editor's RMW cannot interleave with the restore.
    static func restoreEntry(
        source: URL,
        targetPath: String,
        grantDirectory: String?,
        gestaltExclusive: Bool,
        label: String,
        asideParents: inout Set<String>
    ) throws {
        let fm = FileManager.default
        let targetURL = URL(fileURLWithPath: targetPath)
        var isDirectory: ObjCBool = false
        let targetExists = fm.fileExists(atPath: targetPath, isDirectory: &isDirectory)

        var asideURL: URL?
        if targetExists && isDirectory.boolValue {
            // Same-volume rename keeps the live tree recoverable.
            let candidate = targetURL.deletingLastPathComponent()
                .appendingPathComponent(
                    ".pre-restore-\(Int(Date().timeIntervalSince1970 * 1000))-\(targetURL.lastPathComponent)",
                    isDirectory: true
                )
            try fm.moveItem(at: targetURL, to: candidate)
            asideURL = candidate
            asideParents.insert(targetURL.deletingLastPathComponent().path)
            ActivityHistory.log(
                .backup, feature: "fullbackup",
                "pre-restore aside: \(label)"
            )
        }

        do {
            let parent = (targetPath as NSString).deletingLastPathComponent
            try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)

            if isDirectory.boolValue || !targetExists && isTree(source) {
                // Directory tree: rename-aside already handled the live one.
                try fm.copyItem(at: source, to: targetURL)
            } else {
                // Regular file: verified pipeline (auto-backup + read-back).
                var payload = try Data(contentsOf: source)
                if targetURL.lastPathComponent.lowercased() == "cloudconfigurationdetails.plist" {
                    payload = try preservingCurrentIsSupervised(payload, currentTarget: targetURL)
                }
                try writeVerified(
                    payload,
                    to: targetURL,
                    gestaltExclusive: gestaltExclusive,
                    label: label
                )
            }
        } catch {
            // Roll the rename back so the live path is never left missing.
            if let asideURL {
                if fm.fileExists(atPath: targetPath) { try? fm.removeItem(at: targetURL) }
                try? fm.moveItem(at: asideURL, to: targetURL)
            }
            throw error
        }
    }

    /// Keeps the device's CURRENT `IsSupervised` value when restoring a
    /// CloudConfigurationDetails.plist backup so a previously polluted backup
    /// cannot re-introduce fake supervision / Setup 403 on next boot.
    private static func preservingCurrentIsSupervised(_ payload: Data, currentTarget: URL) throws -> Data {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard var incoming = try? PropertyListSerialization.propertyList(from: payload, options: [], format: &format) as? [String: Any] else {
            throw FullBackupError.invalidArchive
        }
        let currentData = (try? Data(contentsOf: currentTarget)) ?? Data()
        let current = (try? PropertyListSerialization.propertyList(from: currentData, options: [], format: nil) as? [String: Any]) ?? nil
        let currentValue = current?["IsSupervised"] as? NSNumber
        if let currentValue {
            incoming["IsSupervised"] = currentValue
        } else if (incoming["IsSupervised"] as? NSNumber)?.boolValue == true {
            // Current plist absent: never restore IsSupervised=true.
            incoming["IsSupervised"] = NSNumber(value: false)
            ActivityHistory.log(.restore, feature: "fullbackup", "clamped backup IsSupervised to false because current cloud config is absent")
        }
        return try PropertyListSerialization.data(fromPropertyList: incoming, format: format, options: 0)
    }

    private static func isTree(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Verified write. MG cache files go through running-library layout /
    /// CacheUUID / CacheData length / CacheVersion compatibility validation
    /// and safe NON-pretruncating in-place write (`atomicReplace: false`).
    private static func writeVerified(
        _ data: Data,
        to target: URL,
        gestaltExclusive: Bool,
        label: String
    ) throws {
        let isMG = BackupCenter.isMobileGestaltTarget(target.path) || gestaltExclusive
        let perform = {
            if isMG {
                guard let currentData = FileManager.default.contents(atPath: target.path),
                      let currentRoot = try? PropertyListSerialization.propertyList(from: currentData, options: [], format: nil) as? [String: Any],
                      let afterRoot = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      case .success(let layout) = MGCacheDataCoordinator.shared.libraryLayout() else {
                    throw MobileGestaltError.backupIncompatible
                }
                try GestaltPlistIO.validateMGWriteCompatibility(
                    beforeRoot: currentRoot, afterRoot: afterRoot,
                    layout: layout, enforceCacheExtraPolicy: false
                )
            }
            _ = try VerifiedFileWriter.write(
                data,
                to: target,
                feature: .gestalt,
                reason: "full-restore:\(label)",
                atomicReplace: false
            )
        }
        if gestaltExclusive || isMG {
            try GestaltPlistIO.withExclusiveAccess(perform)
        } else {
            try perform()
        }
    }

    // MARK: - Manifest v2 hashing & preflight

    private static func isSafeArchiveRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." })
    }

    private static func relativePath(of file: URL, to base: URL) -> String {
        let root = base.standardizedFileURL.path + "/"
        let p = file.standardizedFileURL.path
        return p.hasPrefix(root) ? String(p.dropFirst(root.count)) : file.lastPathComponent
    }

    private static func computeHashes(
        under root: URL, relativeTo base: URL, excludingManifest: Bool
    ) throws -> [String: String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in false }
        ) else { throw FullBackupError.invalidArchive }

        var result: [String: String] = [:]
        for case let url as URL in enumerator {
            let vals = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if vals.isSymbolicLink == true { throw FullBackupError.invalidArchive }
            guard vals.isRegularFile == true else { continue }
            if excludingManifest && relativePath(of: url, to: base) == "BackupManifest.plist" { continue }
            let key = relativePath(of: url, to: base)
            result[key] = try sha256File(url)
        }
        return result
    }

    private static func sha256File(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func preflightRestore(
        entries: [String],
        manifestDir: URL,
        fileHashes: [String: String],
        manifestOSBuild: String
    ) throws {
        let fm = FileManager.default
        for entry in entries {
            guard isSafeArchiveRelativePath(entry) else { throw FullBackupError.invalidArchive }
            guard let target = restoreTarget(forArchivePath: entry) else { continue }

            // Cross-osBuild never restores MG or system supervision config.
            let isSensitive = target.isGestaltPlist || entry.hasPrefix("ConfigurationProfiles/")
            if isSensitive {
                guard !manifestOSBuild.isEmpty, manifestOSBuild == AppInfo.osBuild else {
                    throw FullBackupError.osBuildMismatch
                }
            }

            let source = manifestDir.appendingPathComponent(entry)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else {
                throw FullBackupError.manifestMissing
            }
            if isDir.boolValue {
                let hashes = try computeHashes(under: source, relativeTo: manifestDir, excludingManifest: false)
                // Also rejects unhashed files under a declared entry: every
                // regular file we would restore must be declared & hashed.
                for (rel, digest) in hashes {
                    guard let expected = fileHashes[rel], !expected.isEmpty, expected == digest else {
                        throw FullBackupError.hashMismatch(rel)
                    }
                }
            } else {
                let digest = try sha256File(source)
                guard let expected = fileHashes[entry], !expected.isEmpty, expected == digest else {
                    throw FullBackupError.hashMismatch(entry)
                }
            }
        }
        // All declared app targets here are MG, cloud config, patch workspace
        // and BackupCenter index — no third-party app containers to stop.
    }

    /// Map an archive-relative path back to its live location. Must mirror
    /// collectScope: PatchWorkspace means the Patches subtree, not Documents.
    /// Device-side targets carry the sandbox-grant directory their access
    /// requires on the worse_query backend.
    private static func restoreTarget(
        forArchivePath path: String
    ) -> (path: String, grantDirectory: String?, isGestaltPlist: Bool, isBackupCenterIndex: Bool)? {
        switch path {
        case "MobileGestalt/com.apple.MobileGestalt.plist":
            return (
                GestaltKeys.gestaltPath,
                (GestaltKeys.gestaltPath as NSString).deletingLastPathComponent,
                true, false
            )
        case "ConfigurationProfiles/CloudConfigurationDetails.plist":
            return (
                SupervisedModeService.plistPath,
                SupervisedModeService.containerPath,
                false, false
            )
        case "PatchWorkspace":
            guard let patchPath = try? PatchWorkspaceService.patchesRootURL().path else {
                return nil
            }
            return (patchPath, nil, false, false)
        case "BackupCenter":
            return (BackupCenter.shared.rootURL.path, nil, false, true)
        default:
            return nil
        }
    }

    private static func findFiles(named name: String, under root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where url.lastPathComponent == name {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                result.append(url)
            }
        }
        return result
    }
}
