import Foundation
import Darwin
import ObjectiveC

struct LimitedCleanerUsage: Equatable, Codable {
    let cacheBytes: Int64
    let temporaryBytes: Int64
    let removableItemCount: Int
    /// Directories skipped because they contain `.erosion_adlock`. Their
    /// contents are deliberately excluded from every byte total.
    let lockedDirectoryCount: Int
    /// True when one or more subtree walks hit the entry/time budget and the
    /// totals are partial (never written into `CleanerMeasureCache`).
    let isBudgetLimited: Bool
    /// Scan-time resolved `(dev, ino)` identities keyed by allowlist relative
    /// path, re-verified before any dirfd deletion runs.
    let targetIdentities: [String: CleanerSafetyPolicy.FileIdentitySnapshot]

    init(
        cacheBytes: Int64,
        temporaryBytes: Int64,
        removableItemCount: Int,
        lockedDirectoryCount: Int = 0,
        isBudgetLimited: Bool = false,
        targetIdentities: [String: CleanerSafetyPolicy.FileIdentitySnapshot] = [:]
    ) {
        self.cacheBytes = cacheBytes
        self.temporaryBytes = temporaryBytes
        self.removableItemCount = removableItemCount
        self.lockedDirectoryCount = lockedDirectoryCount
        self.isBudgetLimited = isBudgetLimited
        self.targetIdentities = targetIdentities
    }

    static let empty = LimitedCleanerUsage(
        cacheBytes: 0,
        temporaryBytes: 0,
        removableItemCount: 0
    )

    enum CodingKeys: String, CodingKey {
        case cacheBytes, temporaryBytes, removableItemCount, lockedDirectoryCount
        case isBudgetLimited, targetIdentities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cacheBytes = try c.decode(Int64.self, forKey: .cacheBytes)
        self.temporaryBytes = try c.decode(Int64.self, forKey: .temporaryBytes)
        self.removableItemCount = try c.decode(Int.self, forKey: .removableItemCount)
        self.lockedDirectoryCount = try c.decodeIfPresent(Int.self, forKey: .lockedDirectoryCount) ?? 0
        self.isBudgetLimited = try c.decodeIfPresent(Bool.self, forKey: .isBudgetLimited) ?? false
        self.targetIdentities = try c.decodeIfPresent([String: CleanerSafetyPolicy.FileIdentitySnapshot].self, forKey: .targetIdentities) ?? [:]
    }

    var totalBytes: Int64 {
        cacheBytes + temporaryBytes
    }
}

struct LimitedCleanerResult: Equatable {
    let before: LimitedCleanerUsage
    let after: LimitedCleanerUsage
    let removedItemCount: Int
    let failedItemCount: Int
    /// Top-level items skipped because their subtree contains a
    /// `.erosion_adlock` lock directory.
    let skippedProtectedItemCount: Int
    /// Apps skipped because a live process for their bundle ID was detected.
    let skippedRunningAppCount: Int

    init(
        before: LimitedCleanerUsage,
        after: LimitedCleanerUsage,
        removedItemCount: Int,
        failedItemCount: Int,
        skippedProtectedItemCount: Int = 0,
        skippedRunningAppCount: Int = 0
    ) {
        self.before = before
        self.after = after
        self.removedItemCount = removedItemCount
        self.failedItemCount = failedItemCount
        self.skippedProtectedItemCount = skippedProtectedItemCount
        self.skippedRunningAppCount = skippedRunningAppCount
    }

    var freedBytes: Int64 {
        max(0, before.totalBytes - after.totalBytes)
    }
}

enum LimitedCleanerError: Error, Equatable {
    case unsafeContainerRoot
    case protectedBundle
    case targetOutsideAllowedScope
    /// Sandbox grant failed or directories could not be opened (distinct from
    /// an invalid root or a genuinely empty cache).
    case containerAccessDenied(code: Int64)
}

struct CleanerScanIssueSnapshot: Equatable {
    var containerGrantFailures: Int = 0
    var lastGrantCode: Int64 = 0
    var lastGrantPath: String = ""
    var unreadableDirectoryCount: Int = 0
    var unsafeRootCount: Int = 0

