import Foundation
import Darwin

@_silgen_name("clonefile")
private func avxCClonefile(
    _ src: UnsafePointer<CChar>,
    _ dst: UnsafePointer<CChar>,
    _ flags: Int32
) -> Int32

private let avxCloneNoFollowFlag: Int32 = 0x0001

struct AVXVaultSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let manifest: AVXVaultCore.Manifest
    let directoryURL: URL
}

struct AVXAppCandidate: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
}

struct AVXRestoreResult: Sendable {
    let itemCount: Int
    let logicalByteSize: Int64
    let targetBundleID: String
    let targetContainerPath: String
    let vaultPreserved: Bool
}

enum AVXVaultError: LocalizedError {
    case protectedApp(String)
    case containerNotFound(String)
    case unsafeContainer(String)
    case activeWAL([String])
    case residualExists(String)
    case vaultMissing(String)
    case vaultCorrupted(String)
    case noStagedDirectories
    case integrityMismatch(String)
    case appRunning(String)
    case restoreFailedRolledBack(String)
    case restoreRollbackFailed(residualPath: String, detail: String)
    case residualRecoveryFailed(String)
    case invalidSnapshotID

    var errorDescription: String? {
        switch self {
        case .protectedApp(let bundleID):
            return String(format: localized("avx.error.protectedApp", "Refusing to stage or overwrite protected app %1$@."), bundleID)
        case .containerNotFound(let bundleID):
            return String(format: localized("avx.error.containerMissing", "Could not locate the current data container for %1$@."), bundleID)
        case .unsafeContainer(let detail):
            return String(format: localized("avx.error.unsafeContainer", "Unsafe container path or symbolic link rejected: %1$@"), detail)
        case .activeWAL(let paths):
            let preview = paths.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            return String(format: localized("avx.error.activeWAL", "SQLite WAL files are still being written (%1$@). Quit the app completely and try again."), preview)
        case .residualExists(let path):
            return String(format: localized("avx.error.residualExists", "An interrupted restore residual folder already exists at %1$@. Recover the interrupted scene first."), path)
        case .vaultMissing(let path):
            return String(format: localized("avx.error.vaultMissing", "Snapshot manifest or vault folder is missing: %1$@"), path)
        case .vaultCorrupted(let detail):
            return String(format: localized("avx.error.vaultCorrupted", "Snapshot failed integrity verification: %1$@"), detail)
        case .noStagedDirectories:
            return localized("avx.error.noStaged", "None of Documents, Library/Application Support, or Library/Preferences exist in this container.")
        case .integrityMismatch(let subdir):
            return String(format: localized("avx.error.integrityMismatch", "Restored item count or byte size does not match the snapshot manifest for %1$@."), subdir)
        case .appRunning(let bundleID):
            return String(format: localized("avx.error.appRunning", "%1$@ is still running. Fully quit it from the app switcher before restoring or recovering files."), bundleID)
        case .restoreFailedRolledBack(let detail):
            return String(format: localized("avx.error.rolledBack", "Restore stopped and your original data was rolled back into place. Reason: %1$@"), detail)
        case .restoreRollbackFailed(let path, let detail):
            return String(format: localized("avx.error.rollbackFailed", "CRITICAL: Automatic rollback could not finish. Original data remains in %1$@. Do not delete it. Detail: %2$@"), path, detail)
        case .residualRecoveryFailed(let detail):
            return String(format: localized("avx.error.residualRecoverFailed", "Could not fully recover the interrupted restore scene; residual backup was kept. %1$@"), detail)
        case .invalidSnapshotID:
            return localized("avx.error.invalidID", "Invalid snapshot identifier.")
        }
    }

    private func localized(_ key: String, _ fallback: String) -> String {
        NSLocalizedString(key, value: fallback, comment: "")
    }
}

enum AVXVaultService {
    typealias Metrics = AVXVaultCore.TreeMetrics
    typealias Manifest = AVXVaultCore.Manifest

    private struct TreeScan {
        var metrics: Metrics
        var containsSymlink: Bool
    }

    private struct RestoreCheckpoint {
        let staged: [String]
        var movedOriginals: Set<String> = []
        var installedTargets: Set<String> = []
        var originalMetrics: [String: Metrics] = [:]
    }

