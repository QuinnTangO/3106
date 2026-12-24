import Foundation
import Darwin

/// The dual-app folder migration engine. One actor per task.
///
/// Mode semantics:
/// - replace: copy source over target, then remove target-only regular files
///   and empty dirs under mapped roots (symlinks are skipped, never followed).
/// - merge: copy source over target; target-only entries stay.
/// - exchange: per-mapping atomic RENAME_SWAP — never degrades to file copy.
actor MigrationEngine {

    private var token: CancellationToken?

    // MARK: - Prepare

    func prepare(source: InstalledApp, target: InstalledApp,
                 mappings: [MigrationMapping], mode: TransferMode,
                 preSnapshotTarget: Bool,
                 allowRunningApps: Bool = false) throws -> MigrationPlan {
        let normalizedMappings = try Self.normalizedMappings(mappings)
        guard normalizedMappings.contains(where: { !$0.sourceRelativePath.isEmpty }) else {
            throw EngineError.containerUnavailable("no mappings selected")
        }

        let sourcePath = (source.containerPath as NSString).standardizingPath
        let targetPath = (target.containerPath as NSString).standardizingPath
        let srcRootFD = try MigrationDirFD.openRoot(sourcePath)
        close(srcRootFD)
        let dstRootFD = try MigrationDirFD.openRoot(targetPath)
        close(dstRootFD)

        try Self.checkNotRunning(sourceBundleID: source.bundleID,
                                 targetBundleID: target.bundleID,
                                 allowRunning: allowRunningApps)

        // Pure mapping-target collision check BEFORE snapshot/backup/writes.
        let mappingCollisions = MigrationPathMath.targetMappingCollisions(mappings: normalizedMappings)
        if !mappingCollisions.isEmpty {
            throw EngineError.targetCollision(mappingCollisions)
        }
        if mode == .exchange {
            let overlap = Self.exchangeTargetOverlaps(normalizedMappings)
            if !overlap.isEmpty { throw EngineError.targetCollision(overlap) }
        }

        let scan = try MigrationTreeScanner.scan(containerPath: sourcePath, mappings: normalizedMappings)

        // Expanded target entry collision check (duplicate target paths,
        // file-vs-descendant conflicts across overlapping source mappings).
        var expanded: [(relativePath: String, isDirectory: Bool)] = []
        var seenSourcePaths = Set<String>()
        for record in scan.files {
            let sourceKey = MigrationPathMath.normalizeRelativePath(record.relativePath, allowEmpty: true)
                ?? record.relativePath
            guard seenSourcePaths.insert(sourceKey).inserted else { continue }
            let mapping = Self.mapping(for: record.relativePath, planMappings: normalizedMappings) ?? normalizedMappings[0]
            let targetRel = MigrationPathMath.remap(record.relativePath,
                                                   from: mapping.sourceRelativePath,
                                                   to: mapping.targetRelativePath)
            expanded.append((targetRel, record.isDirectory))
        }
        for mapping in normalizedMappings where !seenSourcePaths.contains(mapping.sourceRelativePath) {
            expanded.append((mapping.targetRelativePath, true))
        }
        let expandedCollisions = MigrationPathMath.targetEntryCollisions(expanded)
        if !expandedCollisions.isEmpty {
            throw EngineError.targetCollision(expandedCollisions)
        }

        // Target-side preflight: planned targets must not be symlinks, file-vs-
        // directory conflicts must be caught before any target modification,
        // and immutable target blockers are reported up front (never chflags).
        var plannedTargetPaths = Set<String>()
        for mapping in normalizedMappings { plannedTargetPaths.insert(mapping.targetRelativePath) }
        for record in scan.files {
            let m = Self.mapping(for: record.relativePath, planMappings: normalizedMappings) ?? normalizedMappings[0]
            plannedTargetPaths.insert(MigrationPathMath.remap(record.relativePath,
                                                             from: m.sourceRelativePath,
                                                             to: m.targetRelativePath))
        }
        var typeConflicts: [String] = []
        var immutableBlockers: [String] = []
        for mapping in normalizedMappings {
            let tree = try MigrationTreeScanner.collectTargetTree(
                targetContainerRoot: targetPath, relativeRoot: mapping.targetRelativePath
            )
            var byRelative: [String: MigrationTreeScanner.TargetTreeEntry] = [:]
            for entry in tree.entries { byRelative[entry.relativePath] = entry }

            for record in scan.files {
                let m = Self.mapping(for: record.relativePath, planMappings: normalizedMappings) ?? normalizedMappings[0]
                let targetRel = MigrationPathMath.remap(record.relativePath,
                                                       from: m.sourceRelativePath,
                                                       to: m.targetRelativePath)
                guard let existing = byRelative[targetRel] else { continue }
                if existing.isSymlink {
                    throw EngineError.targetSymlinkRejected(targetRel)
                }
                if !record.isDirectory && existing.isDirectory {
                    typeConflicts.append(targetRel)
                }
            }
            for entry in tree.entries {
                let isPlannedTarget = plannedTargetPaths.contains(entry.relativePath)
                if entry.isSymlink {
                    // Target-only symlinks are skipped (never deleted/followed);
                    // planned-target symlinks already threw above.
                    continue
                }
                if hasImmutableFlags(entry.flags) {
                    if mode == .replace || isPlannedTarget {
                        immutableBlockers.append(entry.relativePath)
                    }
                }
            }
        }
        if !typeConflicts.isEmpty {
            throw EngineError.targetCollision(Array(Set(typeConflicts)).sorted())
        }
        if !immutableBlockers.isEmpty {
            throw EngineError.immutableFiles(immutableBlockers.sorted())
        }

        let largest = scan.files.filter { !$0.isDirectory }.map(\.byteCount).max() ?? 0
        let needed = MigrationTreeScanner.spaceEstimate(bytesToAdd: scan.totalBytes, largestFile: largest)
        guard enoughSpace(at: targetPath, needed: needed) else {
            throw EngineError.insufficientSpace(needed: needed)
        }

        if preSnapshotTarget {
            _ = try AppSaveBackupService.backup(app: target)
        }

        var notes: [String] = []
        if scan.immutableCount > 0 {
            notes.append("source immutable entries: \(scan.immutableCount)")
            log("migration preflight: source immutable count=\(scan.immutableCount) samples=\(scan.immutableSamples.prefix(5))")
        }

        let plan = MigrationPlan(
            id: UUID(),
            sourceBundleID: source.bundleID,
            targetBundleID: target.bundleID,
            sourceContainerPath: sourcePath,
            targetContainerPath: targetPath,
            mode: mode,
            mappings: normalizedMappings,
            files: scan.files,
            totalBytes: scan.totalBytes,
            preSnapshotTarget: preSnapshotTarget,
            createdAt: Date(),
            immutableSourceCount: scan.immutableCount > 0 ? scan.immutableCount : nil,
            preflightNotes: notes.isEmpty ? nil : notes
        )
        try MigrationCheckpointStore.savePlan(plan)
        return plan
    }

    // MARK: - Run

    @discardableResult
    func run(plan: MigrationPlan,
             resumeState: MigrationReceipt? = nil,
             token: CancellationToken,
             allowRunningApps: Bool = false,
             onProgress: @escaping @Sendable (MigrationReceipt) -> Void) async throws -> MigrationReceipt {
        self.token = token
        // Refuse running apps before creating a .running receipt or writing.
        try Self.checkNotRunning(sourceBundleID: plan.sourceBundleID,
                                 targetBundleID: plan.targetBundleID,
                                 allowRunning: allowRunningApps)

        var receipt: MigrationReceipt
        if let resume = resumeState {
            receipt = resume
            receipt.state = .running
            receipt.resumable = false
            receipt.failureReason = nil
            receipt.appliedBytes = resume.appliedBytes ?? resume.completedBytes
        } else {
            receipt = MigrationReceipt(
                id: plan.id, state: .running, plan: plan.summary,
                completedFiles: 0, completedBytes: 0,
                lastCompletedPath: nil, pendingExchange: false,
                exchangedMappings: [],
                resumable: false, updatedAt: Date(), failureReason: nil,
                appliedBytes: 0
            )
        }

        var resumableOnError = true
        do {
            if receipt.pendingExchange {
                switch MigrationResumeService.pendingExchangeDisposition(
                    receipt: receipt, plan: plan,
                    sourceRoot: plan.sourceContainerPath, targetRoot: plan.targetContainerPath
                ) {
                case .completedSwap(let key):
                    if !receipt.exchangedMappings.contains(key) {
                        receipt.exchangedMappings.append(key)
                    }
                    receipt.pendingExchange = false
                    receipt.pendingExchangeDetail = nil
                    receipt.updatedAt = Date()
                    try MigrationCheckpointStore.save(receipt, force: true)
                case .notSwapped:
                    receipt.pendingExchange = false
                    receipt.pendingExchangeDetail = nil
                    receipt.updatedAt = Date()
                    try MigrationCheckpointStore.save(receipt, force: true)
                case .ambiguous, .notPending:
                    throw EngineError.containerChanged("unresolved pending exchange; verify both sides before retry")
                }
            }

            // Snapshot committed records before flipping state; resumable stays
            // true only in persisted interrupted receipts, false while running.
            try MigrationCheckpointStore.save(receipt, force: true)
            onProgress(receipt)

            if resumeState != nil {
                cleanOrphanTemps(plan: plan)
            }

            var timeMark = Date()
            var byteMark = receipt.completedBytes
            var fileMark = receipt.completedFiles

            if plan.mode != .exchange {
                let committedRecords = MigrationResumeService.committedFiles(receipt: receipt, plan: plan)
                let committedKeys = Set(committedRecords.map {
                    MigrationPathMath.normalizeRelativePath($0.relativePath, allowEmpty: true) ?? $0.relativePath
                })
                var countedFileKeys = Set(committedRecords.filter { !$0.isDirectory }.map {
                    MigrationPathMath.normalizeRelativePath($0.relativePath, allowEmpty: true) ?? $0.relativePath
                })
                let hasCursor = receipt.lastCompletedPath != nil

                for record in plan.files {
                    try token.check()
                    let recordKey = MigrationPathMath.normalizeRelativePath(record.relativePath, allowEmpty: true)
                        ?? record.relativePath

                    if resumeState != nil, hasCursor, committedKeys.contains(recordKey),
                       targetMatchesRecord(record, plan: plan) {
                        continue
                    }

                    if record.isDirectory {
                        try handleDirectory(record, plan: plan)
                    } else {
                        _ = try copyOne(record, plan: plan, token: token)
                    }

                    if countedFileKeys.insert(recordKey).inserted {
                        if !record.isDirectory {
                            receipt.completedBytes += record.byteCount
                            receipt.appliedBytes = (receipt.appliedBytes ?? 0) + record.byteCount
                        }
                        receipt.completedFiles += 1
                    }
                    receipt.lastCompletedPath = record.relativePath
                    receipt.updatedAt = Date()

                    // Atomic receipt flush every 8 files or 200ms (plus every
                    // destructive step below). Receipt file is tiny; crash
                    // re-runs lag-window items idempotently.
                    let due = receipt.completedFiles - fileMark >= 8
                        || Date().timeIntervalSince(timeMark) >= 0.2
                        || receipt.completedBytes - byteMark >= 64 * 1_048_576
                    if due {
                        try MigrationCheckpointStore.save(receipt, force: true)
                        timeMark = Date()
                        byteMark = receipt.completedBytes
                        fileMark = receipt.completedFiles
                        onProgress(receipt)
                    }
                }

                // Persist cursor/completed progress BEFORE destructive sweep.
                try MigrationCheckpointStore.save(receipt, force: true)
                if plan.mode == .replace {
                    let skippedSymlinks = try sweepTargetOnly(plan: plan)
                    if !skippedSymlinks.isEmpty {
                        var warnings = receipt.safetyWarnings ?? []
                        warnings.append(contentsOf: skippedSymlinks.map {
                            "skipped target symlink (not followed or removed): \($0)"
                        })
                        receipt.safetyWarnings = Array(warnings.prefix(100))
                        receipt.updatedAt = Date()
                        try MigrationCheckpointStore.save(receipt, force: true)
                        onProgress(receipt)
                    }
                }
                try applyDirectoryModes(plan: plan)
            }

            if plan.mode == .exchange {
                for mapping in plan.mappings {
                    try token.check()
                    let key = MigrationPathMath.normalizeRelativePath(mapping.targetRelativePath)
                        ?? mapping.targetRelativePath
                    let alreadySwapped = Set(receipt.exchangedMappings.map {
                        MigrationPathMath.normalizeRelativePath($0) ?? $0
                    })
                    guard !alreadySwapped.contains(key) else { continue }

                    let sourcePath = MigrationTreeScanner.joinRoot(plan.sourceContainerPath, mapping.sourceRelativePath)
                    let targetPath = MigrationTreeScanner.joinRoot(plan.targetContainerPath, mapping.targetRelativePath)
                    var srcStat = stat(), dstStat = stat()
                    guard lstat(sourcePath, &srcStat) == 0, (srcStat.st_mode & S_IFMT) != S_IFLNK,
                          lstat(targetPath, &dstStat) == 0, (dstStat.st_mode & S_IFMT) != S_IFLNK,
                          srcStat.st_dev == dstStat.st_dev else {
                        throw EngineError.containerUnavailable("exchange root missing, symlink or cross-volume")
                    }

                    receipt.pendingExchange = true
                    receipt.pendingExchangeDetail = MigrationPendingExchange(
                        sourcePath: MigrationPathMath.canonicalContainerPath(sourcePath),
                        targetPath: MigrationPathMath.canonicalContainerPath(targetPath),
                        targetRelativePath: key,
                        sourceInode: UInt64(srcStat.st_ino),
                        targetInode: UInt64(dstStat.st_ino),
                        device: UInt64(srcStat.st_dev)
                    )
                    receipt.updatedAt = Date()
                    try MigrationCheckpointStore.save(receipt, force: true)

                    do {
                        try MigrationFileCopy.swapPaths(sourcePath, targetPath)
                    } catch let error as MigrationFileCopy.CopyError {
                        if case .swapUnsupported = error {
                            // RENAME_SWAP failed synchronously without swapping.
                            receipt.pendingExchange = false
                            receipt.pendingExchangeDetail = nil
                            resumableOnError = false
                        }
                        throw error
                    }

                    receipt.pendingExchange = false
                    receipt.pendingExchangeDetail = nil
                    if !receipt.exchangedMappings.contains(key) {
                        receipt.exchangedMappings.append(key)
                    }
                    receipt.updatedAt = Date()
                    try MigrationCheckpointStore.save(receipt, force: true)
                    onProgress(receipt)
                }
            }

            receipt.state = .completed
            receipt.resumable = false
            receipt.pendingExchange = false
            receipt.pendingExchangeDetail = nil
            receipt.failureReason = nil
            receipt.updatedAt = Date()
            try MigrationCheckpointStore.save(receipt, force: true)
            onProgress(receipt)
            return receipt
        } catch {
            // Every non-success branch (CancellationError, Task cancellation,
            // I/O throw, preflight throw inside run) lands here and flushes
            // .interrupted synchronously with pendingExchange detail intact.
            let reason = (error is CancellationError || token.isCancelled)
                ? "cancelled" : String(describing: error)
            receipt.state = .interrupted
            receipt.resumable = resumableOnError
            receipt.failureReason = reason
            receipt.updatedAt = Date()
            try? MigrationCheckpointStore.save(receipt, force: true)
            onProgress(receipt)
            throw error
        }
    }

    /// Marks a running receipt interrupted and force-flushes to disk.
    func markInterrupted(_ receipt: MigrationReceipt, reason: String) {
        var updated = receipt
        updated.state = .interrupted
        updated.resumable = true
        updated.failureReason = reason
        updated.updatedAt = Date()
        try? MigrationCheckpointStore.save(updated, force: true)
    }

    // MARK: - Per-entry handlers

    private func copyOne(_ record: MigrationFileRecord, plan: MigrationPlan,
                         token: CancellationToken) throws -> String {
        let mapping = mapping(for: record.relativePath, plan: plan)
        let sourcePath = MigrationTreeScanner.joinRoot(plan.sourceContainerPath, record.relativePath)
        let targetRelative = remapRelative(record.relativePath, from: mapping.sourceRelativePath,
                                           to: mapping.targetRelativePath)
        guard let normalizedTargetRel = MigrationPathMath.normalizeRelativePath(targetRelative) else {
            throw EngineError.invalidRelativePath(targetRelative)
        }
        let targetRootPath = MigrationPathMath.canonicalContainerPath(plan.targetContainerPath)
        let destDirRel = (normalizedTargetRel as NSString).deletingLastPathComponent
        let destName = (normalizedTargetRel as NSString).lastPathComponent
        let destDirPath = destDirRel.isEmpty
            ? targetRootPath : (targetRootPath as NSString).appendingPathComponent(destDirRel)
        let destination = (destDirPath as NSString).appendingPathComponent(destName)

        let rootFD = try MigrationDirFD.openRoot(targetRootPath)
        defer { close(rootFD) }
        let parentFD = try MigrationDirFD.openDirectoryFD(rootFD: rootFD, relativePath: destDirRel, create: true)
        defer { close(parentFD) }

        if let existing = MigrationDirFD.lstatAt(parentFD, destName) {
            guard (existing.st_mode & S_IFMT) != S_IFLNK else {
                throw EngineError.targetSymlinkRejected(normalizedTargetRel)
            }
            guard (existing.st_mode & S_IFMT) == S_IFREG else {
                throw EngineError.destinationChanged(destination)
            }
        }

        let tempName = destName + ".\(UUID().uuidString)" + MigrationFileCopy.partialSuffix
        let tempFullPath = (destDirPath as NSString).appendingPathComponent(tempName)
        let journalKey = destDirRel.isEmpty ? tempName : destDirRel + "/" + tempName
        try MigrationCheckpointStore.notePendingTemp(planID: plan.id, tempName: journalKey)
        defer {
            // Only clear the journal entry once the temp is actually gone.
            if MigrationDirFD.lstatAt(parentFD, tempName) == nil {
                MigrationCheckpointStore.clearPendingTemp(planID: plan.id, tempName: journalKey)
            }
        }

        let expected: MigrationFileRecord?
        if let st = MigrationDirFD.lstatAt(parentFD, destName) {
            expected = MigrationFileRecord(
                relativePath: normalizedTargetRel, isDirectory: false,
                byteCount: Int64(st.st_size), inode: UInt64(st.st_ino),
                device: UInt64(st.st_dev),
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                sha256: nil, mode: UInt32(st.st_mode & 0o777)
            )
        } else {
            expected = nil
        }

        let sourceMode = mode_t(record.mode ?? 0o644)
        let tempFD = openat(parentFD, tempName,
                            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, sourceMode)
        guard tempFD >= 0 else {
            throw MigrationFileCopy.CopyError.cloneAndCopyFailed("openat temp failed errno \(errno)")
        }
        var copyError: Error?
        var hash = ""
        do {
            hash = try MigrationFileCopy.copyToDescriptor(
                source: sourcePath, destinationFD: tempFD, expected: record, token: token
            )
        } catch {
            copyError = error
        }
        close(tempFD)
        if let copyError {
            unlinkat(parentFD, tempName, 0)
            throw copyError
        }

        // Carry NSFileProtection class onto staging before atomic rename.
        let fm = FileManager.default
        let protectionKey = FileAttributeKey(rawValue: "NSFileProtection")
        if let sourceAttrs = try? fm.attributesOfItem(atPath: sourcePath),
           let protection = sourceAttrs[protectionKey] {
            do {
                try fm.setAttributes([protectionKey: protection], ofItemAtPath: tempFullPath)
            } catch {
                log("migration: could not copy file protection class for \(targetRelative): \(error)")
            }
        }

        try MigrationFileCopy.commitTempInDirectory(
            directoryFD: parentFD, tempName: tempName, destinationName: destName,
            displayPath: destination, expected: expected, token: token
        )
        return hash
    }

    private func handleDirectory(_ record: MigrationFileRecord, plan: MigrationPlan) throws {
        let mapping = mapping(for: record.relativePath, plan: plan)
        let targetRelative = remapRelative(record.relativePath, from: mapping.sourceRelativePath,
                                           to: mapping.targetRelativePath)
        guard let targetRel = MigrationPathMath.normalizeRelativePath(targetRelative) else {
            throw EngineError.invalidRelativePath(targetRelative)
        }
        let targetRootPath = MigrationPathMath.canonicalContainerPath(plan.targetContainerPath)
        let parentRel = (targetRel as NSString).deletingLastPathComponent
        let name = (targetRel as NSString).lastPathComponent

        let rootFD = try MigrationDirFD.openRoot(targetRootPath)
        defer { close(rootFD) }
        let parentFD = try MigrationDirFD.openDirectoryFD(rootFD: rootFD, relativePath: parentRel, create: true)
        defer { close(parentFD) }

        if let st = MigrationDirFD.lstatAt(parentFD, name) {
            guard (st.st_mode & S_IFMT) != S_IFLNK else {
                throw EngineError.targetSymlinkRejected(targetRel)
            }
            if (st.st_mode & S_IFMT) == S_IFDIR { return }
            guard plan.mode == .replace, (st.st_mode & S_IFMT) == S_IFREG else {
                throw EngineError.destinationChanged("non-directory blocks directory: \(targetRel)")
            }
            guard unlinkat(parentFD, name, 0) == 0 else {
                throw EngineError.destinationChanged("unlink blocking file failed errno \(errno)")
            }
        }

        if mkdirat(parentFD, name, mode_t(record.mode ?? 0o755)) != 0 && errno != EEXIST {
            throw EngineError.containerUnavailable("mkdirat \(targetRel) errno \(errno)")
        }
        guard let childFD = try MigrationDirFD.openExistingDirectoryFD(
            rootFD: parentFD, relativePath: name
        ) else {
            throw EngineError.containerUnavailable("created directory missing \(targetRel)")
        }
        close(childFD)
    }

    private func applyDirectoryModes(plan: MigrationPlan) throws {
        let rootFD = try MigrationDirFD.openRoot(plan.targetContainerPath)
        defer { close(rootFD) }
        for record in plan.files where record.isDirectory {
            let mapping = mapping(for: record.relativePath, plan: plan)
            let targetRel = remapRelative(record.relativePath, from: mapping.sourceRelativePath,
                                           to: mapping.targetRelativePath)
            guard let rel = MigrationPathMath.normalizeRelativePath(targetRel), !rel.isEmpty,
                  let mode = record.mode else { continue }
            if let dirFD = try MigrationDirFD.openExistingDirectoryFD(rootFD: rootFD, relativePath: rel) {
                _ = fchmod(dirFD, mode_t(mode & 0o777))
                close(dirFD)
            }
        }
    }

    /// Sweeps target-only files and empty dirs WITHOUT removingItem:
    /// every deletion is unlinkat relative to a verified O_NOFOLLOW parent fd
    /// after fstatat + realpath containment checks. Symlinks are skipped.
    private func sweepTargetOnly(plan: MigrationPlan) throws -> [String] {
        let rootPath = MigrationPathMath.canonicalContainerPath(plan.targetContainerPath)
        let rootFD = try MigrationDirFD.openRoot(rootPath)
        defer { close(rootFD) }

        var sourceTargetPaths = Set<String>()
        for mapping in plan.mappings {
            if let rootTarget = MigrationPathMath.normalizeRelativePath(mapping.targetRelativePath) {
                sourceTargetPaths.insert(rootTarget)
            }
        }
        for record in plan.files {
            let m = mapping(for: record.relativePath, plan: plan)
            let targetRel = remapRelative(record.relativePath, from: m.sourceRelativePath,
                                           to: m.targetRelativePath)
            if let normalized = MigrationPathMath.normalizeRelativePath(targetRel) {
                sourceTargetPaths.insert(normalized)
            }
        }

        var candidates: [(entry: MigrationTreeScanner.TargetTreeEntry, parentRel: String)] = []
        var skippedSymlinks: [String] = []
        for mapping in plan.mappings {
            let tree = try MigrationTreeScanner.collectTargetTree(
                targetContainerRoot: rootPath, relativeRoot: mapping.targetRelativePath
            )
            for entry in tree.entries {
                if entry.isSymlink {
                    if !skippedSymlinks.contains(entry.relativePath) {
                        skippedSymlinks.append(entry.relativePath)
                    }
                    continue // never follow and never unlink target symlinks in sweep
                }
                if sourceTargetPaths.contains(entry.relativePath) { continue }
                let parentRel = (entry.relativePath as NSString).deletingLastPathComponent
                candidates.append((entry, parentRel))
            }
        }

        // Deepest entries first so files disappear before their parent dirs.
        candidates.sort { lhs, rhs in
            let dl = lhs.entry.relativePath.split(separator: "/").count
            let dr = rhs.entry.relativePath.split(separator: "/").count
            if dl != dr { return dl > dr }
            return lhs.entry.relativePath > rhs.entry.relativePath
        }

        var deletedInodes = Set<String>()
        for (entry, parentRel) in candidates {
            let key = "\(entry.device):\(entry.inode)"
            guard deletedInodes.insert(key).inserted else { continue }
            let parentFD: Int32
            do {
                parentFD = try MigrationDirFD.openDirectoryFD(rootFD: rootFD, relativePath: parentRel)
            } catch EngineError.targetSymlinkRejected {
                skippedSymlinks.append(entry.relativePath)
                continue
            }
            defer { close(parentFD) }

            guard let current = MigrationDirFD.lstatAt(parentFD, entry.name) else { continue }
            let currentKind = current.st_mode & S_IFMT
            guard currentKind != S_IFLNK,
                  UInt64(current.st_ino) == entry.inode,
                  UInt64(current.st_dev) == entry.device,
                  MigrationDirFD.isInsideCanonicalRoot(childFullPath: entry.path, rootFullPath: rootPath) else {
                skippedSymlinks.append(entry.relativePath + " (changed during sweep)")
                continue
            }
            let flags = entry.isDirectory ? AT_REMOVEDIR : 0
            if unlinkat(parentFD, entry.name, flags) != 0 {
                let err = errno
                if err == ENOTEMPTY || err == ENOENT {
                    // Non-empty because a child symlink was deliberately skipped.
                    continue
                }
                throw EngineError.containerUnavailable("target sweep unlinkat failed errno \(err)")
            }
        }
        return skippedSymlinks
    }

    /// Removes ONLY exact partial temp paths recorded in this task's journal.
    /// Never glob-deletes by suffix and never follows symlinks.
    private func cleanOrphanTemps(plan: MigrationPlan) {
        let journal = MigrationCheckpointStore.readJournal(plan.id)
        guard !journal.pendingTemps.isEmpty else { return }
        let rootPath = MigrationPathMath.canonicalContainerPath(plan.targetContainerPath)
        guard let rootFD = try? MigrationDirFD.openRoot(rootPath) else { return }
        defer { close(rootFD) }

        var legacyNames = Set<String>()
        var relativePaths = Set<String>()
        for entry in journal.pendingTemps {
            if entry.contains("/") {
                if let rel = MigrationPathMath.normalizeRelativePath(entry) { relativePaths.insert(rel) }
            } else if !entry.isEmpty, !entry.contains("..") {
                legacyNames.insert(entry)
            }
        }

        for mapping in plan.mappings {
            if let tree = try? MigrationTreeScanner.collectTargetTree(
                targetContainerRoot: rootPath, relativeRoot: mapping.targetRelativePath
            ) {
                for item in tree.entries where !item.isSymlink && !item.isDirectory {
                    if legacyNames.contains(item.name) {
                        relativePaths.insert(item.relativePath)
                    }
                }
            }
        }

        for rel in relativePaths {
            let parentRel = (rel as NSString).deletingLastPathComponent
            let name = (rel as NSString).lastPathComponent
            guard let parentFD = try? MigrationDirFD.openExistingDirectoryFD(
                rootFD: rootFD, relativePath: parentRel
            ) else { continue }
            let fullPath = (rootPath as NSString).appendingPathComponent(rel)
            if let st = MigrationDirFD.lstatAt(parentFD, name),
               (st.st_mode & S_IFMT) == S_IFREG,
               MigrationDirFD.isInsideCanonicalRoot(childFullPath: fullPath, rootFullPath: rootPath) {
                _ = unlinkat(parentFD, name, 0)
            }
            close(parentFD)
        }
        MigrationCheckpointStore.clearJournal(planID: plan.id)
    }

    private func targetMatchesRecord(_ record: MigrationFileRecord, plan: MigrationPlan) -> Bool {
        let mapping = mapping(for: record.relativePath, plan: plan)
        let targetRel = remapRelative(record.relativePath, from: mapping.sourceRelativePath,
                                       to: mapping.targetRelativePath)
        let path = MigrationTreeScanner.joinRoot(plan.targetContainerPath, targetRel)
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return false }
        if record.isDirectory { return (st.st_mode & S_IFMT) == S_IFDIR }
        return (st.st_mode & S_IFMT) == S_IFREG && Int64(st.st_size) == record.byteCount
    }

    // MARK: - Helpers

    private static func normalizedMappings(_ mappings: [MigrationMapping]) throws -> [MigrationMapping] {
        try mappings.map { mapping in
            guard let source = MigrationPathMath.normalizeRelativePath(mapping.sourceRelativePath, allowEmpty: true),
                  let target = MigrationPathMath.normalizeRelativePath(mapping.targetRelativePath, allowEmpty: false) else {
                throw EngineError.invalidRelativePath(mapping.targetRelativePath)
            }
            return MigrationMapping(id: mapping.id, sourceRelativePath: source, targetRelativePath: target)
        }
    }

    private static func exchangeTargetOverlaps(_ mappings: [MigrationMapping]) -> [String] {
        let roots = mappings.map(\.targetRelativePath).sorted()
        var conflicts: [String] = []
        for i in roots.indices {
            for j in roots.indices where i != j {
                if roots[j].hasPrefix(roots[i] + "/") { conflicts.append(roots[j]) }
            }
        }
        return Array(Set(conflicts)).sorted()
    }

    static func checkNotRunning(sourceBundleID: String, targetBundleID: String,
                                allowRunning: Bool) throws {
        guard !allowRunning else { return }
        let running = MigrationAppRunGuard.runningBundleIDs([sourceBundleID, targetBundleID])
        if !running.isEmpty {
            throw EngineError.runningApps(running)
        }
        MigrationAppRunGuard.logUnknownProbeOnce(bundleID: sourceBundleID)
        if targetBundleID != sourceBundleID {
            MigrationAppRunGuard.logUnknownProbeOnce(bundleID: targetBundleID)
        }
    }

    private func enoughSpace(at path: String, needed: Int64) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        return Int64(available) >= needed
    }

    private func hasImmutableFlags(_ flags: UInt32) -> Bool {
        let mask = UInt32(SF_IMMUTABLE) | UInt32(UF_IMMUTABLE)
            | UInt32(SF_APPEND) | UInt32(UF_APPEND)
        return (flags & mask) != 0
    }

    private func mapping(for relativePath: String, plan: MigrationPlan) -> MigrationMapping {
        MigrationPathMath.mapping(for: relativePath, in: plan.mappings) ?? plan.mappings[0]
    }

    private static func mapping(for relativePath: String, planMappings: [MigrationMapping]) -> MigrationMapping? {
        MigrationPathMath.mapping(for: relativePath, in: planMappings)
    }

    private func remapRelative(_ relative: String, from sourceRoot: String, to targetRoot: String) -> String {
        MigrationPathMath.remap(relative, from: sourceRoot, to: targetRoot)
    }
}
