// SPDX-License-Identifier: GPL-3.0-only
// Call recording disclosure tone silence/restore via chflags + VerifiedFileWriter + BackupCenter.

import Foundation
import Darwin

struct CFXToneFileStatus: Identifiable, Equatable {
    let id: String
    let targetName: String
    let assetName: String
    let expectedSilentSize: Int
    let optional: Bool
    let exists: Bool
    let isRegularNonSymlink: Bool
    let isImmutable: Bool
    let byteCount: Int
    let matchesSilentAsset: Bool
}

struct CFXToneSnapshot: Equatable {
    let files: [CFXToneFileStatus]
    let hasBackupRecords: Bool

    var isSilenced: Bool? {
        let present = files.filter { $0.exists }
        guard !present.isEmpty, present.allSatisfy({ $0.isRegularNonSymlink }) else { return nil }
        if present.allSatisfy({ $0.matchesSilentAsset }) { return true }
        if present.allSatisfy({ !$0.matchesSilentAsset }) { return false }
        return nil // partially modified state
    }

    var anyLocked: Bool {
        files.contains { $0.exists && $0.isImmutable }
    }
}

struct CFXToneOperationResult {
    let changedFiles: Int
    let warnings: [String]
}

struct CFXToneBackupIndex: Codable {
    var pathToIDs: [String: [UUID]] = [:]
    var pathWasImmutable: [String: Bool] = [:]
    var newlyCreatedPaths: [String] = []
}

enum CFXCallToneStoreError: LocalizedError {
    case directoryMissing
    case grantFailed
    case locked
    case missingAsset
    case targetNotRegular
    case requiredTargetMissing
    case noBackup
    case writeFailedDetail(String)

    var errorDescription: String? {
        switch self {
        case .directoryMissing: return "cfx.tone.directory_missing"
        case .grantFailed: return "cfx.tone.grant_failed"
        case .locked: return "cfx.tone.locked_error"
        case .missingAsset: return "cfx.tone.asset_missing"
        case .targetNotRegular: return "cfx.tone.not_regular"
        case .requiredTargetMissing: return "cfx.tone.required_missing"
        case .noBackup: return "cfx.wallet.no_backup"
        case .writeFailedDetail(let detail): return detail
        }
    }
}

enum CFXCallToneStore {
    private static let indexModule = "CallTone"

    static func loadSilentAsset(for spec: CFXToneFileSpec) -> Data? {
        guard CFXCallToneCore.isWhitelistedTargetName(spec.targetName) else { return nil }
        var data: Data?
        if let url = Bundle.main.url(forResource: spec.resourceName, withExtension: spec.resourceExtension) {
            data = try? Data(contentsOf: url)
        } else {
            // Fallback to flat bundle root lookup by filename (resources are registered flat).
            let flatURL = Bundle.main.bundleURL.appendingPathComponent("\(spec.resourceName).\(spec.resourceExtension)")
            data = try? Data(contentsOf: flatURL)
        }
        guard let data, CFXCallToneCore.isValidSilentData(data, for: spec) else { return nil }
        return data
    }