    /// Test-only override for non-sandboxed harness runs; production leaves nil.
    static var vaultRootOverrideForTesting: URL? = nil

    static var vaultRootURL: URL {
        if let override = vaultRootOverrideForTesting { return override }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Documents", isDirectory: true)
        return documents.appendingPathComponent(AVXVaultCore.vaultDirectoryName, isDirectory: true)
    }

    // MARK: - Index and app discovery

    static func listSnapshots() -> [AVXVaultSnapshot] {
        let fm = FileManager.default
        guard ensureVaultRoot() else { return [] }
        let children = (try? fm.contentsOfDirectory(
            at: vaultRootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let decoder = makeDecoder()
        var snapshots: [AVXVaultSnapshot] = []
        for url in children {
            let name = url.lastPathComponent
            guard AVXVaultCore.isSafeSnapshotDirectoryName(name), !isSymlink(url.path) else { continue }
            let manifestURL = url.appendingPathComponent("manifest.json", isDirectory: false)
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(Manifest.self, from: data),
                  manifest.id.caseInsensitiveCompare(name) == .orderedSame else { continue }
            snapshots.append(AVXVaultSnapshot(id: name, manifest: manifest, directoryURL: url))
        }
        return snapshots.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    static func installedAppCandidates() -> [AVXAppCandidate] {
        var byID: [String: AVXAppCandidate] = [:]
        let catalog = ContainerStore.installedAppsFromCatalog()
        let live = ContainerStore.installedAppsFromAPI()
        for app in catalog + live {
            guard !AVXVaultCore.isProtectedBundleID(app.bundleID) else { continue }
            byID[app.bundleID] = AVXAppCandidate(
                bundleID: app.bundleID,
                name: app.displayName.isEmpty ? app.name : app.displayName
            )
        }
        return byID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func hasResidualBackup(bundleID: String) -> Bool {
        guard let container = ContainerStore.resolveAppContainerPath(bundleID: bundleID) else { return false }
        let residual = (container as NSString).appendingPathComponent(AVXVaultCore.residualBakName)
        var st = stat()
        return lstat(residual, &st) == 0
    }

    static func activeWALPaths(inContainer containerPath: String) -> [String] {
        var hits: [String] = []
        for rel in AVXVaultCore.stagedSubdirectories {
            guard let path = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true),
                  lstatExists(path) else { continue }
            if let scan = try? inspectTree(at: path, collectActiveWALInto: &hits) {
                _ = scan
            }
        }
        return hits
    }

    // MARK: - Create CoW snapshot

    static func createSnapshot(
        bundleID: String,
        allowActiveWAL: Bool = false,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AVXVaultSnapshot {
        try await Task.detached(priority: .userInitiated) {
            try createSnapshotSync(bundleID: bundleID, allowActiveWAL: allowActiveWAL, progress: progress)
        }.value
    }

    private static func createSnapshotSync(
        bundleID: String,
        allowActiveWAL: Bool,
        progress: (@Sendable (Double) -> Void)?
    ) throws -> AVXVaultSnapshot {
        guard !AVXVaultCore.isProtectedBundleID(bundleID) else {
            throw AVXVaultError.protectedApp(bundleID)
        }
        guard let containerPath = ContainerStore.resolveAppContainerPath(bundleID: bundleID) else {
            throw AVXVaultError.containerNotFound(bundleID)
        }
        try validateContainerRoot(containerPath)
        progress?(0.03)

        return try SandboxAccess.withGrant(directory: containerPath, writable: false) {
            var activeWAL: [String] = []
            var staged: [String] = []
            var scans: [String: TreeScan] = [:]
            for rel in AVXVaultCore.stagedSubdirectories {
                guard let source = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true),
                      lstatExists(source) else { continue }
                var st = stat()
                guard lstat(source, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK,
                      (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw AVXVaultError.unsafeContainer(source)
                }
                var localWAL: [String] = []
                let scan = try inspectTree(at: source, collectActiveWALInto: &localWAL)
                activeWAL.append(contentsOf: localWAL)
                staged.append(rel)
                scans[rel] = scan
            }
            if !allowActiveWAL && !activeWAL.isEmpty {
                throw AVXVaultError.activeWAL(activeWAL.sorted())
            }
            guard !staged.isEmpty else { throw AVXVaultError.noStagedDirectories }

            guard ensureVaultRoot() else { throw AVXVaultError.vaultCorrupted(vaultRootURL.path) }
            let snapshotID = UUID().uuidString
            let finalURL = vaultRootURL.appendingPathComponent(snapshotID, isDirectory: true)
            let buildingURL = vaultRootURL.appendingPathComponent(".building-\(snapshotID)", isDirectory: true)
            let payloadURL = buildingURL.appendingPathComponent("payload", isDirectory: true)
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: payloadURL, withIntermediateDirectories: true)
                var metricsBySubdir: [String: Metrics] = [:]
                var total = Metrics()
                let totalItems = max(1, scans.values.reduce(0) { $0 + $1.metrics.itemCount })
                var processedItems = 0

                for rel in staged {
                    guard let scan = scans[rel],
                          let source = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: false) else {
                        throw AVXVaultError.vaultCorrupted(rel)
                    }
                    let destination = payloadURL.appendingPathComponent(rel, isDirectory: true)
                    try fm.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    let baseDone = processedItems
                    try cloneSubtreeVerified(from: source, to: destination.path, expected: scan.metrics) { completed in
                        let overall = baseDone + completed
                        progress?(0.08 + 0.80 * min(1.0, Double(overall) / Double(totalItems)))
                    }
                    processedItems += scan.metrics.itemCount
                    metricsBySubdir[rel] = scan.metrics
                    total = total + scan.metrics
                }

                var manifest = Manifest(
                    formatVersion: 1,
                    id: snapshotID,
                    sourceBundleID: bundleID,
                    displayTitle: displayTitle(for: bundleID),
                    createdAt: Date(),
                    sourceContainerPath: containerPath,
                    stagedSubdirectories: staged,
                    metricsBySubdirectory: metricsBySubdir,
                    expectedItemCount: total.itemCount,
                    verifiedItemCount: total.itemCount,
                    fileCount: total.fileCount,
                    logicalByteSize: total.logicalByteSize,
                    lastRestoredAt: nil,
                    lastRestoredTargetBundleID: nil
                )
                let data = try makeEncoder().encode(manifest)
                try data.write(to: buildingURL.appendingPathComponent("manifest.json"), options: .atomic)
                excludeFromBackup(buildingURL)
                try fm.moveItem(at: buildingURL, to: finalURL)
                progress?(1)
                manifest.verifiedItemCount = total.itemCount
                return AVXVaultSnapshot(id: snapshotID, manifest: manifest, directoryURL: finalURL)
            } catch {
                try? fm.removeItem(at: buildingURL)
                throw error
            }
        }
    }

    // MARK: - Restore

    static func restoreSnapshot(
        _ snapshot: AVXVaultSnapshot,
        targetBundleID: String? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> AVXRestoreResult {
        try await Task.detached(priority: .userInitiated) {
            try restoreSnapshotSync(snapshot, targetBundleID: targetBundleID, progress: progress)
        }.value
    }

    private static func restoreSnapshotSync(
        _ snapshot: AVXVaultSnapshot,
        targetBundleID: String?,
        progress: (@Sendable (Double) -> Void)?
    ) throws -> AVXRestoreResult {
        let bundleID = targetBundleID ?? snapshot.manifest.sourceBundleID
        guard !AVXVaultCore.isProtectedBundleID(bundleID) else {
            throw AVXVaultError.protectedApp(bundleID)
        }
        // Resolve the app's CURRENT container UUID; never trust the historical
        // path stored in the snapshot manifest after an app reinstall.
        guard let containerPath = ContainerStore.resolveAppContainerPath(bundleID: bundleID) else {
            throw AVXVaultError.containerNotFound(bundleID)
        }
        if AppRunStateProbe.isRunning(bundleID: bundleID) {
            throw AVXVaultError.appRunning(bundleID)
        }
        try validateContainerRoot(containerPath)

        return try SandboxAccess.withGrant(directory: containerPath, writable: true) {
            if AppRunStateProbe.isRunning(bundleID: bundleID) {
                throw AVXVaultError.appRunning(bundleID)
            }
            let residualURL = (containerPath as NSString)
                .appendingPathComponent(AVXVaultCore.residualBakName)
            let residualExists = lstatExists(residualURL)
            let vaultDirectory = vaultRootURL.appendingPathComponent(snapshot.id, isDirectory: true)
            let manifestURL = vaultDirectory.appendingPathComponent("manifest.json", isDirectory: false)
            let vaultExists = lstatExists(manifestURL.path) && lstatExists(vaultDirectory.path)

            switch AVXVaultCore.recoveryStateDecision(hasResidualBak: residualExists, vaultExists: vaultExists) {
            case .abortResidualExists:
                throw AVXVaultError.residualExists(residualURL)
            case .errorVaultMissing:
                throw AVXVaultError.vaultMissing(manifestURL.path)
            case .proceed:
                break
            }

            guard snapshot.manifest.id.caseInsensitiveCompare(snapshot.id) == .orderedSame,
                  !snapshot.manifest.stagedSubdirectories.isEmpty,
                  snapshot.manifest.stagedSubdirectories.allSatisfy({
                      AVXVaultCore.isAllowedSubdirectory($0)
                  }) else {
                throw AVXVaultError.vaultCorrupted(snapshot.id)
            }
            // Reload the on-disk manifest rather than trusting an outdated UI model.
            guard let diskManifest = try? makeDecoder().decode(
                Manifest.self,
                from: Data(contentsOf: manifestURL)
            ), diskManifest.id.caseInsensitiveCompare(snapshot.id) == .orderedSame else {
                throw AVXVaultError.vaultCorrupted(snapshot.id)
            }
            let staged = diskManifest.stagedSubdirectories

            // Refuse active WAL writes before touching the current data.
            var walHits: [String] = []
            for rel in AVXVaultCore.stagedSubdirectories {
                if let path = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true),
                   lstatExists(path) {
                    var st = stat()
                    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else {
                        throw AVXVaultError.unsafeContainer(path)
                    }
                    _ = try inspectTree(at: path, collectActiveWALInto: &walHits)
                }
            }
            if !walHits.isEmpty { throw AVXVaultError.activeWAL(walHits.sorted()) }

            let vaultPayload = vaultDirectory.appendingPathComponent("payload", isDirectory: true)
            var preMetrics: [String: Metrics] = [:]
            var walOnVault: [String] = []
            for rel in staged {
                guard let source = validatedTargetPath(containerPath: vaultPayload.path, relative: rel, allowMissing: false),
                      lstatExists(source) else {
                    throw AVXVaultError.vaultMissing(rel)
                }
                var st = stat()
                guard lstat(source, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else {
                    throw AVXVaultError.unsafeContainer(source)
                }
                let scan = try inspectTree(at: source, collectActiveWALInto: &walOnVault)
                guard let expected = diskManifest.metricsBySubdirectory[rel], scan.metrics == expected else {
                    throw AVXVaultError.integrityMismatch(rel)
                }
                let destination = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true)!
                if lstatExists(destination) {
                    var preWAL: [String] = []
                    let pre = try inspectTree(at: destination, collectActiveWALInto: &preWAL).metrics
                    preMetrics[rel] = pre
                }
            }
            progress?(0.05)

            let bakURL = (containerPath as NSString)
                .appendingPathComponent(AVXVaultCore.residualBakName)
            let fm = FileManager.default
            try fm.createDirectory(atPath: bakURL, withIntermediateDirectories: false, attributes: nil)
            var checkpoint = RestoreCheckpoint(staged: staged)

            do {
                // 1. Move current directories into the same-volume container backup.
                for rel in AVXVaultCore.stagedSubdirectories {
                    let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true)!
                    guard lstatExists(live) else { continue }
                    let backupItem = (bakURL as NSString).appendingPathComponent(rel)
                    try fm.createDirectory(
                        atPath: (backupItem as NSString).deletingLastPathComponent,
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                    try fm.moveItem(atPath: live, toPath: backupItem)
                    checkpoint.movedOriginals.insert(rel)
                }
                progress?(0.15)

                // 2. Clone snapshot directories into the container and verify each.
                var completedItems = 0
                let totalItems = max(1, staged.reduce(0) {
                    $0 + (diskManifest.metricsBySubdirectory[$1]?.itemCount ?? 0)
                })
                for rel in staged {
                    let source = vaultPayload.appendingPathComponent(rel, isDirectory: true)
                    let destination = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: false)!
                    try fm.createDirectory(
                        atPath: (destination as NSString).deletingLastPathComponent,
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                    checkpoint.installedTargets.insert(rel)
                    let base = completedItems
                    try cloneSubtreeVerified(from: source.path, to: destination, expected: diskManifest.metricsBySubdirectory[rel] ?? Metrics()) { done in
                        let overall = base + done
                        progress?(0.15 + 0.80 * min(1.0, Double(overall) / Double(totalItems)))
                    }
                    completedItems += diskManifest.metricsBySubdirectory[rel]?.itemCount ?? 0
                    var verifyWAL: [String] = []
                    let actual = try inspectTree(at: destination, collectActiveWALInto: &verifyWAL).metrics
                    guard actual == diskManifest.metricsBySubdirectory[rel] else {
                        throw AVXVaultError.integrityMismatch(rel)
                    }
                }

                // 3. Only remove rollback backup after every restored tree verifies.
                try fm.removeItem(atPath: bakURL)
                progress?(1)
                return AVXRestoreResult(
                    itemCount: diskManifest.expectedItemCount,
                    logicalByteSize: diskManifest.logicalByteSize,
                    targetBundleID: bundleID,
                    targetContainerPath: containerPath,
                    vaultPreserved: true
                )
            } catch {
                do {
                    try rollbackRestore(
                        containerPath: containerPath,
                        bakPath: bakURL,
                        checkpoint: checkpoint,
                        preMetrics: preMetrics
                    )
                } catch let rollbackError {
                    throw AVXVaultError.restoreRollbackFailed(
                        residualPath: bakURL,
                        detail: "\(error.localizedDescription) | \(rollbackError.localizedDescription)"
                    )
                }
                throw AVXVaultError.restoreFailedRolledBack(error.localizedDescription)
            }
        }
    }

    private static func rollbackRestore(
        containerPath: String,
        bakPath: String,
        checkpoint: RestoreCheckpoint,
        preMetrics: [String: Metrics]
    ) throws {
        let fm = FileManager.default
        var problems: [String] = []

        // Reverse order: remove newly cloned trees first, then put originals back.
        for rel in AVXVaultCore.rollbackRelativeOrder(for: checkpoint.staged) {
            guard let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true) else {
                problems.append(rel + ":unsafe-target")
                continue
            }
            if checkpoint.installedTargets.contains(rel), lstatExists(live) {
                do { try fm.removeItem(atPath: live) } catch { problems.append(rel + ":remove-new-failed") }
            }
        }

        for rel in AVXVaultCore.rollbackRelativeOrder(for: AVXVaultCore.stagedSubdirectories) {
            guard checkpoint.movedOriginals.contains(rel) else { continue }
            let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true)!
            let backupItem = (bakPath as NSString).appendingPathComponent(rel)
            guard lstatExists(backupItem) else {
                problems.append(rel + ":backup-missing")
                continue
            }
            do {
                try fm.createDirectory(
                    atPath: (live as NSString).deletingLastPathComponent,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
                if lstatExists(live) { try fm.removeItem(atPath: live) }
                try fm.moveItem(atPath: backupItem, toPath: live)
                var st = stat()
                guard lstat(live, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
                    problems.append(rel + ":restored-kind-mismatch")
                    continue
                }
                var verifyWAL: [String] = []
                let restoredMetrics = try inspectTree(at: live, collectActiveWALInto: &verifyWAL).metrics
                if let expected = preMetrics[rel], restoredMetrics != expected {
                    problems.append(rel + ":restored-metrics-mismatch")
                }
            } catch {
                problems.append(rel + ":move-back-failed")
            }
        }

        // Verify directories that originally did not exist are absent again.
        for rel in checkpoint.staged where !checkpoint.movedOriginals.contains(rel) {
            if let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true),
               lstatExists(live) {
                problems.append(rel + ":should-be-absent")
            }
        }
        guard problems.isEmpty else {
            throw AVXVaultError.residualRecoveryFailed(problems.joined(separator: ", "))
        }
        // Only empty directory skeletons may remain inside bak at this point.
        if lstatExists(bakPath) {
            try? fm.removeItem(atPath: bakPath)
        }
    }

    // MARK: - Recover interrupted residual scene

    static func recoverResidualBackup(bundleID: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            try recoverResidualSync(bundleID: bundleID)
        }.value
    }

    private static func recoverResidualSync(bundleID: String) throws {
        guard !AVXVaultCore.isProtectedBundleID(bundleID) else {
            throw AVXVaultError.protectedApp(bundleID)
        }
        if AppRunStateProbe.isRunning(bundleID: bundleID) {
            throw AVXVaultError.appRunning(bundleID)
        }
        guard let containerPath = ContainerStore.resolveAppContainerPath(bundleID: bundleID) else {
            throw AVXVaultError.containerNotFound(bundleID)
        }
        try validateContainerRoot(containerPath)

        try SandboxAccess.withGrant(directory: containerPath, writable: true) {
            if AppRunStateProbe.isRunning(bundleID: bundleID) {
                throw AVXVaultError.appRunning(bundleID)
            }
            let fm = FileManager.default
            let bakPath = (containerPath as NSString).appendingPathComponent(AVXVaultCore.residualBakName)
            var st = stat()
            guard lstat(bakPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AVXVaultError.vaultMissing(bakPath)
            }
            let quarantinePath = (bakPath as NSString)
                .appendingPathComponent(".3106_recover_quarantine_\(UUID().uuidString)")
            var movedToLive: [String] = []
            var movedToQuarantine: [String] = []
            do {
                for rel in AVXVaultCore.stagedSubdirectories {
                    let backupItem = (bakPath as NSString).appendingPathComponent(rel)
                    guard lstatExists(backupItem) else { continue }
                    var itemStat = stat()
                    guard lstat(backupItem, &itemStat) == 0, (itemStat.st_mode & S_IFMT) == S_IFDIR else {
                        throw AVXVaultError.unsafeContainer(backupItem)
                    }
                    let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true)!
                    if lstatExists(live) {
                        let quarantineItem = (quarantinePath as NSString).appendingPathComponent(rel)
                        try fm.createDirectory(
                            atPath: (quarantineItem as NSString).deletingLastPathComponent,
                            withIntermediateDirectories: true,
                            attributes: nil
                        )
                        try fm.moveItem(atPath: live, toPath: quarantineItem)
                        movedToQuarantine.append(rel)
                    }
                    try fm.createDirectory(
                        atPath: (live as NSString).deletingLastPathComponent,
                        withIntermediateDirectories: true,
                        attributes: nil
                    )
                    try fm.moveItem(atPath: backupItem, toPath: live)
                    movedToLive.append(rel)
                }
                // Displaced half-written trees live only in our private quarantine folder.
                // Delete that quarantine, then only remove bak if no unknown
                // user files remain inside it (plus tidy empty Library skeleton).
                if lstatExists(quarantinePath) { try fm.removeItem(atPath: quarantinePath) }
                let bakLibrary = (bakPath as NSString).appendingPathComponent("Library")
                if let libraryItems = try? fm.contentsOfDirectory(atPath: bakLibrary), libraryItems.isEmpty {
                    try? fm.removeItem(atPath: bakLibrary)
                }
                if let remaining = try? fm.contentsOfDirectory(atPath: bakPath), remaining.isEmpty {
                    try fm.removeItem(atPath: bakPath)
                }
            } catch {
                for rel in movedToLive.reversed() {
                    if let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true),
                       lstatExists(live) {
                        try? fm.removeItem(atPath: live)
                    }
                }
                for rel in movedToQuarantine.reversed() {
                    let qItem = (quarantinePath as NSString).appendingPathComponent(rel)
                    if let live = validatedTargetPath(containerPath: containerPath, relative: rel, allowMissing: true),
                       lstatExists(qItem) {
                        try? fm.createDirectory(atPath: (live as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: nil)
                        try? fm.moveItem(atPath: qItem, toPath: live)
                    }
                }
                throw AVXVaultError.residualRecoveryFailed(error.localizedDescription)
            }
        }
    }

    // MARK: - Release snapshot

    static func deleteSnapshot(id: String) throws {
        guard UUID(uuidString: id) != nil else { throw AVXVaultError.invalidSnapshotID }
        // Only delete a UUID directory that appears in the current index and is
        // a non-symlink direct child of Documents/APFSStagingVault.
        guard let indexed = listSnapshots().first(where: {
            $0.id.caseInsensitiveCompare(id) == .orderedSame
        }) else { return }
        let expectedRoot = vaultRootURL.standardizedFileURL.path
        let directory = indexed.directoryURL.standardizedFileURL
        guard directory.deletingLastPathComponent().path == expectedRoot,
              AVXVaultCore.isSafeSnapshotDirectoryName(directory.lastPathComponent),
              !isSymlink(directory.path) else {
            throw AVXVaultError.unsafeContainer(directory.path)
        }
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: - No-follow tree inspection and CoW cloning

    private static func inspectTree(
        at rootPath: String,
        collectActiveWALInto activeWAL: inout [String]
    ) throws -> TreeScan {
        var result = TreeScan(metrics: Metrics(), containsSymlink: false)
        let now = Date()
        try walkTree(rootPath: rootPath, depth: 0, now: now, activeWAL: &activeWAL, scan: &result)
        return result
    }

    private static func walkTree(
        rootPath: String,
        depth: Int,
        now: Date,
        activeWAL: inout [String],
        scan: inout TreeScan
    ) throws {
        guard depth <= AVXVaultCore.maximumTreeDepth else {
            throw AVXVaultError.unsafeContainer("Maximum directory depth (128) exceeded at \(rootPath)")
        }
        var st = stat()
        guard lstat(rootPath, &st) == 0 else {
            throw AVXVaultError.vaultMissing(rootPath)
        }
        let disposition = AVXVaultCore.entryDisposition(mode: st.st_mode)
        switch disposition {
        case .makeDirectory:
            scan.metrics.itemCount += 1
            let names = try FileManager.default.contentsOfDirectory(atPath: rootPath)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for name in names {
                let child = (rootPath as NSString).appendingPathComponent(name)
                try walkTree(rootPath: child, depth: depth + 1, now: now, activeWAL: &activeWAL, scan: &scan)
            }
        case .cloneRegularFile:
            scan.metrics.itemCount += 1
            scan.metrics.fileCount += 1
            scan.metrics.logicalByteSize += Int64(clamping: st.st_size)
            let name = (rootPath as NSString).lastPathComponent
            if AVXVaultCore.isWALFileName(name) {
                let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
                    + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
                if AVXVaultCore.isActiveWALModification(modificationDate: modified, now: now) {
                    activeWAL.append(rootPath)
                }
            }
        case .cloneSymlinkTextOnly:
            scan.metrics.itemCount += 1
            scan.containsSymlink = true
        case .skipUnsupported:
            // Sockets and FIFOs are not application data and are never followed/copied.
            break
        }
    }

    private static func cloneSubtreeVerified(
        from source: String,
        to destination: String,
        expected: Metrics,
        progress: (@Sendable (Int) -> Void)?
    ) throws {
        var ignoredWAL: [String] = []
        let scan = try inspectTree(at: source, collectActiveWALInto: &ignoredWAL)

        // Fast path: whole-directory APFS clone when there are no symlinks, then
        // immediately verify manifest metrics. Any clonefile error (EXDEV, etc.)
        // removes partial output and falls back to FileManager/copyfile per item.
        if !scan.containsSymlink {
            if avxClonePath(source, destination) == 0 {
                let actual = try? inspectTree(at: destination, collectActiveWALInto: &ignoredWAL).metrics
                if actual == expected {
                    progress?(expected.itemCount)
                    return
                }
                try? FileManager.default.removeItem(atPath: destination)
            } else if lstatExists(destination) {
                try? FileManager.default.removeItem(atPath: destination)
            }
        }

        var completed = 0
        try cloneRecursively(from: source, to: destination, depth: 0, completed: &completed) { count in
            progress?(count)
        }
        var verifyWAL: [String] = []
        let actual = try inspectTree(at: destination, collectActiveWALInto: &verifyWAL).metrics
        guard actual == expected else {
            throw AVXVaultError.integrityMismatch(source)
        }
    }

    private static func cloneRecursively(
        from source: String,
        to destination: String,
        depth: Int,
        completed: inout Int,
        progress: (Int) -> Void
    ) throws {
        guard depth <= AVXVaultCore.maximumTreeDepth else {
            throw AVXVaultError.unsafeContainer("Maximum copy depth exceeded")
        }
        var st = stat()
        guard lstat(source, &st) == 0 else { throw AVXVaultError.vaultMissing(source) }
        switch AVXVaultCore.entryDisposition(mode: st.st_mode) {
        case .makeDirectory:
            try FileManager.default.createDirectory(
                atPath: destination,
                withIntermediateDirectories: false,
                attributes: nil
            )
            let names = try FileManager.default.contentsOfDirectory(atPath: source)
            for name in names {
                try cloneRecursively(
                    from: (source as NSString).appendingPathComponent(name),
                    to: (destination as NSString).appendingPathComponent(name),
                    depth: depth + 1,
                    completed: &completed,
                    progress: progress
                )
            }
            completed += 1
            progress(completed)
        case .cloneRegularFile:
            if avxClonePath(source, destination) != 0 {
                if lstatExists(destination) { try FileManager.default.removeItem(atPath: destination) }
                try FileManager.default.copyItem(atPath: source, toPath: destination)
            }
            completed += 1
            progress(completed)
        case .cloneSymlinkTextOnly:
            let linkText = try readLinkText(source, sizeHint: Int(st.st_size))
            guard linkText.withCString({ target in
                destination.withCString { dst in symlink(target, dst) }
            }) == 0 else {
                throw AVXVaultError.unsafeContainer("symlink: \(destination)")
            }
            completed += 1
            progress(completed)
        case .skipUnsupported:
            break
        }
    }

    private static func avxClonePath(_ source: String, _ destination: String) -> Int32 {
        source.withCString { src in
            destination.withCString { dst in
                avxCClonefile(src, dst, avxCloneNoFollowFlag)
            }
        }
    }

    private static func readLinkText(_ path: String, sizeHint: Int) throws -> String {
        let capacity = max(sizeHint + 2, 256)
        var buffer = [CChar](repeating: 0, count: capacity)
        let length = path.withCString { ptr in readlink(ptr, &buffer, capacity) }
        guard length >= 0 else { throw AVXVaultError.unsafeContainer(path) }
        let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: - Path and filesystem guards

    private static func validateContainerRoot(_ containerPath: String) throws {
        var st = stat()
        guard lstat(containerPath, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR else {
            throw AVXVaultError.unsafeContainer(containerPath)
        }
        let resolved = URL(fileURLWithPath: containerPath).resolvingSymlinksInPath().standardizedFileURL.path
        guard resolved.count > 1, !resolved.isEmpty else {
            throw AVXVaultError.unsafeContainer(containerPath)
        }
    }

    private static func validatedTargetPath(
        containerPath: String,
        relative: String,
        allowMissing: Bool
    ) -> String? {
        let canonicalRoot = URL(fileURLWithPath: containerPath).resolvingSymlinksInPath().standardizedFileURL.path
        guard AVXVaultCore.isAllowedSubdirectory(relative),
              let candidate = AVXVaultCore.containedPath(root: canonicalRoot, relativePath: relative) else {
            return nil
        }
        var rootStat = stat()
        guard lstat(canonicalRoot, &rootStat) == 0, (rootStat.st_mode & S_IFMT) != S_IFLNK else {
            return nil
        }
        let resolvedCandidate = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().standardizedFileURL.path
        if allowMissing {
            // Even for an absent leaf, verify its nearest existing parent resolves inside root.
            var probe = resolvedCandidate
            while !lstatExists(probe), probe.count > canonicalRoot.count {
                probe = (probe as NSString).deletingLastPathComponent
            }
            guard probe == canonicalRoot || probe.hasPrefix(canonicalRoot + "/") else { return nil }
        } else {
            guard resolvedCandidate.hasPrefix(canonicalRoot + "/") else { return nil }
        }
        if lstatExists(candidate) {
            var st = stat()
            guard lstat(candidate, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return nil }
        }
        return candidate
    }

    private static func lstatExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func ensureVaultRoot() -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: vaultRootURL, withIntermediateDirectories: true)
            excludeFromBackup(vaultRootURL)
            return true
        } catch {
            return false
        }
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private static func displayTitle(for bundleID: String) -> String {
        let candidates = ContainerStore.installedAppsFromAPI()
        if let match = candidates.first(where: { $0.bundleID == bundleID }), !match.name.isEmpty {
            return match.name
        }
        return bundleID
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
