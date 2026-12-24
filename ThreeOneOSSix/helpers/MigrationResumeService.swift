import Foundation
import Darwin
import CryptoKit

/// Startup discovery, container-drift policy and resume validation.
enum MigrationResumeService {

    enum ValidationDepth {
        case fast    // exists + non-symlink regular file + size (and recorded hash)
        case deep    // source/target SHA-256 equality
    }

    struct ValidationReport {
        var verdict: ResumeVerdict
        var mismatches: [String]
        var verifiedFiles: Int
    }

    enum PendingExchangeDisposition {
        case notPending
        case completedSwap(String)
        case notSwapped
        case ambiguous
    }

    // MARK: - Discovery

    static func scanInterrupted(now: Date = Date()) -> [MigrationReceipt] {
        MigrationCheckpointStore.loadAll().filter { receipt in
            switch receipt.state {
            case .interrupted:
                return receipt.resumable
            case .running:
                return now.timeIntervalSince(receipt.updatedAt) > 300
            default:
                return false
            }
        }
    }

    // MARK: - Unstarted vs partial write policy

    /// True once any byte or exchange has been applied (or a cursor/commit
    /// exists). Only genuinely unstarted tasks may switch to a new UUID path.
    static func hasPartialWrites(_ receipt: MigrationReceipt) -> Bool {
        if receipt.pendingExchange { return true }
        if (receipt.appliedBytes ?? receipt.completedBytes) > 0 { return true }
        if receipt.lastCompletedPath != nil { return true }
        return !receipt.exchangedMappings.isEmpty
    }

    /// Computes the plan to use for resume:
    /// - unstarted: retargets to freshly resolved canonical container paths.
    /// - partially written: NEVER switches paths. Verifies recorded roots
    ///   exist, are non-symlink directories and match recorded (dev, ino);
    ///   throws EngineError.containerChanged otherwise.
    static func planForResume(storedPlan: MigrationPlan,
                              receipt: MigrationReceipt,
                              liveSourcePath: String,
                              liveTargetPath: String,
                              fileManager: FileManager = .default) throws -> MigrationPlan {
        if !hasPartialWrites(receipt) {
            var updated = storedPlan
            updated.sourceContainerPath = MigrationPathMath.canonicalContainerPath(liveSourcePath)
            updated.targetContainerPath = MigrationPathMath.canonicalContainerPath(liveTargetPath)
            return updated
        }

        if !rootMatchesRecorded(path: storedPlan.sourceContainerPath,
                                expectedInode: receipt.plan.sourceRootInode,
                                expectedDevice: receipt.plan.sourceRootDevice) {
            throw EngineError.containerChanged("source")
        }
        if !rootMatchesRecorded(path: storedPlan.targetContainerPath,
                                expectedInode: receipt.plan.targetRootInode,
                                expectedDevice: receipt.plan.targetRootDevice) {
            throw EngineError.containerChanged("target")
        }
        return storedPlan
    }

