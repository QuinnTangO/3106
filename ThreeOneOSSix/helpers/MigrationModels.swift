import Foundation
import Darwin
#if canImport(ObjectiveC)
import ObjectiveC
#endif

/// Data model for the dual-app folder migration engine (design inspired by
/// WCMigrate/XChatTransfer; independent implementation, zero copied code).
///
/// "WeChat migration" is not a hardcoded WeChat pathway: the engine moves
/// arbitrary user-selected files/folders between two application containers.
/// WeChat only gets sort priority and a label in the app picker UI.

enum TransferMode: String, Codable, CaseIterable, Identifiable {
    /// Source overwrites the target; target entries the source lacks are removed.
    case replace
    /// Same-name overwrite, target-only entries preserved.
    case merge
    /// Atomic two-way swap via renamex_np(RENAME_SWAP); errors out when the
    /// filesystem cannot swap — never degrades to copy.
    case exchange

    var id: String { rawValue }

    var riskKey: String {
        switch self {
        case .replace: return "risk.migration.replace"
        case .merge: return "risk.migration.merge"
        case .exchange: return "risk.migration.exchange"
        }
    }
}

/// One user-selected transfer unit: a container-relative path on the source
/// and where it should land relative to the target container root. The UI
/// may edit `targetRelativePath` (MappingView) but never outside the root.
struct MigrationMapping: Codable, Identifiable, Hashable {
    let id: UUID
    var sourceRelativePath: String
    var targetRelativePath: String

    init(id: UUID = UUID(), sourceRelativePath: String, targetRelativePath: String? = nil) {
        self.id = id
        self.sourceRelativePath = sourceRelativePath
        self.targetRelativePath = targetRelativePath ?? sourceRelativePath
    }
}

/// Snapshot record of one file or directory inside the selected tree.
struct MigrationFileRecord: Codable, Hashable {
    /// Path relative to the source mapping root.
    var relativePath: String
    var isDirectory: Bool
    var byteCount: Int64
    var inode: UInt64
    var device: UInt64
    var modifiedAt: Date
    /// Files only; computed during copy and re-verified on resume.
    var sha256: String?
    /// POSIX permission bits captured with lstat (preserved on landing).
    var mode: UInt32? = nil
}

/// Full plan produced by the engine's prepare phase. Persisted ONCE as
/// plan.json (the file list can be tens of thousands of entries); receipts
/// reference it by id and embed only the summary, keeping per-file checkpoint
/// writes small.
struct MigrationPlan: Codable, Hashable {
    var id: UUID
    var sourceBundleID: String
    var targetBundleID: String
    var sourceContainerPath: String
    var targetContainerPath: String
    var mode: TransferMode
    var mappings: [MigrationMapping]
    var files: [MigrationFileRecord]
    var totalBytes: Int64
    /// Whether prepare snapped a .3106save archive of the target first.
    var preSnapshotTarget: Bool
    var createdAt: Date
    var immutableSourceCount: Int? = nil
    var preflightNotes: [String]? = nil

    var summary: MigrationPlanSummary {
        let sourceRoot = MigrationPathMath.rootIdentity(sourceContainerPath)
        let targetRoot = MigrationPathMath.rootIdentity(targetContainerPath)
        return MigrationPlanSummary(
            id: id, sourceBundleID: sourceBundleID, targetBundleID: targetBundleID,
            sourceContainerPath: sourceContainerPath, targetContainerPath: targetContainerPath,
            mode: mode, mappings: mappings, totalBytes: totalBytes,
            preSnapshotTarget: preSnapshotTarget, createdAt: createdAt,
            fileCount: files.count,
            sourceRootInode: sourceRoot?.inode, targetRootInode: targetRoot?.inode,
            sourceRootDevice: sourceRoot?.device, targetRootDevice: targetRoot?.device
        )
    }
}

/// Receipt-sized projection of a plan (no file list).
struct MigrationPlanSummary: Codable, Hashable {
    var id: UUID
    var sourceBundleID: String
    var targetBundleID: String
    var sourceContainerPath: String
    var targetContainerPath: String
    var mode: TransferMode
    var mappings: [MigrationMapping]
    var totalBytes: Int64
    var preSnapshotTarget: Bool
    var createdAt: Date
    var fileCount: Int
    var sourceRootInode: UInt64? = nil
    var targetRootInode: UInt64? = nil
    var sourceRootDevice: UInt64? = nil
    var targetRootDevice: UInt64? = nil
}

struct MigrationReceipt: Codable, Hashable, Identifiable {
    enum State: String, Codable {
        case prepared
        case running
        case interrupted
        case completed
        case failed
    }

