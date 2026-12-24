import Foundation

/// Pure policy and manifest types for the local APFS CoW staging vault.
/// Foundation-only so it can be compiled and exercised by the macOS policy harness.
enum AVXVaultCore {
    static let stagedSubdirectories = [
        "Documents",
        "Library/Application Support",
        "Library/Preferences",
    ]
    static let residualBakName = ".3106_pre_restore_bak"
    static let vaultDirectoryName = "APFSStagingVault"
    static let maximumTreeDepth = 128
    static let activeWALThresholdSeconds: TimeInterval = 5

    enum RecoveryDecision: Equatable {
        case proceed
        case abortResidualExists
        case errorVaultMissing
    }

    enum EntryDisposition: Equatable {
        case cloneRegularFile
        case makeDirectory
        case cloneSymlinkTextOnly
        case skipUnsupported
    }

    struct TreeMetrics: Codable, Hashable, Sendable {
        var itemCount: Int = 0
        var fileCount: Int = 0
        var logicalByteSize: Int64 = 0

        static func + (lhs: TreeMetrics, rhs: TreeMetrics) -> TreeMetrics {
            TreeMetrics(
                itemCount: lhs.itemCount + rhs.itemCount,
                fileCount: lhs.fileCount + rhs.fileCount,
                logicalByteSize: lhs.logicalByteSize + rhs.logicalByteSize
            )
        }
    }

    struct Manifest: Codable, Hashable, Sendable {
        var formatVersion: Int
        var id: String
        var sourceBundleID: String
        var displayTitle: String
        var createdAt: Date
        var sourceContainerPath: String
        var stagedSubdirectories: [String]
        var metricsBySubdirectory: [String: TreeMetrics]
        var expectedItemCount: Int
        var verifiedItemCount: Int
        var fileCount: Int
        var logicalByteSize: Int64
        var lastRestoredAt: Date?
        var lastRestoredTargetBundleID: String?
    }

    static func recoveryStateDecision(
        hasResidualBak: Bool,
        vaultExists: Bool
    ) -> RecoveryDecision {
        // Residual evidence takes precedence: never overwrite a half-restored scene,
        // even if the vault manifest itself has also become unreadable.
        if hasResidualBak { return .abortResidualExists }
        guard vaultExists else { return .errorVaultMissing }
        return .proceed
    }

    static func isProtectedBundleID(
        _ bundleID: String,
        currentBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        let normalized = bundleID.lowercased()
        if normalized.contains("qingtang.3106") { return true }
        if let current = currentBundleID?.lowercased(), !current.isEmpty,
           normalized == current {
            return true
        }
        let protectedSystemIDs: Set<String> = [
            "com.apple.springboard",
            "com.apple.posterboard",
            "com.apple.preferences",
            "com.apple.mobilephone",
        ]
        return protectedSystemIDs.contains(normalized)
    }

    static func isAllowedSubdirectory(_ relativePath: String) -> Bool {
        stagedSubdirectories.contains(relativePath) && !hasTraversal(relativePath)
    }

    static func hasTraversal(_ relativePath: String) -> Bool {
        if relativePath.hasPrefix("/") || relativePath.contains("\\") { return true }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return true }
        return parts.contains { part in
            part.isEmpty || part == "." || part == ".."
        }
    }

    static func containedPath(root: String, relativePath: String) -> String? {
        guard !hasTraversal(relativePath) else { return nil }
        let cleanRoot = normalizedRoot(root)
        guard !cleanRoot.isEmpty, cleanRoot != "/" else { return nil }
        let candidate = (cleanRoot as NSString).appendingPathComponent(relativePath)
        return isPath(candidate, insideRoot: cleanRoot) ? candidate : nil
    }

    static func isPath(_ path: String, insideRoot root: String) -> Bool {
        let cleanRoot = normalizedRoot(root)
        guard !cleanRoot.isEmpty, cleanRoot != "/" else { return false }
        return path == cleanRoot || path.hasPrefix(cleanRoot + "/")
    }

    static func isProtectedContainerMetadataPath(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == "Metadata.appinfo" || name == "Metadata.bundle" {
            return true
        }
        guard name == ".com.apple.mobile_container_manager.metadata.plist" else {
            return false
        }
        let normalized = (path as NSString).standardizingPath
        let mobileRoot = "/var/mobile/Containers"
        let privateMobileRoot = "/private/var/mobile/Containers"
        return normalized.hasPrefix(mobileRoot + "/")
            || normalized == mobileRoot
            || normalized.hasPrefix(privateMobileRoot + "/")
            || normalized == privateMobileRoot
    }

    static func isWALFileName(_ name: String) -> Bool {
        name.lowercased().hasSuffix("-wal")
    }

    static func isActiveWALModification(
        modificationDate: Date,
        now: Date = Date(),
        thresholdSeconds: TimeInterval = activeWALThresholdSeconds
    ) -> Bool {
        let age = now.timeIntervalSince(modificationDate)
        return age >= -60 && age <= thresholdSeconds
    }

    static func entryDisposition(mode: UInt16) -> EntryDisposition {
        switch mode & 0o170000 {
        case 0o100000: // regular file
            return .cloneRegularFile
        case 0o040000: // directory
            return .makeDirectory
        case 0o120000: // symbolic link: copy link text only, never target
            return .cloneSymlinkTextOnly
        default:
            return .skipUnsupported
        }
    }

    static func isSafeSnapshotDirectoryName(_ name: String) -> Bool {
        guard let uuid = UUID(uuidString: name), uuid.uuidString.lowercased() == name.lowercased() else {
            return false
        }
        return !name.contains("/") && !name.hasPrefix(".")
    }

    static func rollbackRelativeOrder(for subdirectories: [String]) -> [String] {
        subdirectories.reversed()
    }

    private static func normalizedRoot(_ root: String) -> String {
        var result = (root as NSString).standardizingPath
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
