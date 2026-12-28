import Foundation
import Darwin

/// Defense-in-depth safety layer for the limited cleaner, ported from
/// WQManager's WQMSafetyPolicy + WQCacheSafety design:
/// - protected absolute-path blacklist (component-prefix matching, so
///   "/var/db2" can never satisfy a "/var/db" prefix check)
/// - (st_dev, st_ino) identity snapshots taken at scan time and re-validated
///   right before deletion (TOCTOU protection)
/// - a three-stage confirmation gate bound to a per-operation identifier.
///
/// The per-app relative allowlist (`Library/Caches`, `tmp`) still lives in
/// `LimitedCleanerService.allowedRelativeDirectories` and is unchanged; this
/// policy only hardens what may pass through it.
enum CleanerSafetyPolicy {

    // MARK: - Protected absolute paths

    /// Absolute paths that must never be touched by the cleaner, even if a
    /// container root check somehow passes. Component-prefix matched.
    static let protectedAbsolutePaths: [String] = [
        "/var/db",
        "/private/var/db",
        "/var/MobileAsset",
        "/private/var/MobileAsset",
        "/var/db/uuidtext",
        "/private/var/db/uuidtext",
        "/var/mobile/Library/Caches",
        "/private/var/mobile/Library/Caches",
        "/var/mobile/Library/Safari",
        "/private/var/mobile/Library/Safari",
        "/private/var/containers/Data/System",
        "/private/var/containers/Shared/SystemGroup",
        "/private/var/mobile/Containers/Data/InternalDaemon",
        "/var/containers/Data/System",
        "/var/containers/Shared/SystemGroup",
        "/var/mobile/Containers/Data/InternalDaemon",
    ]

    /// Bundle IDs the cleaner must never select or clean (port of Erosion's
    /// protectedBundleIDs, extended for 3106).
    static let protectedBundleIDs: Set<String> = [
        "com.qingtang.3106",
        "com.apple.springboard",
        "com.apple.Preferences",
        "com.apple.mobilephone",
        "com.apple.PosterBoard",
        "com.apple.mobileslideshow",
        "com.apple.WebKit.WebContent",
    ]

    // MARK: - Path checks

    private static func hasComponentPrefix(path: String, prefix: String) -> Bool {
        if path == prefix { return true }
        return path.hasPrefix(prefix + "/")
    }

    /// Normalize with the filesystem's canonical spelling where possible so
    /// "/var" vs "/private/var" aliases compare correctly.
    private static func canonicalize(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(standardized, &resolved) != nil {
            return String(cString: resolved)
        }
        // Missing final component is fine for a planned (not yet existing)
        // target; standardizing the parent keeps alias detection mostly right.
        return standardized
    }

    /// True when the path (or any ancestor) is in the protected list. Refuses
    /// relative paths, "/" itself, and any component named "." or "..".
    /// Traversal components are checked on the RAW path first: canonicalizing
    /// before the check would silently resolve them away.
    static func isProtectedSystemPath(_ rawPath: String) -> Bool {
        guard rawPath.hasPrefix("/"), rawPath != "/" else { return true }
        let rawComponents = rawPath.split(separator: "/").map(String.init)
        if rawComponents.isEmpty { return true }
        if rawComponents.contains(".") || rawComponents.contains("..") { return true }

        let path = canonicalize(rawPath)
        let components = path.split(separator: "/").map(String.init)
        if components.isEmpty { return true }

        var prefix = ""
        for component in components {
            prefix += "/" + component
            for protectedPath in protectedAbsolutePaths {
                if hasComponentPrefix(path: prefix, prefix: protectedPath) {
                    return true
                }
            }
        }
        return false
    }

    /// True when the bundle is excluded from cleaning regardless of state.
    static func isProtectedBundle(_ bundleID: String) -> Bool {
        protectedBundleIDs.contains(bundleID)
            || protectedBundleIDs.contains(where: { $0.lowercased() == bundleID.lowercased() })
    }

    /// Apple system apps / SpringBoard / Preferences / PosterBoard are outside
    /// the cleaner's default scope (WQManager SAFETY.md). Pure string check.
    static func isSystemBundle(_ bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("com.apple.") || lower == "com.apple" || lower.hasPrefix("apple.")
    }