    var hasAccessIssue: Bool {
        containerGrantFailures > 0 || unreadableDirectoryCount > 0 || unsafeRootCount > 0
    }
}

/// Per-scan counters surfaced in Cleaner UI so an authorization failure is
/// never presented to the user as "all apps have 0 bytes of cache".
enum CleanerScanDiagnostics {
    private static let lock = NSLock()
    private static var state = CleanerScanIssueSnapshot()

    static func reset() {
        lock.lock()
        state = CleanerScanIssueSnapshot()
        lock.unlock()
    }

    static func noteGrantFailure(path: String, code: Int64) {
        lock.lock()
        state.containerGrantFailures += 1
        state.lastGrantCode = code
        state.lastGrantPath = path
        lock.unlock()
    }

    static func noteUnreadableDirectory() {
        lock.lock()
        state.unreadableDirectoryCount += 1
        lock.unlock()
    }

    static func noteUnsafeRoot() {
        lock.lock()
        state.unsafeRootCount += 1
        lock.unlock()
    }

    static func snapshot() -> CleanerScanIssueSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }
}

/// Running-app probe via FrontBoardServices `FBSSystemService -pidForApplication:`
/// (same approach as WQManager `wq_process_lookup`). Never kills processes.
enum AppRunStateProbe {
    private typealias SharedServiceFn = @convention(c) (AnyClass, Selector) -> AnyObject?
    private typealias PIDForAppFn = @convention(c) (AnyObject, Selector, NSString) -> Int32

    private struct Bridge {
        let service: AnyObject
        let pidSelector: Selector
        let pidFn: PIDForAppFn
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedBridge: Bridge?
    nonisolated(unsafe) private static var didResolveBridge = false

    private static func resolveBridge() -> Bridge? {
        lock.lock()
        defer { lock.unlock() }
        if didResolveBridge { return cachedBridge }
        didResolveBridge = true

        let handle = dlopen(
            "/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices",
            RTLD_LAZY | RTLD_LOCAL
        )
        guard handle != nil,
              let serviceClass: AnyClass = NSClassFromString("FBSSystemService") else {
            return nil
        }
        let sharedSelector = NSSelectorFromString("sharedService")
        let pidSelector = NSSelectorFromString("pidForApplication:")
        guard let metaClass = object_getClass(serviceClass) else { return nil }
        let sharedIMP = class_getMethodImplementation(metaClass, sharedSelector)
        guard sharedIMP != nil else { return nil }
        let sharedFn = unsafeBitCast(sharedIMP, to: SharedServiceFn.self)
        guard let service = sharedFn(serviceClass, sharedSelector),
              service.responds(to: pidSelector) else { return nil }
        let pidIMP = class_getMethodImplementation(serviceClass, pidSelector)
        guard pidIMP != nil else { return nil }
        cachedBridge = Bridge(
            service: service,
            pidSelector: pidSelector,
            pidFn: unsafeBitCast(pidIMP, to: PIDForAppFn.self)
        )
        return cachedBridge
    }

    /// Returns true ONLY when the service positively reports a live pid > 0.
    /// When FrontBoardServices is unavailable the probe answers `false` (matching
    /// upstream behavior of never blocking cleaning on an unanswerable query).
    static func isRunning(bundleID: String) -> Bool {
        guard !bundleID.isEmpty, let bridge = resolveBridge() else { return false }
        return bridge.pidFn(bridge.service, bridge.pidSelector, bundleID as NSString) > 0
    }
}

enum LimitedCleanerService {
    typealias ContainerRootValidator = (URL) -> Bool

    /// This explicit allowlist is the product boundary. Do not add global `/var`
    /// paths here: this cleaner is intentionally limited to per-app disposable data.
    static let allowedRelativeDirectories = ["Library/Caches", "tmp"]

    /// Budgeted-walk limits (WQManager parity): a single relative directory
    /// walk stops after this many entries or this many seconds, whichever
    /// comes first, and reports what it measured so far.
    static let measureBudgetEntries = 12_000
    static let measureBudgetSeconds: TimeInterval = 0.25
    static let maximumCleanDepth = 128