    private static func rootMatchesRecorded(path: String,
                                            expectedInode: UInt64?,
                                            expectedDevice: UInt64?) -> Bool {
        let canonical = MigrationPathMath.canonicalContainerPath(path)
        var st = stat()
        guard lstat(canonical, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        if let expectedInode, UInt64(st.st_ino) != expectedInode { return false }
        if let expectedDevice, UInt64(st.st_dev) != expectedDevice { return false }
        return true
    }

    /// Resolves a recorded pending exchange against on-disk root inodes.
    static func pendingExchangeDisposition(receipt: MigrationReceipt,
                                           plan: MigrationPlan?,
                                           sourceRoot: String,
                                           targetRoot: String) -> PendingExchangeDisposition {
        guard receipt.pendingExchange else { return .notPending }
        guard let detail = receipt.pendingExchangeDetail else { return .ambiguous }
        var srcStat = stat(), dstStat = stat()
        let src = MigrationPathMath.canonicalContainerPath(detail.sourcePath)
        let dst = MigrationPathMath.canonicalContainerPath(detail.targetPath)
        guard lstat(src, &srcStat) == 0, lstat(dst, &dstStat) == 0,
              (srcStat.st_mode & S_IFMT) != S_IFLNK,
              (dstStat.st_mode & S_IFMT) != S_IFLNK,
              UInt64(srcStat.st_dev) == detail.device,
              UInt64(dstStat.st_dev) == detail.device else { return .ambiguous }
        let srcIno = UInt64(srcStat.st_ino), dstIno = UInt64(dstStat.st_ino)
        if dstIno == detail.sourceInode && srcIno == detail.targetInode {
            return .completedSwap(MigrationPathMath.normalizeRelativePath(detail.targetRelativePath)
                                  ?? detail.targetRelativePath)
        }
        if srcIno == detail.sourceInode && dstIno == detail.targetInode {
            return .notSwapped
        }
        _ = plan; _ = sourceRoot; _ = targetRoot
        return .ambiguous
    }

    // MARK: - Validation

    static func validate(_ receipt: MigrationReceipt,
                         resolvedSource: String?, resolvedTarget: String?,
                         depth: ValidationDepth,
                         fileManager: FileManager = .default,
                         allowPathRefresh: Bool = false) -> ValidationReport {
        if receipt.state == .completed {
            return ValidationReport(verdict: .alreadyCompleted, mismatches: [], verifiedFiles: 0)
        }
        let storedPlan = MigrationCheckpointStore.loadPlan(planID: receipt.id)
        if receipt.pendingExchange {
            let disposition = pendingExchangeDisposition(
                receipt: receipt, plan: storedPlan,
                sourceRoot: resolvedSource ?? receipt.plan.sourceContainerPath,
                targetRoot: resolvedTarget ?? receipt.plan.targetContainerPath
            )
            if case .ambiguous = disposition {
                return ValidationReport(verdict: .exchangeNeedsManualCheck, mismatches: [], verifiedFiles: 0)
            }
        }
        guard let sourcePath = resolvedSource else {
            return ValidationReport(verdict: .appMissing(side: receipt.plan.sourceBundleID), mismatches: [], verifiedFiles: 0)
        }
        guard let targetPath = resolvedTarget else {
            return ValidationReport(verdict: .appMissing(side: receipt.plan.targetBundleID), mismatches: [], verifiedFiles: 0)
        }

        let canonicalSource = MigrationPathMath.canonicalContainerPath(sourcePath)
        let canonicalTarget = MigrationPathMath.canonicalContainerPath(targetPath)
        let recordedSource = MigrationPathMath.canonicalContainerPath(receipt.plan.sourceContainerPath)
        let recordedTarget = MigrationPathMath.canonicalContainerPath(receipt.plan.targetContainerPath)
        if canonicalSource != recordedSource || canonicalTarget != recordedTarget {
            if hasPartialWrites(receipt) {
                if !rootMatchesRecorded(path: receipt.plan.targetContainerPath,
                                        expectedInode: receipt.plan.targetRootInode,
                                        expectedDevice: receipt.plan.targetRootDevice) {
                    return ValidationReport(verdict: .containerChangedNeedsRollback(side: "target"),
                                            mismatches: [], verifiedFiles: 0)
                }
                if !rootMatchesRecorded(path: receipt.plan.sourceContainerPath,
                                        expectedInode: receipt.plan.sourceRootInode,
                                        expectedDevice: receipt.plan.sourceRootDevice) {
                    return ValidationReport(verdict: .containerChangedNeedsRollback(side: "source"),
                                            mismatches: [], verifiedFiles: 0)
                }
            }
            if !allowPathRefresh {
                return ValidationReport(
                    verdict: .containerMoved(resolvedSource: canonicalSource, resolvedTarget: canonicalTarget),
                    mismatches: [], verifiedFiles: 0
                )
            }
        }

        guard let plan = storedPlan ?? loadPlanIfNeeded(receipt: receipt,
                                                       sourcePath: canonicalSource,
                                                       targetPath: canonicalTarget) else {
            return ValidationReport(verdict: .appMissing(side: receipt.plan.sourceBundleID),
                                    mismatches: [], verifiedFiles: 0)
        }
        if let cursor = receipt.lastCompletedPath,
           !plan.files.contains(where: {
               (MigrationPathMath.normalizeRelativePath($0.relativePath, allowEmpty: true)
                   ?? $0.relativePath) == (MigrationPathMath.normalizeRelativePath(cursor, allowEmpty: true)
                       ?? cursor)
           }) {
            return ValidationReport(verdict: .targetChanged(path: cursor),
                                    mismatches: [], verifiedFiles: 0)
        }

        let committed = committedFiles(receipt: receipt, plan: plan)
        var mismatches: [String] = []
        var verified = 0
        for record in committed where !record.isDirectory {
            let sourceFullPath = MigrationTreeScanner.joinRoot(canonicalSource, record.relativePath)
            let targetFullPath = targetFullPath(record: record, plan: plan, targetPath: canonicalTarget)
            guard let sourceSize = regularFileSize(sourceFullPath),
                  let targetSize = regularFileSize(targetFullPath),
                  sourceSize == record.byteCount, targetSize == record.byteCount else {
                mismatches.append(record.relativePath)
                continue
            }
            if record.sha256 != nil || depthIsDeep(depth) {
                let sourceHash = try? fileHashNoFollow(sourceFullPath)
                let targetHash = try? fileHashNoFollow(targetFullPath)
                if sourceHash == nil || sourceHash != targetHash {
                    mismatches.append(record.relativePath)
                    continue
                }
            }
            verified += 1
        }
        if !mismatches.isEmpty {
            return ValidationReport(verdict: .targetChanged(path: mismatches.first ?? ""),
                                    mismatches: mismatches, verifiedFiles: verified)
        }
        return ValidationReport(verdict: .ready, mismatches: [], verifiedFiles: verified)
    }

    private static func loadPlanIfNeeded(receipt: MigrationReceipt,
                                         sourcePath: String, targetPath: String) -> MigrationPlan? {
        // Unstarted tasks retargeted in memory before plan.json rewrite.
        guard let plan = MigrationCheckpointStore.loadPlan(planID: receipt.id) else { return nil }
        return plan
    }

    static func committedFiles(receipt: MigrationReceipt, plan: MigrationPlan) -> [MigrationFileRecord] {
        guard let cursor = receipt.lastCompletedPath else { return [] }
        let normalizedCursor = MigrationPathMath.normalizeRelativePath(cursor, allowEmpty: true) ?? cursor
        var committed: [MigrationFileRecord] = []
        for record in plan.files {
            committed.append(record)
            if (MigrationPathMath.normalizeRelativePath(record.relativePath, allowEmpty: true)
                ?? record.relativePath) == normalizedCursor {
                return committed
            }
        }
        return []
    }

    static func targetFullPath(record: MigrationFileRecord, plan: MigrationPlan, targetPath: String) -> String {
        let mapping = MigrationPathMath.mapping(for: record.relativePath, in: plan.mappings)
            ?? plan.mappings[0]
        let remainder = MigrationPathMath.remap(record.relativePath,
                                                from: mapping.sourceRelativePath,
                                                to: mapping.targetRelativePath)
        return MigrationTreeScanner.joinRoot(targetPath, remainder)
    }

    // MARK: - Primitives

    private static func depthIsDeep(_ depth: ValidationDepth) -> Bool {
        if case .deep = depth { return true }
        return false
    }

    private static func regularFileSize(_ path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(st.st_size)
    }

    static func fileHash(_ path: String, fileManager: FileManager) throws -> String {
        try fileHashNoFollow(path)
    }

    private static func fileHashNoFollow(_ path: String) throws -> String {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        defer { close(fd) }
        guard let hash = MigrationFileCopy.hashOfOpenFileDescriptor(fd) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return hash
    }
}
