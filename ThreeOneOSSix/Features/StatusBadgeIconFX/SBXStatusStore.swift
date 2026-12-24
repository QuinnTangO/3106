import Foundation
import Darwin

struct SBXStatusBackupIndex: Codable {
    var version: Int = 1
    var appliedConfig: SBXStatusConfig? = nil
    var appliedUsesArchive: Bool = false
    var backupIDsByPath: [String: String] = [:]
    var createdPaths: [String] = []
    var updatedAt: Date = Date()
}

struct SBXStatusApplyOutcome {
    let usedArchive: Bool
    let wroteNewFile: Bool
    let hasHiddenIcons: Bool
}

struct SBXStatusRestoreOutcome {
    let restoredBackups: Int
    let quarantinedFiles: Int
    let needsFullReboot: Bool
}

enum SBXStatusStoreError: LocalizedError {
    case invalidConfig
    case nothingToApply
    case writeBlocked
    case fileNotRegular
    case preflightFailed
    case backupRecordMissing

    var errorDescription: String? {
        switch self {
        case .invalidConfig: return "sbx.error.statusInvalidConfig"
        case .nothingToApply: return "sbx.error.statusNothingToApply"
        case .writeBlocked: return "sbx.error.writeBlocked"
        case .fileNotRegular: return "sbx.error.statusFileNotRegular"
        case .preflightFailed: return "sbx.error.statusPreflight"
        case .backupRecordMissing: return "sbx.error.statusBackupMissing"
        }
    }
}

/// Device IO for SpringBoard `statusBarOverrides` (classic) and `StatusBarOverrides.archive` (iOS 27).
final class SBXStatusStore {
    static let shared = SBXStatusStore()

    let springBoardDirectory = "/private/var/mobile/Library/SpringBoard"
    let classicFileName = "statusBarOverrides"
    let archiveFileName = SBXStatusArchiveCore.relativeFileName

    var classicPath: String { springBoardDirectory + "/" + classicFileName }
    var archivePath: String { springBoardDirectory + "/" + archiveFileName }

    private let fm = FileManager.default

    private init() {}