    /// Result of a budgeted walk: totals plus whether the budget ran out.
    struct BudgetedMeasure {
        let bytes: Int64
        let files: Int
        let budgetExhausted: Bool
        let lockedDirectories: Int

        init(
            bytes: Int64,
            files: Int,
            budgetExhausted: Bool,
            lockedDirectories: Int = 0
        ) {
            self.bytes = bytes
            self.files = files
            self.budgetExhausted = budgetExhausted
            self.lockedDirectories = lockedDirectories
        }
    }

    static func scan(
        containerURL: URL,
        rootValidator: ContainerRootValidator,
        bundleID: String? = nil
    ) throws -> LimitedCleanerUsage {
        let canonicalRoot = try canonicalValidatedRoot(containerURL, rootValidator: rootValidator)
        let containerGrant = ContainerStore.grantContainerAccess(canonicalRoot)
        if containerGrant < 0 {
            CleanerScanDiagnostics.noteGrantFailure(path: canonicalRoot, code: containerGrant)
            log("cleaner: container root grant failed code=\(containerGrant) path=\(canonicalRoot)")
        }
        defer { SandboxAccess.release(containerGrant) }
        var targetGrants: [Int64] = []
        defer {
            for targetGrant in targetGrants {
                SandboxAccess.release(targetGrant)
            }
        }
        for relative in allowedRelativeDirectories {
            let targetPath = (canonicalRoot as NSString).appendingPathComponent(relative)
            let targetGrant = ContainerStore.grantContainerAccess(targetPath)
            if targetGrant >= 0 { targetGrants.append(targetGrant) }
        }

        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isDirectoryKey
        ]

        var identities: [String: CleanerSafetyPolicy.FileIdentitySnapshot] = [:]
        var unreadableTargets = 0
        func measure(_ relative: String) -> BudgetedMeasure {
            let targetPath = (canonicalRoot as NSString).appendingPathComponent(relative)
            let identity = CleanerSafetyPolicy.FileIdentitySnapshot.captureResolved(atPath: targetPath)
            if identity.existed { identities[relative] = identity }

            // Only trust the exact-size cache when it was computed completely.
            if let cached = CleanerMeasureCache.cachedUsage(
                containerPath: canonicalRoot,
                relativePath: relative
            ) {
                let bytes = relative == "Library/Caches"
                    ? cached.cacheBytes : cached.temporaryBytes
                return BudgetedMeasure(
                    bytes: bytes, files: cached.removableItemCount,
                    budgetExhausted: false,
                    lockedDirectories: cached.lockedDirectoryCount
                )
            }
            let preWalkMTime = CleanerMeasureCache.directoryMTime(atPath: targetPath)
            let url = URL(fileURLWithPath: targetPath, isDirectory: true)
            var bytes: Int64 = 0
            var files = 0
            var lockedDirectories = 0
            var exhausted = false
            let deadline = Date().addingTimeInterval(measureBudgetSeconds)

            guard let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: { _, _ in true }
            ) else {
                unreadableTargets += 1
                CleanerScanDiagnostics.noteUnreadableDirectory()
                log("cleaner: directory unreadable path=\(targetPath)")
                return BudgetedMeasure(bytes: 0, files: 0, budgetExhausted: false, lockedDirectories: 0)
            }