    /// Default scope: user-installed third-party apps only, minus protected IDs.
    static func isThirdPartyCleanableBundle(_ bundleID: String) -> Bool {
        !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isProtectedBundle(bundleID)
            && !isSystemBundle(bundleID)
    }

    /// Pure path normalizer for cleaner policy: rejects empty/non-absolute paths,
    /// backslashes, NUL/control characters, and raw `.` / `..` components before
    /// mapping `/var` to `/private/var` and standardizing. Does NOT call realpath,
    /// so it is deterministic for planned (possibly missing) paths in tests.
    static func normalizedCleanerPath(_ rawPath: String) -> String? {
        guard rawPath.hasPrefix("/"), !rawPath.contains("\\"),
              !rawPath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        let rawSegments = rawPath.components(separatedBy: "/").filter { !$0.isEmpty }
        guard !rawSegments.isEmpty,
              !rawSegments.contains("."),
              !rawSegments.contains("..") else { return nil }
        var mapped = rawPath
        if mapped == "/var" || mapped.hasPrefix("/var/") {
            mapped = "/private" + mapped
        }
        let standardized = (mapped as NSString).standardizingPath
        guard standardized.hasPrefix("/"), standardized != "/" else { return nil }
        return standardized
    }

    /// Pure containment rule: `path` (canonicalized) must equal or lie strictly
    /// below one of `allowedRootPrefixes` (also canonicalized), and must not be a
    /// protected system path. Sibling prefixes (`/root/A` vs `/root/AB`) do not match.
    static func isAllowedCleanerTargetPath(
        _ path: String,
        allowedRootPrefixes: [String]
    ) -> Bool {
        guard let normalized = normalizedCleanerPath(path),
              !allowedRootPrefixes.isEmpty,
              !isProtectedSystemPath(normalized),
              FileEditSafetyPolicy.blockedReason(for: normalized) == nil else {
            return false
        }
        for rawRoot in allowedRootPrefixes {
            guard let root = normalizedCleanerPath(rawRoot), root != "/" else { continue }
            if normalized == root || normalized.hasPrefix(root + "/") {
                return true
            }
        }
        return false
    }

    /// Pure combined decision for a cleaner target given scan/execution context.
    static func canCleanTarget(
        bundleID: String,
        isRunning: Bool,
        targetPath: String,
        allowedRootPrefixes: [String]
    ) -> Bool {
        guard isThirdPartyCleanableBundle(bundleID), !isRunning else { return false }
        return isAllowedCleanerTargetPath(targetPath, allowedRootPrefixes: allowedRootPrefixes)
    }

    /// Pure: normalizes, deduplicates, and drops any sub-root that lies inside
    /// (or equals) an already kept root so overlapping targets never clean twice.
    static func normalizedNonOverlappingSubroots(_ paths: [String]) -> [String] {
        let normalized = Array(Set(paths.compactMap { normalizedCleanerPath($0) }))
            .sorted { left, right in
                let lc = left.split(separator: "/").count
                let rc = right.split(separator: "/").count
                return lc != rc ? lc < rc : left < right
            }
        var kept: [String] = []
        for candidate in normalized where !kept.contains(where: { candidate.hasPrefix($0 + "/") || candidate == $0 }) {
            kept.append(candidate)
        }
        return kept
    }

    /// True only for a direct user-app data container root:
    /// `/private/var/mobile/Containers/Data/Application/<UUID>` (also accepts `/var` spelling).
    static func isUserApplicationContainerRoot(_ rawPath: String) -> Bool {
        guard let normalized = normalizedCleanerPath(rawPath) else { return false }
        let prefix = "/private/var/mobile/Containers/Data/Application/"
        guard normalized.hasPrefix(prefix) else { return false }
        let rest = String(normalized.dropFirst(prefix.count))
        return !rest.isEmpty && !rest.contains("/") && rest != "." && rest != ".."
    }

    /// Single-source canonical user-app container root: lexically normalizes
    /// (`/var` → `/private/var`, `.`/`..` handling) once and checks the root
    /// shape on THAT exact canonical string. Callers build any validator URL
    /// from the returned string rather than `URL.standardizedFileURL`, so a
    /// pre-check (`isApplicationContainerPath`) and scan-time root checks can
    /// never disagree on the same input path.
    static func canonicalApplicationContainerRoot(_ rawPath: String) -> String? {
        guard let canonical = normalizedCleanerPath(rawPath),
              isUserApplicationContainerRoot(canonical) else { return nil }
        return canonical
    }

