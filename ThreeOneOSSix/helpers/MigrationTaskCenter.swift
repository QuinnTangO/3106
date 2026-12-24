import Foundation
import Combine

private final class MigrationReceiptSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: MigrationReceipt?
    func set(_ receipt: MigrationReceipt) { lock.lock(); stored = receipt; lock.unlock() }
    func get() -> MigrationReceipt? { lock.lock(); defer { lock.unlock() }; return stored }
}

/// @MainActor state hub for migration tasks: pending resumes surfaced at
/// launch, in-flight progress for the picker flow, and stored-config sets.
@MainActor
final class MigrationTaskCenter: ObservableObject {

    @Published var pendingResumes: [MigrationReceipt] = []
    @Published var activeReceipt: MigrationReceipt?
    @Published var isRunning = false
    @Published var storedSets: [MigrationConfigBackupService.ImportedSet] = []
    /// Set when fresh container resolution found a different path than the
    /// picker cache (or an unstarted resume was retargeted).
    @Published var pathRefreshNotice: String?
    /// Localized blocking/error message (running apps, symlinks, collisions…).
    @Published var lastErrorMessage: String?

    private var engine: MigrationEngine?
    private var token: CancellationToken?
    private var heldPair: MigrationAppResolver.ResolvedPair?
    private var progressSink: AnyCancellable?
    private let progressSubject = PassthroughSubject<MigrationReceipt, Never>()

