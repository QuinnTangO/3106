import Foundation
import Darwin

struct ASXDeepSlimItem: Identifiable, Hashable, Sendable {
    let bundleID: String
    let appName: String
    let containerPath: String
    let relativeDirectory: String
    let category: ASXSlimCategory
    let sizeBytes: Int64
    let fileCount: Int
    let isPureLogTarget: Bool
    /// Exact container-relative regular files enumerated during the scan.
    /// Execution only ever deletes from this frozen allowlist.
    let relativeFiles: [String]

    var id: String {
        "\(bundleID.lowercased())|\(relativeDirectory)|\(category.rawValue)"
    }
}

struct ASXSlimScanResult: Sendable {
    let items: [ASXDeepSlimItem]
    let scannedApps: Int
    let skippedRunningApps: Int
    let deniedApps: Int
    let cancelled: Bool
    let abortedDueToXPCInterruption: Bool
}

struct ASXSlimCleanResult: Sendable {
    let deletedFiles: Int
    let freedBytes: Int64
    let cleanedItems: Int
    let skippedRunningItems: Int
    let abortedDueToXPCInterruption: Bool
}

enum DeepSlimService {
    private final class SlimScanContext {
        var aborted = false
        var cancelled = false
        var visitedFiles = 0
        let cancelFlag: AdLockScanCancellationFlag?
        let maxVisitedFiles = 30_000

        init(cancelFlag: AdLockScanCancellationFlag?) {
            self.cancelFlag = cancelFlag
        }

        var shouldStop: Bool {
            if aborted || cancelled { return true }
            if cancelFlag?.isCancelled == true || Task.isCancelled {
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

    static func thirdPartyApps() -> [ASXTargetApp] {
        ASXAppCatalog.thirdPartyApps()
    }

    /// Scans user third-party Data containers only. Running apps, system apps,
    /// Documents, databases, plists, keychains and executable bundles are all
    /// excluded; `-4097` aborts the whole batch and marks the result incomplete.
    static func scan(
        apps: [ASXTargetApp],
        cancelFlag: AdLockScanCancellationFlag? = nil,
        progress: (@Sendable (_ completedApps: Int, _ totalApps: Int, _ foundItems: Int) -> Void)? = nil
    ) -> ASXSlimScanResult {
        let ctx = SlimScanContext(cancelFlag: cancelFlag)
        let totalApps = apps.count
        var discovered: [ASXDeepSlimItem] = []
        var scannedApps = 0
        var skippedRunningApps = 0
        var deniedApps = 0

        for app in apps {
            if ctx.shouldStop { break }
            if AppRunStateProbe.isRunning(bundleID: app.bundleID) {
                skippedRunningApps += 1
                scannedApps += 1
                progress?(scannedApps, totalApps, discovered.count)
                continue
            }
            if AdLockWhitelistStore.shared.isContainerWhitelisted(id: app.bundleID, isAppGroup: false) {
                scannedApps += 1
                continue
            }

            do {
                var appItems: [ASXDeepSlimItem] = []
                try SandboxAccess.withGrant(directory: app.containerPath, writable: false) {
                    appItems = collectItems(for: app, ctx: ctx)
                }
                discovered.append(contentsOf: appItems)
            } catch {
                if ASXInterruptionGuard.isInterruption(error) {
                    ctx.aborted = true
                    break
                }
                deniedApps += 1
            }

            if ctx.aborted { break }
            scannedApps += 1
            if scannedApps % 2 == 0 || scannedApps == totalApps {
                progress?(scannedApps, totalApps, discovered.count)
            }
        }

        let sortedItems = discovered.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
        }
        return ASXSlimScanResult(
            items: sortedItems,
            scannedApps: scannedApps,
            skippedRunningApps: skippedRunningApps,
            deniedApps: deniedApps,
            cancelled: ctx.cancelled || cancelFlag?.isCancelled == true || Task.isCancelled,
            abortedDueToXPCInterruption: ctx.aborted || Hotd0gAccess.isXPCInterruptedActive()
        )
    }

    private struct BucketKey: Hashable {
        let directory: String
        let category: ASXSlimCategory
    }

    private static func collectItems(for app: ASXTargetApp, ctx: SlimScanContext) -> [ASXDeepSlimItem] {
        var buckets: [BucketKey: [(rel: String, size: Int64, isDotLog: Bool)]] = [:]
        var seenFiles = Set<String>()
        let root = app.containerPath

        func addFile(relativeFile: String, size: Int64, preferredBucketDir: String?, categoryOverride: ASXSlimCategory?) {
            guard !seenFiles.contains(relativeFile) else { return }
            let fileName = (relativeFile as NSString).lastPathComponent
            guard ASXSlimCore.isAllowedSlimTarget(
                relativePath: relativeFile,
                fileName: fileName,
                fileSize: size
            ) else { return }
            let category = categoryOverride ?? ASXSlimCore.category(forFileName: fileName, relativePath: relativeFile)
            let bucketDir: String
            if let preferredBucketDir {
                bucketDir = preferredBucketDir
            } else {
                let parts = relativeFile.split(separator: "/").map(String.init)
                // Group Caches files by their first-level cache folder for a
                // readable UI row; exact relativeFiles list bounds deletion.
                bucketDir = parts.count >= 4
                    ? "Library/Caches/\(parts[2])"
                    : "Library/Caches"
            }
            let key = BucketKey(directory: bucketDir, category: category)
            seenFiles.insert(relativeFile)
            buckets[key, default: []].append((
                relativeFile,
                size,
                fileName.lowercased().hasSuffix(".log")
            ))
        }

        func walk(directoryPath: String, relativePath: String, depth: Int, bucketDir: String?, categoryOverride: ASXSlimCategory?) {
            guard !ctx.shouldStop, depth <= 6, ctx.visitedFiles < ctx.maxVisitedFiles else { return }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directoryPath)) ?? []
            for name in names {
                if ctx.shouldStop || ctx.visitedFiles >= ctx.maxVisitedFiles { return }
                ctx.visitedFiles += 1
                let lower = name.lowercased()
                if name.hasPrefix(".") { continue }
                let childPath = (directoryPath as NSString).appendingPathComponent(name)
                var st = stat()
                guard lstat(childPath, &st) == 0 else { continue }
                let kind = st.st_mode & S_IFMT
                if kind == S_IFDIR {
                    if AdLockCatalog.neverTouchOrDescend.contains(lower) || ASXSlimCore.isExecutableOrBundleName(name) {
                        continue
                    }
                    let childRel = relativePath + "/" + name
                    walk(
                        directoryPath: childPath,
                        relativePath: childRel,
                        depth: depth + 1,
                        bucketDir: bucketDir,
                        categoryOverride: categoryOverride
                    )
                } else if kind == S_IFREG {
                    let rel = relativePath + "/" + name
                    addFile(relativeFile: rel, size: max(0, Int64(st.st_size)), preferredBucketDir: bucketDir, categoryOverride: categoryOverride)
                }
            }
        }

