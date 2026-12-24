import Foundation

/// Dual-container resolution for the migration engine. Thin over the
/// existing single-app primitives: two resolveAppContainerPath calls plus
/// two root grants held for the task's lifetime (the pattern
/// AppSaveBackupService already uses for one root).
enum MigrationAppResolver {

    struct ResolvedPair {
        let sourceBundleID: String
        let targetBundleID: String
        let sourcePath: String
        let targetPath: String
        /// Grant handles to release when the task ends (may be empty when
        /// the backend needs no grants).
        let grants: [Int64]
        /// Fresh InstalledApp values whose containerPath matches the granted
        /// paths above — always pass these (not stale picker structs) to
        /// engine.prepare / pre-snapshot.
        let freshSource: InstalledApp
        let freshTarget: InstalledApp

        init(sourceBundleID: String, targetBundleID: String,
             sourcePath: String, targetPath: String, grants: [Int64],
             freshSource: InstalledApp? = nil, freshTarget: InstalledApp? = nil) {
            self.sourceBundleID = sourceBundleID
            self.targetBundleID = targetBundleID
            self.sourcePath = sourcePath
            self.targetPath = targetPath
            self.grants = grants
            self.freshSource = freshSource ?? InstalledApp(
                bundleID: sourceBundleID, name: sourceBundleID,
                containerPath: sourcePath, version: "", icon: nil
            )
            self.freshTarget = freshTarget ?? InstalledApp(
                bundleID: targetBundleID, name: targetBundleID,
                containerPath: targetPath, version: "", icon: nil
            )
        }

        func release() {
            for grant in grants where grant >= 0 {
                SandboxAccess.release(grant)
            }
        }
    }

    /// Re-resolves both containers and takes root grants. Callers must
    /// `release()` — the grants MUST stay held for the whole task lifetime
    /// (prepare, validate, run); releasing mid-task makes every subsequent
    /// container read EPERM on device.
    static func resolve(sourceBundleID: String, targetBundleID: String) throws -> ResolvedPair {
        guard let sourcePath = ContainerStore.resolveAppContainerPath(bundleID: sourceBundleID)
            ?? ContainerStore.resolveAppContainerPathByMetadataScan(bundleID: sourceBundleID) else {
            throw EngineError.containerUnavailable("source: \(sourceBundleID)")
        }
        guard let targetPath = ContainerStore.resolveAppContainerPath(bundleID: targetBundleID)
            ?? ContainerStore.resolveAppContainerPathByMetadataScan(bundleID: targetBundleID) else {
            throw EngineError.containerUnavailable("target: \(targetBundleID)")
        }

        var grants: [Int64] = []
        let sourceGrant = ContainerStore.grantContainerAccess(sourcePath)
        if sourceGrant >= 0 { grants.append(sourceGrant) }
        let targetGrant = ContainerStore.grantContainerAccess(targetPath)
        if targetGrant >= 0 { grants.append(targetGrant) }
        if sourceGrant < 0 || targetGrant < 0 {
            log("migration: container root grant unavailable (source=\(sourceGrant), target=\(targetGrant))")
        }

        let canonicalSource = MigrationPathMath.canonicalContainerPath(sourcePath)
        let canonicalTarget = MigrationPathMath.canonicalContainerPath(targetPath)
        return ResolvedPair(sourceBundleID: sourceBundleID, targetBundleID: targetBundleID,
                            sourcePath: canonicalSource, targetPath: canonicalTarget,
                            grants: grants)
    }

    // MARK: - WeChat convenience ordering (no hardcoded business paths)

    /// True for WeChat and WeChat-clones. Used ONLY for sort priority and a
    /// picker label — never for path assumptions.
    static func isWeChatFamily(_ app: InstalledApp) -> Bool {
        MigrationWeChatPolicy.isWeChatBundle(app.bundleID)
    }

    /// Sorts app lists for the migration picker: WeChat-family first (stable
    /// within groups), then everything else alphabetically.
    static func sortedForPicker(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.sorted { lhs, rhs in
            let l = isWeChatFamily(lhs)
            let r = isWeChatFamily(rhs)
            if l != r { return l }
            if l && r { return lhs.bundleID < rhs.bundleID }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }
}