    static var usesArchiveFormat: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        )
    }

    // MARK: App-sandbox index and draft storage

    private var featureRootURL: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("3106/FeatureBackups/StatusBar", isDirectory: true)
    }

    private var indexURL: URL { featureRootURL.appendingPathComponent("status-index.json") }
    private var draftURL: URL { featureRootURL.appendingPathComponent("draft.json") }
    private var presetsURL: URL { featureRootURL.appendingPathComponent("custom-presets.json") }
    private var quarantineURL: URL { featureRootURL.appendingPathComponent("Quarantine", isDirectory: true) }

    func loadIndex() -> SBXStatusBackupIndex? {
        guard let data = try? Data(contentsOf: indexURL) else { return nil }
        return try? JSONDecoder().decode(SBXStatusBackupIndex.self, from: data)
    }

    private func saveIndex(_ index: SBXStatusBackupIndex?) throws {
        try fm.createDirectory(at: featureRootURL, withIntermediateDirectories: true)
        if let index {
            let data = try JSONEncoder().encode(index)
            try data.write(to: indexURL, options: .atomic)
        } else {
            try? fm.removeItem(at: indexURL)
        }
    }

    func loadDraft() -> SBXStatusConfig? {
        guard let data = try? Data(contentsOf: draftURL) else { return nil }
        return try? JSONDecoder().decode(SBXStatusConfig.self, from: data)
    }

    func saveDraft(_ config: SBXStatusConfig) {
        try? fm.createDirectory(at: featureRootURL, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: draftURL, options: .atomic)
        }
    }

    func loadCustomPresets() -> [SBXStatusPreset] {
        guard let data = try? Data(contentsOf: presetsURL) else { return [] }
        return (try? JSONDecoder().decode([SBXStatusPreset].self, from: data)) ?? []
    }

    func saveCustomPreset(name: String, config: SBXStatusConfig) throws {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw SBXStatusStoreError.invalidConfig }
        var list = loadCustomPresets()
        let preset = SBXStatusPreset(name: String(cleanName.prefix(40)), config: SBXStatusCore.normalized(config))
        if let idx = list.firstIndex(where: { $0.id == preset.id }) {
            list[idx] = preset
        } else {
            list.insert(preset, at: 0)
        }
        try fm.createDirectory(at: featureRootURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: presetsURL, options: .atomic)
    }

    func deleteCustomPreset(id: String) {
        let filtered = loadCustomPresets().filter { $0.id != id }
        guard let data = try? JSONEncoder().encode(filtered) else { return }
        try? fm.createDirectory(at: featureRootURL, withIntermediateDirectories: true)
        try? data.write(to: presetsURL, options: .atomic)
    }

    func presetJSONData(_ preset: SBXStatusPreset) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(preset)
    }

    func importPresetJSON(_ data: Data) throws -> SBXStatusPreset {
        let preset = try JSONDecoder().decode(SBXStatusPreset.self, from: data)
        if let problem = SBXStatusCore.validationError(for: preset.config) {
            _ = problem
            throw SBXStatusStoreError.invalidConfig
        }
        return SBXStatusPreset(name: String(preset.name.prefix(40)), config: SBXStatusCore.normalized(preset.config))
    }

    // MARK: Device preflight and write

    private func verifyTargetBeforeWrite(_ path: String) throws -> Bool {
        if FileEditSafetyPolicy.blockedReason(for: path) != nil {
            throw SBXStatusStoreError.writeBlocked
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) != S_IFLNK, (st.st_mode & S_IFMT) == S_IFREG else {
            throw SBXStatusStoreError.fileNotRegular
        }
        return true
    }

    /// iOS 27 archive preflight: dlopen SystemStatus and verify NSClassFromString classes + initWithCoder:.
    private func preflightArchiveOnSystem() throws {
        let path = "/System/Library/PrivateFrameworks/SystemStatus.framework/SystemStatus"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            throw SBXStatusStoreError.preflightFailed
        }
        defer { dlclose(handle) }
        let selector = NSSelectorFromString("initWithCoder:")
        for className in SBXStatusArchiveCore.systemStatusClassNames {
            guard let cls = NSClassFromString(className), cls.instancesRespond(to: selector) else {
                throw SBXStatusStoreError.preflightFailed
            }
        }
    }

    func apply(config rawConfig: SBXStatusConfig) throws -> SBXStatusApplyOutcome {
        let config = SBXStatusCore.normalized(rawConfig)
        if SBXStatusCore.validationError(for: config) != nil {
            throw SBXStatusStoreError.invalidConfig
        }
        let useArchive = Self.usesArchiveFormat
        if useArchive && !config.hasAnyArchiveOverride {
            throw SBXStatusStoreError.nothingToApply
        }
        if !useArchive && !config.hasAnyClassicOverride {
            throw SBXStatusStoreError.nothingToApply
        }

        let payload: Data
        if useArchive {
            let archiveData = SBXStatusArchiveCore.data(from: config)
            guard SBXStatusArchiveCore.validateArchiveBytes(archiveData) == nil else {
                throw SBXStatusStoreError.preflightFailed
            }
            try preflightArchiveOnSystem()
            payload = archiveData
        } else {
            payload = SBXStatusCore.serialize(config)
        }

        var index = loadIndex() ?? SBXStatusBackupIndex()
        let targetPath = useArchive ? archivePath : classicPath
        var wroteNewFile = false

        try SandboxAccess.withGrant(directory: springBoardDirectory, writable: true) {
            let existed = try verifyTargetBeforeWrite(targetPath)
            let record = try VerifiedFileWriter.write(
                payload,
                to: URL(fileURLWithPath: targetPath),
                feature: .file,
                reason: useArchive ? "SBX status bar archive override" : "SBX status bar struct override",
                atomicReplace: false
            )

            if existed, !index.createdPaths.contains(targetPath) {
                var backupID = index.backupIDsByPath[targetPath]
                if backupID == nil {
                    let resolvedID = record?.id
                        ?? BackupCenter.shared.records(feature: nil).first(where: { $0.targetPath == targetPath })?.id
                    if let resolvedID { backupID = resolvedID.uuidString }
                }
                if let backupID { index.backupIDsByPath[targetPath] = backupID }
            } else if !existed, !index.createdPaths.contains(targetPath) {
                wroteNewFile = true
                index.createdPaths.append(targetPath)
            }

            index.appliedConfig = config
            index.appliedUsesArchive = useArchive
            index.updatedAt = Date()
            try saveIndex(index)
            saveDraft(config)
        }

        return SBXStatusApplyOutcome(
            usedArchive: useArchive,
            wroteNewFile: wroteNewFile,
            hasHiddenIcons: config.hasHiddenIcons
        )
    }

    private func moveToQuarantine(_ path: String) throws {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw SBXStatusStoreError.fileNotRegular }
        let batchDir = quarantineURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: batchDir, withIntermediateDirectories: true)
        let dest = batchDir.appendingPathComponent((path as NSString).lastPathComponent)
        try fm.moveItem(at: URL(fileURLWithPath: path), to: dest)
    }

    func restore() throws -> SBXStatusRestoreOutcome {
        guard let index = loadIndex() else {
            throw SBXStatusStoreError.backupRecordMissing
        }
        var restoredCount = 0
        var quarantinedCount = 0
        let useArchive = index.appliedUsesArchive || Self.usesArchiveFormat
        let records = BackupCenter.shared.records(feature: nil)
        let allowedCreatedPaths: Set<String> = [classicPath, archivePath]

        try SandboxAccess.withGrant(directory: springBoardDirectory, writable: true) {
            // 1. Restore files that existed before our first write via BackupCenter.
            for (path, idString) in index.backupIDsByPath.sorted(by: { $0.key < $1.key }) {
                if FileEditSafetyPolicy.blockedReason(for: path) != nil { continue }
                guard let uuid = UUID(uuidString: idString),
                      let backupRecord = records.first(where: { $0.id == uuid && $0.targetPath == path }) else {
                    throw SBXStatusStoreError.backupRecordMissing
                }
                if FileManager.default.fileExists(atPath: path) {
                    try BackupCenter.shared.restore(backupRecord)
                    restoredCount += 1
                }
            }

            // 2. Move files that originally did not exist into App sandbox quarantine (never delete).
            for path in index.createdPaths where allowedCreatedPaths.contains(path) {
                try moveToQuarantine(path)
                quarantinedCount += 1
            }

            // 3. Only clear our tracking index after both steps succeed.
            try saveIndex(nil)
        }

        saveDraft(SBXStatusConfig())
        return SBXStatusRestoreOutcome(
            restoredBackups: restoredCount,
            quarantinedFiles: quarantinedCount,
            needsFullReboot: useArchive
        )
    }
}
