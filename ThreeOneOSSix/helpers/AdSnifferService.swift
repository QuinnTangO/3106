import Foundation
import Darwin

// MARK: - Shared target app & interruption helpers (app target only)

struct ASXTargetApp: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    let containerPath: String

    var id: String { bundleID.lowercased() }
}

enum ASXInterruptionGuard {
    static func isActive() -> Bool {
        Hotd0gAccess.isXPCInterruptedActive()
    }

    static func isInterruption(_ error: Error) -> Bool {
        if let failure = error as? GrantFailure,
           case .denied(let code, _, _) = failure,
           code == Hotd0gAccess.xpcInterruptedCode {
            return true
        }
        if let summary = (error as? GrantFailure)?.diagnosticSummary,
           summary.contains("grant=-4097") {
            return true
        }
        if let localized = (error as? LocalizedError)?.errorDescription,
           localized.contains("sandbox.error.xpc_interrupted_4097") {
            return true
        }
        if (error as NSError).code == Int(Hotd0gAccess.xpcInterruptedCode) {
            return true
        }
        return Hotd0gAccess.isXPCInterruptedActive()
    }
}

/// Shared third-party app enumeration (no system apps, no App Groups, no self).
enum ASXAppCatalog {
    static func thirdPartyApps() -> [ASXTargetApp] {
        let selfBundle = (Bundle.main.bundleIdentifier ?? "").lowercased()
        var installed = ContainerStore.installedAppsFromCatalog(includeExtensions: false)
        if installed.isEmpty { installed = ContainerStore.installedAppsFromAPI() }
        if installed.isEmpty { installed = ContainerStore.containersFromFilesystem() }

        var seen = Set<String>()
        var result: [ASXTargetApp] = []
        for app in installed {
            let bundle = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = bundle.lowercased()
            guard !lower.isEmpty, lower != selfBundle,
                  !lower.hasPrefix("com.apple."), !lower.hasPrefix("group."),
                  !lower.hasPrefix("systemgroup."), !lower.hasPrefix("group.com.apple.") else {
                continue
            }
            let root = AdLockPolicy.canonicalVarPath(app.containerPath)
            guard ContainerStore.isApplicationContainerPath(root), seen.insert(lower).inserted else {
                continue
            }
            result.append(ASXTargetApp(bundleID: bundle, name: app.name, containerPath: root))
        }
        return result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - Safe regular-file removal (dirfd + O_NOFOLLOW + lstat recheck)

struct ASXRemovalStats: Sendable {
    var deletedFiles: Int = 0
    var freedBytes: Int64 = 0
    var skippedFiles: Int = 0
    var stoppedEarly: Bool = false
}

/// Deletes ONLY verified regular files beneath a verified directory, never
/// following symlinks and never removing the target directory itself (nor
/// subdirectories). Callers run this inside a writable sandbox grant.
enum ASXSafeFileRemoval {
    static let maximumDepth = 16

    /// Returns nil if the root directory itself is invalid; caller must already
    /// hold a sandbox grant for `containerRoot`.
    static func removeRegularFiles(
        directoryRelativeToContainer relativeDir: String,
        containerRoot: String,
        shouldDelete: (_ relativeFilePath: String, _ fileName: String, _ size: Int64, _ parentDirFD: Int32) -> Bool,
        continueBatch: () -> Bool
    ) -> ASXRemovalStats? {
        let root = AdLockPolicy.canonicalVarPath(containerRoot)
        let cleanRel = relativeDir.split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init).filter { $0 != "." }
        guard !cleanRel.contains(".."), !cleanRel.isEmpty else { return nil }

        let rootFD = root.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard rootFD >= 0 else { return nil }
        defer { close(rootFD) }

        var targetFD = dup(rootFD)
        guard targetFD >= 0 else { return nil }

        for component in cleanRel {
            let nextFD = component.withCString {
                openat(targetFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            close(targetFD)
            guard nextFD >= 0 else { return nil }
            targetFD = nextFD

            var openedStat = stat()
            guard fstat(targetFD, &openedStat) == 0,
                  (openedStat.st_mode & S_IFMT) == S_IFDIR else {
                close(targetFD)
                return nil
            }
        }

        let targetPath = (root as NSString).appendingPathComponent(cleanRel.joined(separator: "/"))
        var ls = stat()
        guard lstat(targetPath, &ls) == 0, (ls.st_mode & S_IFMT) == S_IFDIR else {
            close(targetFD)
            return nil
        }
        var fdStat = stat()
        guard fstat(targetFD, &fdStat) == 0,
              ls.st_dev == fdStat.st_dev, ls.st_ino == fdStat.st_ino else {
            close(targetFD)
            return nil
        }

        defer { close(targetFD) }
        return walkContents(
            dirFD: targetFD,
            rootPath: root,
            relativePrefix: cleanRel.joined(separator: "/"),
            depth: 0,
            shouldDelete: shouldDelete,
            continueBatch: continueBatch
        )
    }

    private static func listNames(fd: Int32) -> [String] {
        let duplicate = dup(fd)
        guard duplicate >= 0 else { return [] }
        guard let stream = fdopendir(duplicate) else {
            close(duplicate)
            return []
        }
        defer { closedir(stream) }

        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }

    private static func walkContents(
        dirFD: Int32,
        rootPath: String,
        relativePrefix: String,
        depth: Int,
        shouldDelete: (String, String, Int64, Int32) -> Bool,
        continueBatch: () -> Bool
    ) -> ASXRemovalStats {
        var stats = ASXRemovalStats()
        guard depth <= maximumDepth, continueBatch() else {
            stats.stoppedEarly = true
            return stats
        }

        for name in listNames(fd: dirFD) {
            guard continueBatch() else {
                stats.stoppedEarly = true
                break
            }
            if name.hasPrefix(".") || name == AdLockCatalog.sentinelFileName {
                stats.skippedFiles += 1
                continue
            }

            var info = stat()
            guard name.withCString({ fstatat(dirFD, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else {
                stats.skippedFiles += 1
                continue
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFDIR {
                // Never descend into non-cache/protected buckets or follow links.
                if AdLockCatalog.neverTouchOrDescend.contains(name.lowercased()) {
                    stats.skippedFiles += 1
                    continue
                }
                let childFD = name.withCString {
                    openat(dirFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard childFD >= 0 else {
                    stats.skippedFiles += 1
                    continue
                }
                var opened = stat()
                guard fstat(childFD, &opened) == 0,
                      (opened.st_mode & S_IFMT) == S_IFDIR,
                      opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                    close(childFD)
                    stats.skippedFiles += 1
                    continue
                }
                let childRel = relativePrefix.isEmpty ? name : relativePrefix + "/" + name
                let sub = walkContents(
                    dirFD: childFD,
                    rootPath: rootPath,
                    relativePrefix: childRel,
                    depth: depth + 1,
                    shouldDelete: shouldDelete,
                    continueBatch: continueBatch
                )
                close(childFD)
                stats.deletedFiles += sub.deletedFiles
                stats.freedBytes += sub.freedBytes
                stats.skippedFiles += sub.skippedFiles
                if sub.stoppedEarly {
                    stats.stoppedEarly = true
                    break
                }
                continue
            }

            // Only regular files — symlinks (S_IFLNK) are NEVER unlinked or opened.
            guard kind == S_IFREG else {
                stats.skippedFiles += 1
                continue
            }
            if ASXSlimCore.isProtectedDatabaseFamily(name: name) {
                stats.skippedFiles += 1
                continue
            }

            let relativeFile = relativePrefix.isEmpty ? name : relativePrefix + "/" + name
            let fullPath = (rootPath as NSString).appendingPathComponent(relativeFile)

            // lstat re-verification against the fstatat identity immediately
            // before deletion, plus policy guard.
            var lst = stat()
            guard lstat(fullPath, &lst) == 0,
                  (lst.st_mode & S_IFMT) == S_IFREG,
                  lst.st_dev == info.st_dev, lst.st_ino == info.st_ino,
                  FileEditSafetyPolicy.blockedReason(for: fullPath) == nil else {
                stats.skippedFiles += 1
                continue
            }

            guard shouldDelete(relativeFile, name, max(0, Int64(info.st_size)), dirFD) else {
                stats.skippedFiles += 1
                continue
            }
            guard continueBatch() else {
                stats.stoppedEarly = true
                break
            }

            if name.withCString({ unlinkat(dirFD, $0, 0) }) == 0 {
                stats.deletedFiles += 1
                stats.freedBytes += max(0, Int64(info.st_size))
            } else {
                stats.skippedFiles += 1
            }
        }
        return stats
    }
}

// MARK: - Ad Sniffer Models & Service

struct ASXSniffCandidate: Identifiable, Hashable, Sendable {
    let bundleID: String
    let appName: String
    let containerPath: String
    let fullPath: String
    let relativePath: String
    let ruleName: String
    let byteSize: Int64
    let fileCount: Int
    let imageCount: Int
    let videoCount: Int

    var id: String { fullPath }

    var riskKey: String {
        (imageCount + videoCount) > 0 || byteSize > 64 * 1024
            ? "asx.sniffer.risk_media"
            : "asx.sniffer.risk_default"
    }
}

struct ASXSniffScanResult: Sendable {
    let candidates: [ASXSniffCandidate]
    let scannedApps: Int
    let scannedDirectories: Int
    let deniedApps: Int
    let cancelled: Bool
    let abortedDueToXPCInterruption: Bool
}

struct ASXSniffCleanResult: Sendable {
    let deletedFiles: Int
    let freedBytes: Int64
    let cleanedTargets: Int
    let failedTargets: Int
    let abortedDueToXPCInterruption: Bool
}

enum AdSnifferService {
    static func thirdPartyApps() -> [ASXTargetApp] {
        ASXAppCatalog.thirdPartyApps()
    }

    private struct MediaProbe {
        var bytes: Int64 = 0
        var files: Int = 0
        var images: Int = 0
        var videos: Int = 0
        var aborted: Bool = false
    }

    private final class WalkContext {
        var scannedDirectories = 0
        var cancelled = false
        var aborted = false
        var candidates: [ASXSniffCandidate] = []
        let cancelFlag: AdLockScanCancellationFlag?

        init(cancelFlag: AdLockScanCancellationFlag?) {
            self.cancelFlag = cancelFlag
        }

        var shouldStop: Bool {
            if cancelled || aborted { return true }
            if cancelFlag?.isCancelled == true {
                cancelled = true
                return true
            }
            if Task.isCancelled {
                cancelled = true
                return true
            }
            if Hotd0gAccess.isXPCInterruptedActive() {
                aborted = true
                return true
            }
            return false
        }
    }

    static func sniff(
        apps: [ASXTargetApp],
        existingCanonicalPaths: Set<String>? = nil,
        cancelFlag: AdLockScanCancellationFlag? = nil,
        progress: (@Sendable (_ completedApps: Int, _ totalApps: Int, _ scannedDirectories: Int, _ candidates: [ASXSniffCandidate]) -> Void)? = nil
    ) -> ASXSniffScanResult {
        let knownPaths = existingCanonicalPaths ?? Set(
            AdLockCustomWatchStore.shared.rulesSnapshot().map {
                AdLockPolicy.canonicalVarPath($0.fullPath)
            }
        )
        let totalApps = apps.count
        let ctx = WalkContext(cancelFlag: cancelFlag)
        var scannedApps = 0
        var deniedApps = 0
        var seenResultPaths = Set<String>()

        func mergeNew(_ list: [ASXSniffCandidate]) {
            for item in list where seenResultPaths.insert(item.id).inserted {
                ctx.candidates.append(item)
            }
        }

        for app in apps {
            if ctx.shouldStop {
                return ASXSniffScanResult(
                    candidates: sortedCandidates(ctx.candidates),
                    scannedApps: scannedApps,
                    scannedDirectories: ctx.scannedDirectories,
                    deniedApps: deniedApps,
                    cancelled: ctx.cancelled,
                    abortedDueToXPCInterruption: ctx.aborted
                )
            }

            let isWhitelisted = AdLockWhitelistStore.shared.isContainerWhitelisted(
                id: app.bundleID,
                isAppGroup: false
            )
            guard !isWhitelisted else {
                scannedApps += 1
                progress?(scannedApps, totalApps, ctx.scannedDirectories, sortedCandidates(ctx.candidates))
                continue
            }

            var perAppFound: [ASXSniffCandidate] = []
            do {
                try SandboxAccess.withGrant(directory: app.containerPath, writable: false) {
                    for rootRel in ASXSnifferCore.allowedParentRoots {
                        if ctx.shouldStop { break }
                        let rootPath = (app.containerPath as NSString).appendingPathComponent(rootRel)
                        var st = stat()
                        guard lstat(rootPath, &st) == 0,
                              (st.st_mode & S_IFMT) == S_IFDIR else { continue }
                        walkDirectory(
                            directoryPath: rootPath,
                            relativePath: rootRel,
                            containerRoot: app.containerPath,
                            app: app,
                            depth: 1,
                            maxDepth: ASXSnifferCore.maximumDepthBelowRoot,
                            knownPaths: knownPaths,
                            ctx: ctx,
                            sink: &perAppFound
                        )
                    }
                }
                mergeNew(perAppFound)
            } catch {
                if ASXInterruptionGuard.isInterruption(error) {
                    ctx.aborted = true
                    mergeNew(perAppFound)
                    return ASXSniffScanResult(
                        candidates: sortedCandidates(ctx.candidates),
                        scannedApps: scannedApps,
                        scannedDirectories: ctx.scannedDirectories,
                        deniedApps: deniedApps,
                        cancelled: false,
                        abortedDueToXPCInterruption: true
                    )
                }
                deniedApps += 1
            }

            if ctx.aborted {
                return ASXSniffScanResult(
                    candidates: sortedCandidates(ctx.candidates),
                    scannedApps: scannedApps,
                    scannedDirectories: ctx.scannedDirectories,
                    deniedApps: deniedApps,
                    cancelled: false,
                    abortedDueToXPCInterruption: true
                )
            }

            scannedApps += 1
            if scannedApps % 2 == 0 || scannedApps == totalApps || ctx.cancelled {
                progress?(scannedApps, totalApps, ctx.scannedDirectories, sortedCandidates(ctx.candidates))
            }
        }

        let cancelled = ctx.cancelled || cancelFlag?.isCancelled == true || Task.isCancelled
        return ASXSniffScanResult(
            candidates: sortedCandidates(ctx.candidates),
            scannedApps: scannedApps,
            scannedDirectories: ctx.scannedDirectories,
            deniedApps: deniedApps,
            cancelled: cancelled,
            abortedDueToXPCInterruption: ctx.aborted
        )
    }

    private static func sortedCandidates(_ list: [ASXSniffCandidate]) -> [ASXSniffCandidate] {
        list.sorted { lhs, rhs in
            if lhs.byteSize != rhs.byteSize { return lhs.byteSize > rhs.byteSize }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }
    }

    private static func walkDirectory(
        directoryPath: String,
        relativePath: String,
        containerRoot: String,
        app: ASXTargetApp,
        depth: Int,
        maxDepth: Int,
        knownPaths: Set<String>,
        ctx: WalkContext,
        sink: inout [ASXSniffCandidate]
    ) {
        if ctx.shouldStop { return }
        ctx.scannedDirectories += 1
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directoryPath)) ?? []
        if Hotd0gAccess.isXPCInterruptedActive() {
            ctx.aborted = true
            return
        }

        for name in names {
            if ctx.shouldStop { return }
            let lower = name.lowercased()
            if name.hasPrefix(".") || AdLockCatalog.neverTouchOrDescend.contains(lower) { continue }

            let childPath = (directoryPath as NSString).appendingPathComponent(name)
            let childRel = relativePath + "/" + name
            var st = stat()
            guard lstat(childPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
            let canonical = AdLockPolicy.canonicalVarPath(childPath)
            guard canonical.hasPrefix(containerRoot + "/") else { continue }

            if ASXSnifferCore.isExcludedPath(name: name, relativePath: childRel) { continue }
            guard ASXSnifferCore.isWithinAllowedParentRoot(relativePath: childRel) else { continue }

            let fingerprint = ASXSnifferCore.matchLexicalFingerprint(name: name)
            let isExactCurated = ASXSnifferCore.isExactKnownPath(relativePath: childRel)
            let quickKeyword = !ASXSnifferCore.matchedKeywords(name: name, keywords: ["gdt", "csj", "admob", "adcache", "adsdk"]).isEmpty

            if fingerprint != nil || isExactCurated || quickKeyword {
                if !knownPaths.contains(canonical) {
                    let probe = measureDirectoryMedia(atPath: canonical, ctx: ctx)
                    if ctx.aborted { return }
                    if let match = ASXSnifferCore.evaluateCandidate(
                        name: name,
                        relativePath: childRel,
                        byteSize: probe.bytes,
                        fileCount: probe.files,
                        imageCount: probe.images,
                        videoCount: probe.videos
                    ) {
                        sink.append(ASXSniffCandidate(
                            bundleID: app.bundleID,
                            appName: app.name,
                            containerPath: containerRoot,
                            fullPath: canonical,
                            relativePath: childRel,
                            ruleName: match.ruleName,
                            byteSize: probe.bytes,
                            fileCount: probe.files,
                            imageCount: probe.images,
                            videoCount: probe.videos
                        ))
                        // Upstream: once a directory is flagged as an ad candidate,
                        // do not emit its subdirectories as duplicate targets.
                        continue
                    }
                }
            }

            if depth < maxDepth {
                walkDirectory(
                    directoryPath: childPath,
                    relativePath: childRel,
                    containerRoot: containerRoot,
                    app: app,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    knownPaths: knownPaths,
                    ctx: ctx,
                    sink: &sink
                )
            }
        }
    }

    private static func measureDirectoryMedia(
        atPath path: String,
        ctx: WalkContext
    ) -> MediaProbe {
        var probe = MediaProbe()
        var visited = 0
        let maxVisited = 8000

        func recurse(_ dir: String, depth: Int) {
            guard depth <= 6, !ctx.shouldStop, visited < maxVisited else { return }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            for name in names {
                if ctx.shouldStop { probe.aborted = ctx.aborted; return }
                visited += 1
                if visited >= maxVisited { break }
                let full = (dir as NSString).appendingPathComponent(name)
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let kind = st.st_mode & S_IFMT
                if kind == S_IFDIR {
                    if name.lowercased().hasSuffix(".app") ||
                        AdLockCatalog.neverTouchOrDescend.contains(name.lowercased()) { continue }
                    recurse(full, depth: depth + 1)
                } else if kind == S_IFREG {
                    let size = max(0, Int64(st.st_size))
                    probe.bytes += size
                    probe.files += 1
                    let ext = (name.lowercased() as NSString).pathExtension
                    if ASXSnifferCore.imageExtensions.contains(ext) {
                        probe.images += 1
                    } else if ASXSnifferCore.videoExtensions.contains(ext) {
                        probe.videos += 1
                    } else if ext.isEmpty && probe.images + probe.videos < 32 {
                        if let handle = FileHandle(forReadingAtPath: full),
                           let head = try? handle.read(upToCount: 12) {
                            try? handle.close()
                            switch ASXSnifferCore.classifyMediaMagicHeader(head) {
                            case .image: probe.images += 1
                            case .video: probe.videos += 1
                            case .none: break
                            }
                        }
                    }
                }
            }
        }
        recurse(path, depth: 0)
        return probe
    }

    /// Deletes regular files inside the selected candidate directories only,
    /// keeping every directory root intact. Runs `FileEditSafetyPolicy` checks
    /// per file inside `ASXSafeFileRemoval`.
    static func cleanCandidates(_ candidates: [ASXSniffCandidate]) -> ASXSniffCleanResult {
        var deleted = 0
        var freed: Int64 = 0
        var cleanedTargets = 0
        var failedTargets = 0

        for candidate in candidates {
            if Task.isCancelled || Hotd0gAccess.isXPCInterruptedActive() {
                return ASXSniffCleanResult(
                    deletedFiles: deleted,
                    freedBytes: freed,
                    cleanedTargets: cleanedTargets,
                    failedTargets: failedTargets,
                    abortedDueToXPCInterruption: Hotd0gAccess.isXPCInterruptedActive()
                )
            }

            let canonical = AdLockPolicy.canonicalVarPath(candidate.fullPath)
            let root = AdLockPolicy.canonicalVarPath(candidate.containerPath)
            guard canonical.hasPrefix(root + "/"),
                  AdLockPolicy.containerInfo(for: canonical) != nil,
                  ASXSnifferCore.isWithinAllowedParentRoot(relativePath: candidate.relativePath),
                  !ASXSnifferCore.isExcludedPath(name: (canonical as NSString).lastPathComponent, relativePath: candidate.relativePath),
                  FileEditSafetyPolicy.blockedReason(for: canonical) == nil else {
                failedTargets += 1
                continue
            }

            do {
                var stats: ASXRemovalStats? = nil
                try SandboxAccess.withGrant(directory: root, writable: true) {
                    stats = ASXSafeFileRemoval.removeRegularFiles(
                        directoryRelativeToContainer: candidate.relativePath,
                        containerRoot: root,
                        shouldDelete: { _, _, _, _ in true },
                        continueBatch: {
                            !Task.isCancelled && !Hotd0gAccess.isXPCInterruptedActive()
                        }
                    )
                }
                if let stats {
                    deleted += stats.deletedFiles
                    freed += stats.freedBytes
                    cleanedTargets += 1
                    if stats.stoppedEarly && Hotd0gAccess.isXPCInterruptedActive() {
                        return ASXSniffCleanResult(
                            deletedFiles: deleted,
                            freedBytes: freed,
                            cleanedTargets: cleanedTargets,
                            failedTargets: failedTargets,
                            abortedDueToXPCInterruption: true
                        )
                    }
                } else {
                    failedTargets += 1
                }
            } catch {
                if ASXInterruptionGuard.isInterruption(error) {
                    return ASXSniffCleanResult(
                        deletedFiles: deleted,
                        freedBytes: freed,
                        cleanedTargets: cleanedTargets,
                        failedTargets: failedTargets,
                        abortedDueToXPCInterruption: true
                    )
                }
                failedTargets += 1
            }
        }

        return ASXSniffCleanResult(
            deletedFiles: deleted,
            freedBytes: freed,
            cleanedTargets: cleanedTargets,
            failedTargets: failedTargets,
            abortedDueToXPCInterruption: false
        )
    }
}