    var id: UUID
    var state: State
    var plan: MigrationPlanSummary
    var completedFiles: Int
    var completedBytes: Int64
    /// Tree-scan-order cursor: the last file whose commit was observed.
    var lastCompletedPath: String?
    /// Set before a RENAME_SWAP, cleared after — an interrupted exchange pair
    /// needs a human "did it already swap?" check before resuming.
    var pendingExchange: Bool
    /// Target-relative paths of mappings whose swap already committed.
    /// Resume skips these — RENAME_SWAP is atomic but a re-executed swap
    /// would swap the trees BACK.
    var exchangedMappings: [String]
    var resumable: Bool
    var updatedAt: Date
    var failureReason: String?
    /// Bytes actually committed; used to distinguish unstarted vs partial runs.
    var appliedBytes: Int64? = nil
    /// Detailed pre-swap identity journal for safe crash resolution.
    var pendingExchangeDetail: MigrationPendingExchange? = nil
    /// Non-fatal safety notices (e.g. skipped target-side symlinks).
    var safetyWarnings: [String]? = nil
}

struct MigrationPendingExchange: Codable, Hashable {
    var sourcePath: String
    var targetPath: String
    var targetRelativePath: String
    var sourceInode: UInt64
    var targetInode: UInt64
    var device: UInt64
}

/// Resume-time verdict after validating a stored receipt against the live
/// containers.
enum ResumeVerdict: Equatable {
    case ready
    case containerMoved(resolvedSource: String, resolvedTarget: String)
    case appMissing(side: String)
    case alreadyCompleted
    case targetChanged(path: String)
    case exchangeNeedsManualCheck
    case containerChangedNeedsRollback(side: String)
}

/// Pure container-relative path math shared by the engine, resume
/// validation, and the macOS harness. All roots are relative to their
/// container; empty root = the container root itself.
enum MigrationPathMath {