    private static func withToneGrant<T>(writable: Bool, _ body: () throws -> T) throws -> T {
        try CFXStoreSupport.withGrantFallback(
            directories: [CFXCallToneCore.directoryPath],
            writable: writable
        ) {
            var st = stat()
            guard lstat(CFXCallToneCore.directoryPath, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR else {
                throw CFXCallToneStoreError.directoryMissing
            }
            return try body()
        }
    }

    static func inspect() async throws -> CFXToneSnapshot {
        try await Task.detached(priority: .userInitiated) {
            do {
                return try withToneGrant(writable: false) {
                    var statuses: [CFXToneFileStatus] = []
                    for spec in CFXCallToneCore.specs {
                        guard CFXCallToneCore.isValidTargetPath(spec.targetPath) else { continue }
                        var st = stat()
                        let exists = lstat(spec.targetPath, &st) == 0
                        let isReg = exists && CFXCallToneCore.isRegularNonSymlinkMode(UInt32(st.st_mode))
                        let flags = exists ? UInt32(st.st_flags) : 0
                        let immutable = exists && CFXCallToneCore.hasImmutableFlag(flags)
                        var matchesSilent = false
                        var byteCount = 0
                        if isReg {
                            byteCount = Int(st.st_size)
                            if let current = try? Data(contentsOf: URL(fileURLWithPath: spec.targetPath)),
                               let silent = loadSilentAsset(for: spec) {
                                matchesSilent = current == silent
                            }
                        }
                        statuses.append(CFXToneFileStatus(
                            id: spec.targetName, targetName: spec.targetName,
                            assetName: "\(spec.resourceName).\(spec.resourceExtension)",
                            expectedSilentSize: spec.silentByteCount,
                            optional: spec.optional, exists: exists, isRegularNonSymlink: isReg,
                            isImmutable: immutable, byteCount: byteCount, matchesSilentAsset: matchesSilent
                        ))
                    }
                    let index = CFXStoreSupport.loadIndex(CFXToneBackupIndex.self, module: indexModule) ?? CFXToneBackupIndex()
                    return CFXToneSnapshot(files: statuses, hasBackupRecords: !index.pathToIDs.isEmpty)
                }
            } catch let error as CFXCallToneStoreError {
                throw error
            } catch {
                throw CFXCallToneStoreError.grantFailed
            }
        }.value
    }

    /// Only touches UF_IMMUTABLE (0x0002) on the 3 whitelisted, non-symlink regular files.
    /// chflags failures are returned as non-fatal warnings.
    static func setLocked(_ locked: Bool) async throws -> CFXToneOperationResult {
        try await Task.detached(priority: .userInitiated) {
            do {
                return try withToneGrant(writable: true) {
                    var changed = 0
                    var warnings: [String] = []
                    for spec in CFXCallToneCore.specs where CFXCallToneCore.isValidTargetPath(spec.targetPath) {
                        var st = stat()
                        guard lstat(spec.targetPath, &st) == 0 else { continue }
                        guard CFXCallToneCore.isRegularNonSymlinkMode(UInt32(st.st_mode)) else {
                            warnings.append("\(spec.targetName): not regular file")
                            continue
                        }
                        let currentFlags = UInt32(st.st_flags)
                        let nextFlags = locked
                            ? CFXCallToneCore.flagsBySettingImmutable(currentFlags)
                            : CFXCallToneCore.flagsByClearingImmutable(currentFlags)
                        guard nextFlags != currentFlags else { continue }
                        let rc = spec.targetPath.withCString { Darwin.chflags($0, nextFlags) }
                        if rc == 0 { changed += 1 }
                        else { warnings.append("\(spec.targetName): chflags errno \(errno)") }
                    }
                    return CFXToneOperationResult(changedFiles: changed, warnings: warnings)
                }
            } catch let error as CFXCallToneStoreError {
                throw error
            } catch {
                throw CFXCallToneStoreError.grantFailed
            }
        }.value
    }

    static func silence() async throws -> CFXToneOperationResult {
        // Verify bundled assets before touching system state.
        var assets: [String: Data] = [:]
        for spec in CFXCallToneCore.specs {
            guard let data = loadSilentAsset(for: spec) else { throw CFXCallToneStoreError.missingAsset }
            assets[spec.targetPath] = data
        }
        return try await Task.detached(priority: .userInitiated) {
            do {
                return try withToneGrant(writable: true) {
                    // Pre-check existence, non-symlink regular identity and lock flags before first write.
                    var presentTargets: [(CFXToneFileSpec, UInt32)] = []
                    for spec in CFXCallToneCore.specs where CFXCallToneCore.isValidTargetPath(spec.targetPath) {
                        var st = stat()
                        guard lstat(spec.targetPath, &st) == 0 else {
                            if !spec.optional { throw CFXCallToneStoreError.requiredTargetMissing }
                            continue
                        }
                        guard CFXCallToneCore.isRegularNonSymlinkMode(UInt32(st.st_mode)) else {
                            throw CFXCallToneStoreError.targetNotRegular
                        }
                        let flags = UInt32(st.st_flags)
                        if CFXCallToneCore.hasImmutableFlag(flags) {
                            throw CFXCallToneStoreError.locked
                        }
                        guard FileEditSafetyPolicy.blockedReason(for: spec.targetPath) == nil else {
                            throw CFXCallToneStoreError.targetNotRegular
                        }
                        presentTargets.append((spec, flags))
                    }
                    guard !presentTargets.isEmpty else { throw CFXCallToneStoreError.requiredTargetMissing }

                    var index = CFXStoreSupport.loadIndex(CFXToneBackupIndex.self, module: indexModule) ?? CFXToneBackupIndex()
                    var written = 0
                    var warnings: [String] = []
                    for (spec, flags) in presentTargets {
                        guard let data = assets[spec.targetPath] else { continue }
                        do {
                            let record = try VerifiedFileWriter.write(
                                data, to: URL(fileURLWithPath: spec.targetPath),
                                feature: .file,
                                reason: "CardFX silent call disclosure tone",
                                bundleID: nil,
                                atomicReplace: false
                            )
                            var ids = index.pathToIDs[spec.targetPath] ?? []
                            if let id = record?.id, !ids.contains(id) { ids.append(id) }
                            index.pathToIDs[spec.targetPath] = ids
                            index.pathWasImmutable[spec.targetPath] = CFXCallToneCore.hasImmutableFlag(flags)
                            written += 1
                            try? CFXStoreSupport.saveIndex(index, module: indexModule)
                        } catch {
                            warnings.append("\(spec.targetName): \(error.localizedDescription)")
                        }
                    }
                    guard written > 0 else {
                        throw CFXCallToneStoreError.writeFailedDetail(warnings.first ?? "write failed")
                    }
                    return CFXToneOperationResult(changedFiles: written, warnings: warnings)
                }
            } catch let error as CFXCallToneStoreError {
                throw error
            } catch {
                throw CFXCallToneStoreError.grantFailed
            }
        }.value
    }

    static func restore() async throws -> CFXToneOperationResult {
        try await Task.detached(priority: .userInitiated) {
            do {
                return try withToneGrant(writable: true) {
                    var index = CFXStoreSupport.loadIndex(CFXToneBackupIndex.self, module: indexModule) ?? CFXToneBackupIndex()
                    var ids: [UUID] = []
                    for spec in CFXCallToneCore.specs {
                        if let list = index.pathToIDs[spec.targetPath] { ids.append(contentsOf: list) }
                    }
                    if ids.isEmpty {
                        // Fallback: find original BackupCenter records for the 3 whitelisted paths.
                        let all = BackupCenter.shared.records(feature: nil)
                        let allowedPaths = Set(CFXCallToneCore.specs.map { $0.targetPath })
                        ids = all.filter { rec in
                            allowedPaths.contains(rec.targetPath) && (rec.reason.contains("CardFX") || rec.kind == .original)
                        }.map { $0.id }
                    }
                    guard !ids.isEmpty else { throw CFXCallToneStoreError.noBackup }

                    // Unlock UF_IMMUTABLE temporarily where set so BackupCenter.restore can write in place.
                    var relockAfter: [String] = []
                    var warnings: [String] = []
                    for spec in CFXCallToneCore.specs where CFXCallToneCore.isValidTargetPath(spec.targetPath) {
                        var st = stat()
                        guard lstat(spec.targetPath, &st) == 0,
                              CFXCallToneCore.isRegularNonSymlinkMode(UInt32(st.st_mode)) else { continue }
                        if CFXCallToneCore.hasImmutableFlag(UInt32(st.st_flags)) {
                            relockAfter.append(spec.targetPath)
                            let newFlags = CFXCallToneCore.flagsByClearingImmutable(UInt32(st.st_flags))
                            let rc = spec.targetPath.withCString { Darwin.chflags($0, newFlags) }
                            if rc != 0 { warnings.append("\(spec.targetName): unlock errno \(errno)") }
                        }
                    }

                    let restoreResult = CFXStoreSupport.restoreBackupIDs(ids)
                    warnings.append(contentsOf: restoreResult.failures)

                    // Re-lock only files that had UF_IMMUTABLE before restore. chflags EPERM is non-fatal.
                    for path in relockAfter where CFXCallToneCore.isValidTargetPath(path) {
                        var st = stat()
                        guard lstat(path, &st) == 0,
                              CFXCallToneCore.isRegularNonSymlinkMode(UInt32(st.st_mode)) else { continue }
                        let lockedFlags = CFXCallToneCore.flagsBySettingImmutable(UInt32(st.st_flags))
                        let rc = path.withCString { Darwin.chflags($0, lockedFlags) }
                        if rc != 0 {
                            warnings.append("\((path as NSString).lastPathComponent): relock errno \(errno)")
                        }
                    }

                    if restoreResult.failures.isEmpty {
                        for spec in CFXCallToneCore.specs {
                            index.pathToIDs.removeValue(forKey: spec.targetPath)
                        }
                    }
                    for path in index.newlyCreatedPaths {
                        _ = CFXStoreSupport.quarantine(path: path, module: indexModule)
                    }
                    index.newlyCreatedPaths = []
                    try? CFXStoreSupport.saveIndex(index, module: indexModule)
                    return CFXToneOperationResult(changedFiles: restoreResult.restored, warnings: warnings)
                }
            } catch let error as CFXCallToneStoreError {
                throw error
            } catch {
                throw CFXCallToneStoreError.grantFailed
            }
        }.value
    }
}