    /// A planned cleanup target: relative allowlist entry inside a container.
    struct PlannedTarget {
        let containerRoot: String
        let relativePath: String
        let absolutePath: String
        var bundleID: String?
        /// `(dev, ino)` of the resolved directory at scan time (nil when missing).
        var identity: FileIdentitySnapshot?

        init(
            containerRoot: String,
            relativePath: String,
            absolutePath: String,
            bundleID: String? = nil,
            identity: FileIdentitySnapshot? = nil
        ) {
            self.containerRoot = containerRoot
            self.relativePath = relativePath
            self.absolutePath = absolutePath
            self.bundleID = bundleID
            self.identity = identity
        }

        static func build(
            containerRoot: String,
            relativePath: String,
            bundleID: String? = nil
        ) -> PlannedTarget? {
            if let bundleID, isProtectedBundle(bundleID) { return nil }
            guard let normalizedRoot = CleanerSafetyPolicy.normalizedCleanerPath(containerRoot)
            else { return nil }
            let root = (containerRoot as NSString).standardizingPath
            guard root.hasPrefix("/"), root != "/" else { return nil }
            let rawSegments = relativePath.components(separatedBy: "/")
            let components = relativePath.split(separator: "/").map(String.init)
            guard !components.isEmpty,
                  !relativePath.contains("\\"),
                  !relativePath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !rawSegments.contains(where: { $0 == "." || $0 == ".." }),
                  relativePath.split(separator: "/", omittingEmptySubsequences: false).count == components.count,
                  !normalizedRoot.isEmpty
            else { return nil }
            let absolute = components.reduce(root) {
                ($0 as NSString).appendingPathComponent($1)
            }
            guard absolute.hasPrefix(root + "/") else { return nil }
            let identity = FileIdentitySnapshot.captureResolved(atPath: absolute)
            return PlannedTarget(
                containerRoot: root,
                relativePath: relativePath,
                absolutePath: absolute,
                bundleID: bundleID,
                identity: identity
            )
        }
    }

    enum TargetCheckResult: Equatable {
        case allowed
        case rejected(reason: TargetRejectReason)
    }

    enum TargetRejectReason: Equatable {
        case protectedSystemPath
        case protectedBundle
        case scopeNotAllowed
        case symlinkEscapesContainer
        case identityChanged
        case malformedPath
    }

    /// Full pre-clean validation of one planned target. Runs the blacklist,
    /// then verifies (via lstat, no symlinks followed) that every existing
    /// component of the path stays inside the container root.
    static func checkTarget(
        _ target: PlannedTarget,
        snapshot: FileIdentitySnapshot?
    ) -> TargetCheckResult {
        guard target.absolutePath.hasPrefix("/"),
              target.absolutePath.hasPrefix(target.containerRoot + "/") else {
            return .rejected(reason: .malformedPath)
        }
        if let bundleID = target.bundleID, isProtectedBundle(bundleID) {
            return .rejected(reason: .protectedBundle)
        }
        if isProtectedSystemPath(target.absolutePath) {
            return .rejected(reason: .protectedSystemPath)
        }

        // Walk every component without following symlinks. `Library/Caches`
        // is frequently a symlink INSIDE the container; that is allowed, but
        // only when the resolved destination stays within the container root.
        // System-path ancestors need separate handling (issue #3): /var is
        // itself a symlink to /private/var, so a component ABOVE the root
        // legitimately resolves outside it — but only components that are a
        // path-prefix of the root may do so. A symlink below the root (e.g.
        // Caches -> /private/var) must never be excused by that ancestor rule.
        let resolvedRootPath = (target.containerRoot as NSString).resolvingSymlinksInPath
        let components = target.absolutePath.split(separator: "/").map(String.init)
        var prefix = ""
        for component in components {
            prefix += "/" + component
            var st = stat()
            if lstat(prefix, &st) != 0 {
                // Missing final component is acceptable (nothing to clean).
                if errno == ENOENT && prefix == target.absolutePath { continue }
                return .rejected(reason: .malformedPath)
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                let resolved = (prefix as NSString).resolvingSymlinksInPath
                let atOrBelowRoot = prefix == target.containerRoot ||
                    prefix.hasPrefix(target.containerRoot + "/")
                if atOrBelowRoot {
                    // Below the root: the resolved destination must stay inside.
                    if !LaunchServicesStore.isPath(resolved, containedIn: target.containerRoot) {
                        return .rejected(reason: .symlinkEscapesContainer)
                    }
                } else {
                    // Above the root (system path like /var): fine while it
                    // still leads to the container root in resolved space.
                    if !LaunchServicesStore.isPath(resolvedRootPath, containedIn: resolved) {
                        return .rejected(reason: .symlinkEscapesContainer)
                    }
                }
            }
        }

        if let snapshot,
           !snapshot.matchesCurrentPath(target.absolutePath) {
            return .rejected(reason: .identityChanged)
        }
        if let identity = target.identity,
           !identity.matchesResolvedPath(target.absolutePath) {
            return .rejected(reason: .identityChanged)
        }
        return .allowed
    }