    /// Canonical relative path key: rejects absolute paths, NUL and `..`,
    /// folds repeated `/` and drops `.` components and trailing slashes.
    static func normalizeRelativePath(_ raw: String, allowEmpty: Bool = false) -> String? {
        guard !raw.contains("\0"), !raw.hasPrefix("/") else { return nil }
        var parts: [String] = []
        for component in raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if component == ".." { return nil }
            if component == "." || component.isEmpty { continue }
            parts.append(component)
        }
        if parts.isEmpty { return allowEmpty ? "" : nil }
        return parts.joined(separator: "/")
    }

    /// Canonical container path string (/var -> /private/var, no trailing slash).
    static func canonicalContainerPath(_ raw: String) -> String {
        var path = (raw as NSString).standardizingPath
        if path == "/var" || path.hasPrefix("/var/") { path = "/private" + path }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    static func rootIdentity(_ path: String) -> (inode: UInt64, device: UInt64)? {
        var st = stat()
        let canonical = canonicalContainerPath(path)
        guard lstat(canonical, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return (UInt64(st.st_ino), UInt64(st.st_dev))
    }

    /// Maps a source-relative path onto the target mapping root (normalized).
    static func remap(_ relative: String, from sourceRoot: String, to targetRoot: String) -> String {
        let rel = normalizeRelativePath(relative, allowEmpty: true) ?? relative
        let src = normalizeRelativePath(sourceRoot, allowEmpty: true) ?? sourceRoot
        let dst = normalizeRelativePath(targetRoot, allowEmpty: true) ?? targetRoot
        guard !src.isEmpty else {
            if dst.isEmpty { return rel }
            return rel.isEmpty ? dst : dst + "/" + rel
        }
        guard rel == src || rel.hasPrefix(src + "/") else { return rel }
        let remainder = String(rel.dropFirst(src.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if dst.isEmpty { return remainder }
        return remainder.isEmpty ? dst : dst + "/" + remainder
    }

    /// Longest-prefix mapping selection so overlapping mappings resolve
    /// correctly. Returns nil when nothing matches.
    static func mapping(for relativePath: String, in mappings: [MigrationMapping]) -> MigrationMapping? {
        let normalized = normalizeRelativePath(relativePath, allowEmpty: true) ?? relativePath
        return mappings
            .filter {
                let root = normalizeRelativePath($0.sourceRelativePath, allowEmpty: true) ?? $0.sourceRelativePath
                return root.isEmpty || normalized == root || normalized.hasPrefix(root + "/")
            }
            .max { ($0.sourceRelativePath.count) < ($1.sourceRelativePath.count) }
    }

    /// Mapping-level and expanded-entry target collision checks.
    static func targetMappingCollisions(mappings: [MigrationMapping]) -> [String] {
        let entries = mappings.map { (relativePath: $0.targetRelativePath, isDirectory: true) }
        return targetEntryCollisions(entries)
    }

    static func targetEntryCollisions(_ entries: [(relativePath: String, isDirectory: Bool)]) -> [String] {
        var seen = Set<String>()
        var files = Set<String>()
        var allPaths = Set<String>()
        var conflicts = Set<String>()
        for entry in entries {
            guard let normalized = normalizeRelativePath(entry.relativePath) else {
                conflicts.insert(entry.relativePath)
                continue
            }
            if !seen.insert(normalized).inserted { conflicts.insert(normalized) }
            allPaths.insert(normalized)
            if !entry.isDirectory { files.insert(normalized) }
        }
        for path in allPaths {
            var parts = path.split(separator: "/").map(String.init)
            while parts.count > 1 {
                parts.removeLast()
                let ancestor = parts.joined(separator: "/")
                if files.contains(ancestor) { conflicts.insert(ancestor) }
            }
        }
        return conflicts.sorted()
    }

    /// Projects an absolute TARGET-side path back into the source tree's
    /// relative namespace (used by the replace sweep to decide what counts
    /// as "source has it"). `targetRoot` is the absolute mapped root on the
    /// target container; `entryPath` always sits under it (the sweep only
    /// walks that root). The projection strips the absolute root and prepends
    /// the source root — the target mapping path itself is irrelevant here.
    static func projectedSourcePath(entryPath: String, targetRoot: String,
                                    mapping: MigrationMapping) -> String {
        let under = String(entryPath.dropFirst(targetRoot.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if under.isEmpty {
            return mapping.sourceRelativePath
        }
        if mapping.sourceRelativePath.isEmpty {
            return under
        }
        return mapping.sourceRelativePath + "/" + under
    }
}

/// Error surface shared by the engine and its callers (resolver, task center).
enum EngineError: Error, Equatable {
    case containerUnavailable(String)
    case insufficientSpace(needed: Int64)
    case destinationChanged(String)
    case exchangeUnsupported(String)
    case cancelled
    case invalidRelativePath(String)
    case targetSymlinkRejected(String)
    case targetCollision([String])
    case runningApps([String])
    case immutableFiles([String])
    case tooManyEntries(Int)
    case containerChanged(String)
}

/// Process-running probe backed by FrontBoard's FBSSystemService
/// `pidForApplication:` (same mechanism WQManager uses). Returns `.unknown`
/// when FrontBoard does not expose a pid answer — never claims not-running.
enum MigrationAppRunGuard {
    enum RunState: Equatable {
        case running(Int32)
        case notRunning
        case unknown
    }

    nonisolated(unsafe) static var probeOverrideForTesting: ((String) -> RunState)?

    static func state(bundleID: String) -> RunState {
        if let probe = probeOverrideForTesting { return probe(bundleID) }
        #if canImport(ObjectiveC)
        guard let cls: AnyClass = NSClassFromString("FBSSystemService") else { return .unknown }
        let sharedSel = sel_registerName("sharedService")
        guard let meta = object_getClass(cls),
              class_respondsToSelector(meta, sharedSel) else { return .unknown }
        let sharedIMP = class_getMethodImplementation(meta, sharedSel)
        typealias SharedFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>
        let sharedFn = unsafeBitCast(sharedIMP, to: SharedFn.self)
        let service = sharedFn(cls, sharedSel).takeUnretainedValue()

        let pidSel = sel_registerName("pidForApplication:")
        guard let serviceClass = object_getClass(service),
              class_respondsToSelector(serviceClass, pidSel) else { return .unknown }
        let pidIMP = class_getMethodImplementation(serviceClass, pidSel)
        typealias PidFn = @convention(c) (AnyObject, Selector, NSString) -> Int32
        let pidFn = unsafeBitCast(pidIMP, to: PidFn.self)
        let pid = pidFn(service, pidSel, bundleID as NSString)
        return pid > 0 ? .running(pid) : .notRunning
        #else
        return .unknown
        #endif
    }

    static func runningBundleIDs(_ bundleIDs: [String]) -> [String] {
        bundleIDs.filter { if case .running = state(bundleID: $0) { return true } else { return false } }
    }

    static func logUnknownProbeOnce(bundleID: String) {
        if case .unknown = state(bundleID: bundleID) {
            log("migration: process-running state unknown for \(bundleID); UI quit-app confirmation still required")
        }
    }
}

/// WeChat recognition for picker convenience. Bundle-string heuristic only —
/// never a path assumption. Device-side executable-name matching can extend
/// this later; the policy stays pure so the harness can test it.
enum MigrationWeChatPolicy {
    static func isWeChatBundle(_ bundleID: String) -> Bool {
        let bundle = bundleID.lowercased()
        if bundle == "com.tencent.xin" { return true }
        // Multi-open clones typically carry wechat/weixin in their IDs.
        return bundle.contains("wechat") || bundle.contains("weixin")
    }
}