    init() {
        progressSink = progressSubject
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] receipt in
                guard let self = self else { return }
                if let current = self.activeReceipt, current.updatedAt > receipt.updatedAt { return }
                self.activeReceipt = receipt
            }
    }

    // MARK: - Discovery

    func refreshPendingResumes() {
        pendingResumes = MigrationResumeService.scanInterrupted()
    }

    func refreshStoredSets() {
        storedSets = MigrationConfigBackupService.storedSets()
    }

    func dismissReceipt(_ receipt: MigrationReceipt) {
        pendingResumes.removeAll { $0.id == receipt.id }
        MigrationCheckpointStore.remove(planID: receipt.id)
    }

    // MARK: - Run lifecycle

    func startTask(source: InstalledApp, target: InstalledApp,
                   mappings: [MigrationMapping], mode: TransferMode,
                   preSnapshotTarget: Bool,
                   allowRunningApps: Bool = false) async {
        guard !isRunning else { return }
        isRunning = true
        activeReceipt = nil
        lastErrorMessage = nil
        pathRefreshNotice = nil

        let token = CancellationToken()
        let engine = MigrationEngine()
        let box = MigrationReceiptSnapshotBox()
        self.token = token
        self.engine = engine

        do {
            let resolved = try MigrationAppResolver.resolve(
                sourceBundleID: source.bundleID, targetBundleID: target.bundleID
            )
            heldPair = resolved

            let sourceChanged = MigrationPathMath.canonicalContainerPath(source.containerPath)
                != resolved.sourcePath
            let targetChanged = MigrationPathMath.canonicalContainerPath(target.containerPath)
                != resolved.targetPath
            if sourceChanged || targetChanged {
                log("migration: refreshed container path(s) — source \(source.containerPath) -> \(resolved.sourcePath), target \(target.containerPath) -> \(resolved.targetPath)")
                pathRefreshNotice = localized("migration.notice.container_refreshed",
                                              "容器路径已刷新，已改用应用的最新容器位置。")
            }

            // Critical P1-1 fix: pass freshSource/freshTarget, never the stale
            // InstalledApp structs captured when the picker opened.
            let plan = try await engine.prepare(
                source: resolved.freshSource, target: resolved.freshTarget,
                mappings: mappings, mode: mode, preSnapshotTarget: preSnapshotTarget,
                allowRunningApps: allowRunningApps
            )
            let receipt = try await engine.run(plan: plan, token: token,
                                               allowRunningApps: allowRunningApps) { receipt in
                box.set(receipt)
            }
            progressSubject.send(receipt)
            isRunning = false
            activeReceipt = receipt
            finishCurrentTask()
            refreshPendingResumes()
        } catch is CancellationError {
            if let interrupted = box.get() { progressSubject.send(interrupted) }
            isRunning = false
            finishCurrentTask()
            refreshPendingResumes()
        } catch {
            if let failed = box.get(), failed.state == .interrupted || failed.state == .failed {
                activeReceipt = failed
                progressSubject.send(failed)
            }
            lastErrorMessage = userFacingMessage(for: error)
            isRunning = false
            finishCurrentTask()
            refreshPendingResumes()
            log("migration: failed — \(error)")
        }
    }

    func cancelActive() {
        token?.cancel(reason: "user requested from UI")
    }

    private func finishCurrentTask() {
        heldPair?.release()
        heldPair = nil
        engine = nil
        token = nil
    }

    /// Resume entry point with strict unstarted-vs-partial container policy.
    func resume(receipt: MigrationReceipt) async -> ResumeVerdict? {
        guard !isRunning else { return nil }
        lastErrorMessage = nil
        guard let storedPlan = MigrationCheckpointStore.loadPlan(planID: receipt.id) else {
            dismissReceipt(receipt)
            return nil
        }
        let resolved: MigrationAppResolver.ResolvedPair
        do {
            resolved = try MigrationAppResolver.resolve(
                sourceBundleID: storedPlan.sourceBundleID,
                targetBundleID: storedPlan.targetBundleID
            )
        } catch {
            lastErrorMessage = localized("migration.error.container_missing",
                                         "无法找到应用的当前容器目录。")
            return .appMissing(side: storedPlan.sourceBundleID)
        }
        defer { resolved.release() }

        let plan: MigrationPlan
        do {
            plan = try MigrationResumeService.planForResume(
                storedPlan: storedPlan, receipt: receipt,
                liveSourcePath: resolved.sourcePath, liveTargetPath: resolved.targetPath
            )
        } catch EngineError.containerChanged(let side) {
            // Never write into the old half-migrated UUID or blind-switch a
            // half task to a new UUID: record and surface rollback guidance.
            var marked = receipt
            marked.state = .interrupted
            marked.resumable = true
            marked.failureReason = localized("migration.error.container_changed_rollback",
                                              "目标容器已变化，请回滚后重新开始迁移。")
            marked.updatedAt = Date()
            try? MigrationCheckpointStore.save(marked, force: true)
            lastErrorMessage = marked.failureReason
            refreshPendingResumes()
            return .containerChangedNeedsRollback(side: side)
        } catch {
            lastErrorMessage = userFacingMessage(for: error)
            return .targetChanged(path: String(describing: error))
        }

        // Hold grants on recorded roots too when partial progress continues on
        // an older container path while MCM already resolves a different one.
        var extraGrants: [Int64] = []
        if MigrationResumeService.hasPartialWrites(receipt) {
            for root in [plan.sourceContainerPath, plan.targetContainerPath] {
                let handle = ContainerStore.grantContainerAccess(root)
                if handle >= 0 { extraGrants.append(handle) }
            }
        }
        defer { for grant in extraGrants { SandboxAccess.release(grant) } }

        var effectiveReceipt = receipt
        if plan.sourceContainerPath != storedPlan.sourceContainerPath
            || plan.targetContainerPath != storedPlan.targetContainerPath {
            do {
                try MigrationCheckpointStore.savePlan(plan)
                effectiveReceipt.plan = plan.summary
                effectiveReceipt.updatedAt = Date()
                try MigrationCheckpointStore.save(effectiveReceipt, force: true)
                pathRefreshNotice = localized("migration.notice.container_refreshed",
                                              "容器路径已刷新，已改用应用的最新容器位置。")
                log("migration resume: unstarted task retargeted to fresh containers")
            } catch {
                lastErrorMessage = userFacingMessage(for: error)
                return .containerMoved(resolvedSource: plan.sourceContainerPath,
                                       resolvedTarget: plan.targetContainerPath)
            }
        }

        // Partial tasks are validated against their recorded roots; unstarted
        // tasks were retargeted above so recorded == fresh paths now.
        let report = MigrationResumeService.validate(
            effectiveReceipt,
            resolvedSource: plan.sourceContainerPath,
            resolvedTarget: plan.targetContainerPath,
            depth: .fast, allowPathRefresh: false
        )
        guard case .ready = report.verdict else {
            if case .containerChangedNeedsRollback = report.verdict {
                lastErrorMessage = localized("migration.error.container_changed_rollback",
                                              "目标容器已变化，请回滚后重新开始迁移。")
            }
            return report.verdict
        }

        let engine = MigrationEngine()
        let token = CancellationToken()
        let box = MigrationReceiptSnapshotBox()
        self.engine = engine
        self.token = token
        isRunning = true
        do {
            let updated = try await engine.run(plan: plan, resumeState: effectiveReceipt,
                                               token: token, allowRunningApps: false) { receipt in
                box.set(receipt)
            }
            progressSubject.send(updated)
            isRunning = false
            activeReceipt = updated
            finishCurrentTask()
            refreshPendingResumes()
            return nil
        } catch {
            if let failed = box.get() {
                progressSubject.send(failed)
                if failed.state == .interrupted || failed.state == .failed { activeReceipt = failed }
            }
            lastErrorMessage = userFacingMessage(for: error)
            isRunning = false
            finishCurrentTask()
            refreshPendingResumes()
            log("migration resume: failed — \(error)")
            return nil
        }
    }

    // MARK: - User-facing messages

    private func localized(_ key: String, _ fallback: String, _ args: CVarArg...) -> String {
        Self.localized(key, fallback, args)
    }

    private static func localized(_ key: String, _ fallback: String, _ args: [CVarArg]) -> String {
        let found = NSLocalizedString(key, comment: "")
        let format = found == key ? fallback : found
        return args.isEmpty ? format : String(format: format, locale: Locale.current, arguments: args)
    }

    private func userFacingMessage(for error: Error) -> String { Self.userFacingMessage(for: error) }

    private static func userFacingMessage(for error: Error) -> String {
        if let engineError = error as? EngineError {
            switch engineError {
            case .runningApps:
                return localized("migration.error.running_apps",
                                 "源或目标应用正在运行。请彻底退出这两个应用后再开始迁移。", [])
            case .containerChanged:
                return localized("migration.error.container_changed_rollback",
                                 "目标容器已变化，请回滚后重新开始迁移。", [])
            case .targetSymlinkRejected(let path):
                return localized("migration.error.target_symlink",
                                 "目标路径包含符号链接，已拒绝写入或删除：%@", [path])
            case .targetCollision(let paths):
                return localized("migration.error.target_collision",
                                 "迁移目标路径存在冲突，请调整映射后重试：%@",
                                 [paths.prefix(5).joined(separator: ", ")])
            case .immutableFiles(let paths):
                return localized("migration.error.immutable_files",
                                 "检测到锁定的文件（immutable 标志），请先解锁或处理来源应用后再迁移：%@",
                                 [paths.prefix(5).joined(separator: ", ")])
            default:
                break
            }
        }
        return localized("migration.error.resume_failed", "迁移未能继续：%@", [String(describing: error)])
    }
}