    // MARK: - Identity snapshots (TOCTOU protection)

    struct FileIdentitySnapshot: Equatable, Codable {
        let device: dev_t
        let inode: ino_t
        let existed: Bool

        static func capture(atPath path: String) -> FileIdentitySnapshot {
            var st = stat()
            if lstat(path, &st) == 0 {
                return FileIdentitySnapshot(
                    device: st.st_dev, inode: st.st_ino, existed: true
                )
            }
            return FileIdentitySnapshot(device: 0, inode: 0, existed: false)
        }

        /// Captures `(dev, ino)` of the resolved target directory (`stat`, so an
        /// in-container symlink like `Library/Caches -> tmp-cache` records the
        /// inode of the directory a dirfd `fstat` will later observe).
        static func captureResolved(atPath path: String) -> FileIdentitySnapshot {
            var st = stat()
            if stat(path, &st) == 0 {
                return FileIdentitySnapshot(
                    device: st.st_dev, inode: st.st_ino, existed: true
                )
            }
            return FileIdentitySnapshot(device: 0, inode: 0, existed: false)
        }

        func matchesResolvedPath(_ path: String) -> Bool {
            var st = stat()
            let ok = stat(path, &st) == 0
            if !existed { return !ok }
            guard ok else { return false }
            return st.st_dev == device && st.st_ino == inode
        }

        /// Re-stat and compare identity. A file that existed at scan time
        /// must keep the same (dev, ino) to be touched now; a file that was
        /// missing at scan time must still be missing (or, if it appeared,
        /// it is treated as changed and skipped).
        func matchesCurrentPath(_ path: String) -> Bool {
            var st = stat()
            let ok = lstat(path, &st) == 0
            if !existed { return !ok }
            guard ok else { return false }
            return st.st_dev == device && st.st_ino == inode
        }
    }

    // MARK: - Three-stage confirmation gate

    /// Port of WQManager's WQMConfirmationGate: cleaning may only run after
    /// an explicit scope acknowledgement followed by authorization, both
    /// bound to the same operation identifier, in order. Out-of-order or
    /// cross-operation calls are rejected, so a UI cannot accidentally skip
    /// the confirmation sheet.
    final class ConfirmationGate {
        enum Stage: Equatable {
            case idle
            case scopeAcknowledged
            case authorized
        }

        private let lock = NSLock()
        private var operationID: String?
        private var stage: Stage = .idle

        func begin(operationID: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard stage == .idle else { return false }
            self.operationID = operationID
            stage = .scopeAcknowledged
            return true
        }

        func acknowledgeScope(operationID: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard stage == .scopeAcknowledged,
                  self.operationID == operationID else { return false }
            stage = .authorized
            return true
        }

        func authorize(operationID: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard stage == .authorized,
                  self.operationID == operationID else { return false }
            return true
        }

        func finish(operationID: String) {
            lock.lock(); defer { lock.unlock() }
            guard self.operationID == operationID else { return }
            self.operationID = nil
            stage = .idle
        }

        func cancel() {
            lock.lock(); defer { lock.unlock() }
            self.operationID = nil
            stage = .idle
        }
    }
}