            while let item = enumerator.nextObject() as? URL {
                if files >= measureBudgetEntries || Date() >= deadline {
                    exhausted = true
                    break
                }
                guard let values = try? item.resourceValues(forKeys: Set(keys)) else { continue }
                if values.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if values.isDirectory == true {
                    if AdLockSentinel.hasSentinelDirectly(under: item.path) {
                        lockedDirectories += 1
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard values.isRegularFile == true else {
                    enumerator.skipDescendants()
                    continue
                }
                bytes += Int64(values.fileSize ?? 0)
                files += 1
            }
            log("cleaner: measured \(url.path) bytes=\(bytes) files=\(files) exhausted=\(exhausted)")
            if !exhausted, let preWalkMTime {
                CleanerMeasureCache.store(
                    containerPath: canonicalRoot,
                    relativePath: relative,
                    bytes: bytes,
                    files: files,
                    directoryMTime: preWalkMTime,
                    lockedDirectories: lockedDirectories,
                    isBudgetLimited: false
                )
            } else if exhausted {
                CleanerMeasureCache.store(
                    containerPath: canonicalRoot,
                    relativePath: relative,
                    bytes: bytes,
                    files: files,
                    directoryMTime: preWalkMTime,
                    lockedDirectories: lockedDirectories,
                    isBudgetLimited: true
                )
            }
            return BudgetedMeasure(
                bytes: bytes, files: files,
                budgetExhausted: exhausted, lockedDirectories: lockedDirectories
            )
        }

        let caches = measure("Library/Caches")
        let temporary = measure("tmp")
        if unreadableTargets == allowedRelativeDirectories.count {
            // Both cache targets failed to open: this is an access failure,
            // never "0 bytes of cache". Do not cache or report a fake zero.
            let code = containerGrant < 0 ? containerGrant : Int64(-4098)
            throw LimitedCleanerError.containerAccessDenied(code: code)
        }
        return LimitedCleanerUsage(
            cacheBytes: caches.bytes,
            temporaryBytes: temporary.bytes,
            removableItemCount: caches.files + temporary.files,
            lockedDirectoryCount: caches.lockedDirectories + temporary.lockedDirectories,
            isBudgetLimited: caches.budgetExhausted || temporary.budgetExhausted,
            targetIdentities: identities
        )
    }

    static func clean(
        containerURL: URL,
        rootValidator: ContainerRootValidator,
        bundleID: String? = nil,
        expectedTargetIdentities: [String: CleanerSafetyPolicy.FileIdentitySnapshot]? = nil
    ) throws -> LimitedCleanerResult {
        let canonicalRoot = try canonicalValidatedRoot(containerURL, rootValidator: rootValidator)
        if let bundleID {
            guard CleanerSafetyPolicy.isThirdPartyCleanableBundle(bundleID) else {
                throw LimitedCleanerError.protectedBundle
            }
            // Skip live apps — never kill them, never delete their open cache/SQLite files.
            if AppRunStateProbe.isRunning(bundleID: bundleID) {
                log("cleaner: skipped running app \(bundleID)")
                return LimitedCleanerResult(
                    before: .empty,
                    after: .empty,
                    removedItemCount: 0,
                    failedItemCount: 0,
                    skippedProtectedItemCount: 0,
                    skippedRunningAppCount: 1
                )
            }
        }

        let before = try scan(
            containerURL: containerURL,
            rootValidator: rootValidator,
            bundleID: bundleID
        )
        CleanerMeasureCache.removeAll(underContainerPath: canonicalRoot)

        // Hold a root container grant for the entire removal pass (acquired
        // AFTER scan's grants were released so cached hotd0g paths do not
        // collide): directory open(rootFD) needs search/read on the root too.
        let cleanRootGrant = ContainerStore.grantContainerAccess(canonicalRoot)
        defer { SandboxAccess.release(cleanRootGrant) }

        // Keep symlink-grants active for the entire removal pass.
        var targetGrants: [Int64] = []
        defer {
            for targetGrant in targetGrants { SandboxAccess.release(targetGrant) }
        }
        let allowedPrefixes = CleanerSafetyPolicy.normalizedNonOverlappingSubroots(
            allowedRelativeDirectories.map { (canonicalRoot as NSString).appendingPathComponent($0) }
        )
        for prefix in allowedPrefixes {
            let grant = ContainerStore.grantContainerAccess(prefix)
            if grant >= 0 { targetGrants.append(grant) }
        }

        var summary = RemovalSummary()
        try withValidatedRootDescriptor(canonicalRoot, rootValidator: rootValidator) { rootFD in
            for relative in allowedRelativeDirectories {
                let components = relative.split(separator: "/").map(String.init)
                guard let targetPath = normalizedSubPath(root: canonicalRoot, relative: relative),
                      CleanerSafetyPolicy.isAllowedCleanerTargetPath(
                          targetPath,
                          allowedRootPrefixes: allowedPrefixes
                      ) else {
                    summary.failedItemCount += 1
                    continue
                }
                let baseTarget = CleanerSafetyPolicy.PlannedTarget.build(
                    containerRoot: canonicalRoot,
                    relativePath: relative,
                    bundleID: bundleID
                )
                guard let baseTarget,
                      CleanerSafetyPolicy.checkTarget(baseTarget, snapshot: nil) == .allowed else {
                    summary.failedItemCount += 1
                    continue
                }

                // (dev, ino) re-verification: directory replaced since scan is refused.
                let currentIdentity = CleanerSafetyPolicy.FileIdentitySnapshot.captureResolved(atPath: targetPath)
                if let expected = expectedTargetIdentities?[relative] {
                    guard expected.existed == currentIdentity.existed else {
                        summary.failedItemCount += 1
                        continue
                    }
                    if expected.existed, expected != currentIdentity {
                        summary.failedItemCount += 1
                        log("cleaner: identity changed for \(targetPath), refusing clean")
                        continue
                    }
                }
                guard currentIdentity.existed else { continue }

                // Open the directory itself (never following a symlink at open time).
                // If Caches is an in-container symlink (validated by checkTarget above),
                // open its resolved path and verify the opened inode matches (dev, ino).
                let openPath: String
                var lst = stat()
                if lstat(targetPath, &lst) == 0, (lst.st_mode & S_IFMT) == S_IFLNK {
                    let resolved = (targetPath as NSString).resolvingSymlinksInPath
                    let resolvedRoot = (canonicalRoot as NSString).resolvingSymlinksInPath
                    guard LaunchServicesStore.isPath(resolved, containedIn: resolvedRoot) else {
                        summary.failedItemCount += 1
                        continue
                    }
                    openPath = resolved
                } else {
                    openPath = targetPath
                }

                let childFD = openPath.withCString {
                    open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                }
                guard childFD >= 0 else {
                    summary.failedItemCount += 1
                    continue
                }
                var openedStat = stat()
                guard fstat(childFD, &openedStat) == 0,
                      (openedStat.st_mode & S_IFMT) == S_IFDIR,
                      UInt64(openedStat.st_dev) == UInt64(currentIdentity.device),
                      UInt64(openedStat.st_ino) == UInt64(currentIdentity.inode) else {
                    close(childFD)
                    summary.failedItemCount += 1
                    continue
                }
                // Empty relative path never deletes the target root itself — only its contents.
                _ = components
                removeDirectoryContents(
                    childFD,
                    currentPath: openPath,
                    summary: &summary,
                    depth: 0
                )
                close(childFD)
            }
        }

        let after = (try? scan(
            containerURL: containerURL,
            rootValidator: rootValidator,
            bundleID: bundleID
        )) ?? before
        return LimitedCleanerResult(
            before: before,
            after: after,
            removedItemCount: summary.removedItemCount,
            failedItemCount: summary.failedItemCount,
            skippedProtectedItemCount: summary.skippedProtectedItemCount
        )
    }