        // 1. Curated regenerable non-Documents cache/resource targets.
        for spec in ASXSlimCore.staticCacheTargets {
            if let allowedBundles = spec.bundleIDs,
               !allowedBundles.contains(where: { $0.lowercased() == app.bundleID.lowercased() }) {
                continue
            }
            let full = (root as NSString).appendingPathComponent(spec.relativePath)
            var st = stat()
            guard lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
            walk(
                directoryPath: full,
                relativePath: spec.relativePath,
                depth: 0,
                bucketDir: spec.relativePath,
                categoryOverride: spec.category
            )
        }

        // 2. Library/Caches allowlist for logs, leftover downloads and media caches.
        let cachesRel = "Library/Caches"
        let cachesFull = (root as NSString).appendingPathComponent(cachesRel)
        var cachesStat = stat()
        if lstat(cachesFull, &cachesStat) == 0, (cachesStat.st_mode & S_IFMT) == S_IFDIR {
            walk(
                directoryPath: cachesFull,
                relativePath: cachesRel,
                depth: 0,
                bucketDir: nil,
                categoryOverride: nil
            )
        }

        var items: [ASXDeepSlimItem] = []
        for (key, files) in buckets {
            let totalBytes = ASXSlimCore.byteBudget(of: files.map { $0.size })
            guard ASXSlimCore.shouldIncludeDirectoryItem(category: key.category, sizeBytes: totalBytes) else {
                continue
            }
            let isPureLog = key.category == .log && !files.isEmpty && files.allSatisfy { $0.isDotLog }
            items.append(ASXDeepSlimItem(
                bundleID: app.bundleID,
                appName: app.name,
                containerPath: root,
                relativeDirectory: key.directory,
                category: key.category,
                sizeBytes: totalBytes,
                fileCount: files.count,
                isPureLogTarget: isPureLog,
                relativeFiles: files.map { $0.rel }.sorted()
            ))
        }
        return items.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Deletes ONLY the frozen `relativeFiles` allowlist of selected items, after
    /// verifying each is still an unopened regular non-Mach-O file and the app is
    /// still not running. Directory roots are preserved.
    static func clean(items selectedItems: [ASXDeepSlimItem]) -> ASXSlimCleanResult {
        var deletedFiles = 0
        var freedBytes: Int64 = 0
        var cleanedItems = 0
        var skippedRunningItems = 0

        for item in selectedItems {
            if Hotd0gAccess.isXPCInterruptedActive() {
                return ASXSlimCleanResult(
                    deletedFiles: deletedFiles,
                    freedBytes: freedBytes,
                    cleanedItems: cleanedItems,
                    skippedRunningItems: skippedRunningItems,
                    abortedDueToXPCInterruption: true
                )
            }
            if Task.isCancelled {
                return ASXSlimCleanResult(
                    deletedFiles: deletedFiles,
                    freedBytes: freedBytes,
                    cleanedItems: cleanedItems,
                    skippedRunningItems: skippedRunningItems,
                    abortedDueToXPCInterruption: false
                )
            }
            // Required pre-deletion run-state recheck.
            if AppRunStateProbe.isRunning(bundleID: item.bundleID) {
                skippedRunningItems += 1
                continue
            }

            let canonicalDir = AdLockPolicy.canonicalVarPath(
                (item.containerPath as NSString).appendingPathComponent(item.relativeDirectory)
            )
            let canonicalRoot = AdLockPolicy.canonicalVarPath(item.containerPath)
            guard canonicalDir.hasPrefix(canonicalRoot + "/"),
                  FileEditSafetyPolicy.blockedReason(for: canonicalDir) == nil,
                  item.relativeFiles.count > 0 else {
                continue
            }

            let allowed = Set(item.relativeFiles)
            var becameRunning = false

            do {
                var stats: ASXRemovalStats? = nil
                try SandboxAccess.withGrant(directory: canonicalRoot, writable: true) {
                    if AppRunStateProbe.isRunning(bundleID: item.bundleID) {
                        becameRunning = true
                        return
                    }
                    stats = ASXSafeFileRemoval.removeRegularFiles(
                        directoryRelativeToContainer: item.relativeDirectory,
                        containerRoot: canonicalRoot,
                        shouldDelete: { relativeFile, fileName, size, parentFD in
                            guard !becameRunning else { return false }
                            // Re-verify running state immediately before each unlink.
                            if AppRunStateProbe.isRunning(bundleID: item.bundleID) {
                                becameRunning = true
                                return false
                            }
                            guard allowed.contains(relativeFile),
                                  ASXSlimCore.isAllowedSlimTarget(
                                      relativePath: relativeFile,
                                      fileName: fileName,
                                      fileSize: size
                                  ) else { return false }

                            // Read the file header via O_NOFOLLOW fd and reject
                            // any Mach-O / universal binary magic.
                            let fd = fileName.withCString {
                                openat(parentFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                            }
                            guard fd >= 0 else { return false }
                            defer { close(fd) }
                            var st = stat()
                            guard fstat(fd, &st) == 0,
                                  (st.st_mode & S_IFMT) == S_IFREG,
                                  Int64(st.st_size) == size else { return false }
                            var buffer = [UInt8](repeating: 0, count: 12)
                            let readCount = read(fd, &buffer, 12)
                            guard readCount >= 4 else {
                                // Tiny text logs (<4B) are still safe if non-executable extension.
                                return ASXSlimCore.logExtensions.contains(((fileName.lowercased() as NSString).pathExtension))
                            }
                            let head = Data(buffer.prefix(min(Int(readCount), 12)))
                            return !ASXSlimCore.isExecutableOrMachOMagic(firstBytes: head)
                        },
                        continueBatch: {
                            !becameRunning && !Task.isCancelled && !Hotd0gAccess.isXPCInterruptedActive()
                        }
                    )
                }

                if let stats {
                    deletedFiles += stats.deletedFiles
                    freedBytes += stats.freedBytes
                    cleanedItems += 1
                }
                if becameRunning {
                    skippedRunningItems += 1
                }
                if Hotd0gAccess.isXPCInterruptedActive() {
                    return ASXSlimCleanResult(
                        deletedFiles: deletedFiles,
                        freedBytes: freedBytes,
                        cleanedItems: cleanedItems,
                        skippedRunningItems: skippedRunningItems,
                        abortedDueToXPCInterruption: true
                    )
                }
            } catch {
                if ASXInterruptionGuard.isInterruption(error) {
                    return ASXSlimCleanResult(
                        deletedFiles: deletedFiles,
                        freedBytes: freedBytes,
                        cleanedItems: cleanedItems,
                        skippedRunningItems: skippedRunningItems,
                        abortedDueToXPCInterruption: true
                    )
                }
            }
        }

        return ASXSlimCleanResult(
            deletedFiles: deletedFiles,
            freedBytes: freedBytes,
            cleanedItems: cleanedItems,
            skippedRunningItems: skippedRunningItems,
            abortedDueToXPCInterruption: false
        )
    }
}