    private static func normalizedSubPath(root: String, relative: String) -> String? {
        CleanerSafetyPolicy.normalizedCleanerPath((root as NSString).appendingPathComponent(relative))
    }

    // MARK: - Descriptor-relative traversal (O_NOFOLLOW + openat/unlinkat)

    private static func withValidatedRootDescriptor<T>(
        _ rawURL: URL,
        rootValidator: ContainerRootValidator,
        operation: (Int32) throws -> T
    ) throws -> T {
        try withValidatedRootDescriptor(rawURL.path, rootValidator: rootValidator, operation: operation)
    }

    /// Single canonicalization + predicate gate shared by scan, clean and
    /// descriptor traversal. Eliminates the `standardizedFileURL` divergence
    /// where an `isApplicationContainerPath`-approved UUID path was rejected.
    private static func canonicalValidatedRoot(
        _ containerURL: URL,
        rootValidator: ContainerRootValidator
    ) throws -> String {
        guard let canonicalRoot = CleanerSafetyPolicy.canonicalApplicationContainerRoot(containerURL.path),
              rootValidator(URL(fileURLWithPath: canonicalRoot, isDirectory: true)) else {
            CleanerScanDiagnostics.noteUnsafeRoot()
            log("cleaner: canonical root rejected input=\(containerURL.path)")
            throw LimitedCleanerError.unsafeContainerRoot
        }
        return canonicalRoot
    }

    private static func withValidatedRootDescriptor<T>(
        _ rawPath: String,
        rootValidator: ContainerRootValidator,
        operation: (Int32) throws -> T
    ) throws -> T {
        let canonicalRoot = try canonicalValidatedRoot(
            URL(fileURLWithPath: rawPath, isDirectory: true),
            rootValidator: rootValidator
        )
        let descriptor = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            let err = Int64(errno)
            CleanerScanDiagnostics.noteGrantFailure(path: canonicalRoot, code: -err)
            throw LimitedCleanerError.containerAccessDenied(code: -err)
        }
        defer { close(descriptor) }
        return try operation(descriptor)
    }

    private static func removeDirectoryContents(
        _ directoryDescriptor: Int32,
        currentPath: String,
        summary: inout RemovalSummary,
        depth: Int
    ) {
        guard depth < maximumCleanDepth else {
            summary.failedItemCount += 1
            log("cleaner: maximum clean depth reached at \(currentPath)")
            return
        }
        forEachEntry(in: directoryDescriptor) { name, information in
            guard name != AdLockSentinel.fileName else {
                summary.skippedProtectedItemCount += 1
                return
            }
            let format = information.st_mode & S_IFMT
            let childPath = (currentPath as NSString).appendingPathComponent(name)
            switch format {
            case S_IFLNK:
                // Unlink the link itself only — never follow, never recurse.
                if name.withCString({ unlinkat(directoryDescriptor, $0, 0) }) == 0 {
                    summary.removedItemCount += 1
                } else {
                    summary.failedItemCount += 1
                }
            case S_IFDIR:
                guard !AdLockSentinel.containsLockedDirectory(inSubtree: childPath) else {
                    summary.skippedProtectedItemCount += 1
                    log("cleaner: skipped ad-locked subtree \(childPath)")
                    return
                }
                let childDescriptor = name.withCString {
                    openat(
                        directoryDescriptor,
                        $0,
                        O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
                    )
                }
                guard childDescriptor >= 0 else {
                    summary.failedItemCount += 1
                    return
                }
                if AdLockSentinel.hasSentinel(inDirectoryDescriptor: childDescriptor) {
                    summary.skippedProtectedItemCount += 1
                    close(childDescriptor)
                    return
                }
                var preDelete = stat()
                guard fstat(childDescriptor, &preDelete) == 0,
                      preDelete.st_dev == information.st_dev,
                      preDelete.st_ino == information.st_ino else {
                    close(childDescriptor)
                    summary.failedItemCount += 1
                    return
                }
                removeDirectoryContents(
                    childDescriptor,
                    currentPath: childPath,
                    summary: &summary,
                    depth: depth + 1
                )
                close(childDescriptor)
                if name.withCString({ unlinkat(directoryDescriptor, $0, AT_REMOVEDIR) }) != 0 {
                    // Non-empty (skipped protected items) or already removed is expected here.
                    summary.failedItemCount += 1
                } else {
                    summary.removedItemCount += 1
                }
            case S_IFREG:
                if name.withCString({ unlinkat(directoryDescriptor, $0, 0) }) == 0 {
                    summary.removedItemCount += 1
                } else {
                    summary.failedItemCount += 1
                }
            default:
                // Sockets, devices, FIFOs: skip non-regular unexpected types.
                summary.failedItemCount += 1
            }
        }
    }

    private static func forEachEntry(
        in directoryDescriptor: Int32,
        body: (String, stat) -> Void
    ) {
        let iterationDescriptor = dup(directoryDescriptor)
        guard iterationDescriptor >= 0,
              let directory = fdopendir(iterationDescriptor) else {
            if iterationDescriptor >= 0 { close(iterationDescriptor) }
            return
        }
        defer { closedir(directory) }

        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            guard name != ".", name != ".." else { continue }

            var information = stat()
            let status = name.withCString {
                fstatat(directoryDescriptor, $0, &information, AT_SYMLINK_NOFOLLOW)
            }
            guard status == 0 else { continue }
            body(name, information)
        }
    }
}

private struct RemovalSummary {
    var removedItemCount = 0
    var failedItemCount = 0
    var skippedProtectedItemCount = 0
}
