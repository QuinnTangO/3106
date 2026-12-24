import Foundation
import UIKit
import Darwin

struct SBXLayoutFileSnapshot {
    let path: String
    let name: String
    let root: FXLayoutCore.Layout
}

enum SBXIconThemeStoreError: LocalizedError {
    case invalidInput
    case iconStateMissing
    case layoutMalformed
    case writeBlocked
    case webClipUnsafe
    case webClipNotManaged
    case recordNotFound
    case backupMissing

    var errorDescription: String? {
        switch self {
        case .invalidInput: return "sbx.error.iconInvalidInput"
        case .iconStateMissing: return "sbx.error.iconStateMissing"
        case .layoutMalformed: return "sbx.error.iconLayoutMalformed"
        case .writeBlocked: return "sbx.error.writeBlocked"
        case .webClipUnsafe: return "sbx.error.webClipUnsafe"
        case .webClipNotManaged: return "sbx.error.webClipNotManaged"
        case .recordNotFound: return "sbx.error.iconRecordNotFound"
        case .backupMissing: return "sbx.error.iconBackupMissing"
        }
    }
}

/// WebClip custom icon store using IconState.plist + WebClips/<id>.webclip, with VerifiedFileWriter
/// snapshots and App-sandbox index/quarantine (never deletes system directories in place).
final class SBXIconThemeStore {
    static let shared = SBXIconThemeStore()

    let webClipsDirectory = "/private/var/mobile/Library/WebClips"
    let springBoardDirectory = "/private/var/mobile/Library/SpringBoard"
    let iconStatePath = "/private/var/mobile/Library/SpringBoard/IconState.plist"
    let desiredIconStatePath = "/private/var/mobile/Library/SpringBoard/DesiredIconState.plist"

    private let fm = FileManager.default
    private init() {}

    // MARK: App-sandbox index and quarantine paths

    private var featureRootURL: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("3106/FeatureBackups/IconTheme", isDirectory: true)
    }

    private var indexURL: URL { featureRootURL.appendingPathComponent("themed-icons.json") }
    private var thumbnailsURL: URL { featureRootURL.appendingPathComponent("Thumbnails", isDirectory: true) }
    private var quarantineURL: URL { featureRootURL.appendingPathComponent("Quarantine", isDirectory: true) }

    func loadIndex() -> SBXIconThemeIndex {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode(SBXIconThemeIndex.self, from: data) else {
            return SBXIconThemeIndex()
        }
        return decoded
    }

    private func saveIndex(_ index: SBXIconThemeIndex) throws {
        try fm.createDirectory(at: featureRootURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(index)
        try data.write(to: indexURL, options: .atomic)
    }

    func record(forBundleID bundleID: String) -> SBXThemedIconRecord? {
        loadIndex().records.first(where: { $0.bundleID == bundleID })
    }

    func thumbnailData(for record: SBXThemedIconRecord) -> Data? {
        let url = thumbnailsURL.appendingPathComponent(record.webclipID + ".png")
        return try? Data(contentsOf: url)
    }

    // MARK: Path / file safety helpers

    private func isRegularNonSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private func existsOnDisk(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private func verifySystemFile(_ path: String) throws {
        guard isRegularNonSymlink(path) else { throw SBXIconThemeStoreError.layoutMalformed }
        guard FileEditSafetyPolicy.blockedReason(for: path) == nil else {
            throw SBXIconThemeStoreError.writeBlocked
        }
    }

    private func webClipDirPath(forWebClipID id: String) throws -> (dirName: String, fullPath: String) {
        guard let dirName = SBXWebClipCore.expectedWebClipDirectoryName(forWebClipID: id) else {
            throw SBXIconThemeStoreError.webClipUnsafe
        }
        return (dirName, webClipsDirectory + "/" + dirName)
    }

    private func moveWebClipDirToQuarantine(webclipID: String) throws -> Bool {
        let (_, fullPath) = try webClipDirPath(forWebClipID: webclipID)
        var st = stat()
        guard lstat(fullPath, &st) == 0 else { return false }
        // S_IFDIR check rejects symlinks and non-directories in one step.
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw SBXIconThemeStoreError.webClipUnsafe }
        let batchDir = quarantineURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: batchDir, withIntermediateDirectories: true)
        try fm.moveItem(atPath: fullPath, toPath: batchDir.path + "/" + (fullPath as NSString).lastPathComponent)
        return true
    }

    private func quarantineCreatedFile(_ path: String) throws {
        guard FileEditSafetyPolicy.blockedReason(for: path) == nil else {
            throw SBXIconThemeStoreError.writeBlocked
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw SBXIconThemeStoreError.webClipUnsafe }
        let batchDir = quarantineURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: batchDir, withIntermediateDirectories: true)
        try fm.moveItem(atPath: path, toPath: batchDir.path + "/" + (path as NSString).lastPathComponent)
    }

    // MARK: Layout load / edit / write

    private func loadLayouts() throws -> [SBXLayoutFileSnapshot] {
        var out: [SBXLayoutFileSnapshot] = []
        guard isRegularNonSymlink(iconStatePath) else { throw SBXIconThemeStoreError.iconStateMissing }
        try verifySystemFile(iconStatePath)
        let iconData = try Data(contentsOf: URL(fileURLWithPath: iconStatePath))
        guard let iconRoot = FXLayoutCore.layout(from: iconData),
              FXLayoutCore.structureProblem(iconRoot) == nil else {
            throw SBXIconThemeStoreError.layoutMalformed
        }
        out.append(SBXLayoutFileSnapshot(path: iconStatePath, name: "IconState.plist", root: iconRoot))

        // DesiredIconState.plist is ONLY touched when lstat says it already exists. Never create it.
        var st = stat()
        if lstat(desiredIconStatePath, &st) == 0 {
            try verifySystemFile(desiredIconStatePath)
            let data = try Data(contentsOf: URL(fileURLWithPath: desiredIconStatePath))
            guard let root = FXLayoutCore.layout(from: data),
                  FXLayoutCore.structureProblem(root) == nil else {
                throw SBXIconThemeStoreError.layoutMalformed
            }
            out.append(SBXLayoutFileSnapshot(path: desiredIconStatePath, name: "DesiredIconState.plist", root: root))
        }
        return out
    }

    private func serializeLayout(_ root: FXLayoutCore.Layout) throws -> Data {
        guard FXLayoutCore.structureProblem(root) == nil,
              let pages = root["iconLists"] as? [Any], !pages.isEmpty else {
            throw SBXIconThemeStoreError.layoutMalformed
        }
        let data = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        guard data.starts(with: Data("bplist00".utf8)),
              let reparsed = FXLayoutCore.layout(from: data),
              FXLayoutCore.structureProblem(reparsed) == nil else {
            throw SBXIconThemeStoreError.layoutMalformed
        }
        return data
    }

    private func writeLayout(_ root: FXLayoutCore.Layout, to path: String) throws -> BackupRecord? {
        guard FileEditSafetyPolicy.blockedReason(for: path) == nil else {
            throw SBXIconThemeStoreError.writeBlocked
        }
        let data = try serializeLayout(root)
        return try VerifiedFileWriter.write(
            data,
            to: URL(fileURLWithPath: path),
            feature: .file,
            reason: "SBX WebClip icon layout update",
            atomicReplace: false
        )
    }

    private func restoreBackup(idString: String, expectedPath: String) throws {
        guard let uuid = UUID(uuidString: idString) else { throw SBXIconThemeStoreError.backupMissing }
        let all = BackupCenter.shared.records(feature: nil)
        guard let record = all.first(where: { $0.id == uuid && $0.targetPath == expectedPath }) else {
            throw SBXIconThemeStoreError.backupMissing
        }
        try BackupCenter.shared.restore(record)
    }

    // MARK: Apply single icon

    @discardableResult
    func apply(bundleID: String, iconPNG: Data, title: String, hideOriginal: Bool) throws -> SBXThemedIconRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SBXWebClipCore.validBundleID(bundleID), !cleanTitle.isEmpty,
              cleanTitle.count <= 64, !cleanTitle.contains("\0"), !iconPNG.isEmpty else {
            throw SBXIconThemeStoreError.invalidInput
        }

        return try SandboxAccess.withGrant(directory: springBoardDirectory, writable: true) {
            try SandboxAccess.withGrant(directory: webClipsDirectory, writable: true) {
                var index = loadIndex()
                let previous = index.records.first(where: { $0.bundleID == bundleID })

                var webclipID = previous?.webclipID ?? SBXWebClipCore.generateWebClipID()
                if previous == nil {
                    // Never reuse a webclip directory that already exists on disk and is not ours.
                    var attempts = 0
                    while existsOnDisk(webClipsDirectory + "/" + webclipID + ".webclip"), attempts < 8 {
                        webclipID = SBXWebClipCore.generateWebClipID()
                        attempts += 1
                    }
                }

                let (dirName, clipDir) = try webClipDirPath(forWebClipID: webclipID)
                guard SBXWebClipCore.isExpectedWebClipDirectoryName(dirName, matchingWebClipID: webclipID) else {
                    throw SBXIconThemeStoreError.webClipUnsafe
                }

                let iconURL = URL(fileURLWithPath: clipDir + "/" + SBXWebClipCore.iconFileName)
                let infoURL = URL(fileURLWithPath: clipDir + "/" + SBXWebClipCore.infoPlistFileName)
                let iconExistedBefore = existsOnDisk(iconURL.path)
                let infoExistedBefore = existsOnDisk(infoURL.path)

                if existsOnDisk(clipDir) {
                    var st = stat()
                    guard lstat(clipDir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
                        throw SBXIconThemeStoreError.webClipUnsafe
                    }
                } else {
                    try fm.createDirectory(atPath: clipDir, withIntermediateDirectories: true)
                }

                let plistFields = SBXWebClipCore.infoPlist(bundleID: bundleID, title: String(cleanTitle.prefix(64)))
                guard SBXWebClipCore.infoPlistProblem(plistFields) == nil else {
                    throw SBXIconThemeStoreError.invalidInput
                }
                let infoData = try PropertyListSerialization.data(fromPropertyList: plistFields, format: .binary, options: 0)

                let layoutSnapshots = try loadLayouts()
                var newReplacedLayouts: [String] = []
                var writtenBackupRecords: [BackupRecord] = []
                var updatedLayoutBackupIDs = previous?.layoutBackupIDs ?? [:]
                var updatedGlobalBackupIDs = index.globalLayoutBackupIDs

                do {
                    let iconRecord = try VerifiedFileWriter.write(
                        iconPNG, to: iconURL, feature: .file,
                        reason: "SBX WebClip icon.png", atomicReplace: false
                    )
                    if let iconRecord { writtenBackupRecords.append(iconRecord) }

                    let infoRecord = try VerifiedFileWriter.write(
                        infoData, to: infoURL, feature: .file,
                        reason: "SBX WebClip Info.plist", atomicReplace: false
                    )
                    if let infoRecord { writtenBackupRecords.append(infoRecord) }

                    for snapshot in layoutSnapshots {
                        var edited = snapshot.root
                        let wasReplaced = previous?.replacedLayouts.contains(snapshot.name) ?? false
                        _ = FXLayoutCore.update(
                            &edited, bundle: bundleID, clip: webclipID,
                            wasReplaced: wasReplaced, hideOriginal: hideOriginal
                        )
                        if !FXLayoutCore.contains(bundleID, in: edited) {
                            newReplacedLayouts.append(snapshot.name)
                        }
                        let rec = try writeLayout(edited, to: snapshot.path)
                        if let rec {
                            writtenBackupRecords.append(rec)
                            if updatedLayoutBackupIDs[snapshot.path] == nil {
                                updatedLayoutBackupIDs[snapshot.path] = rec.id.uuidString
                            }
                            if updatedGlobalBackupIDs[snapshot.path] == nil {
                                updatedGlobalBackupIDs[snapshot.path] = rec.id.uuidString
                            }
                        }
                    }

                    let record = SBXThemedIconRecord(
                        id: previous?.id ?? UUID(),
                        bundleID: bundleID,
                        webclipID: webclipID,
                        title: String(cleanTitle.prefix(64)),
                        hideOriginal: hideOriginal,
                        createdAt: previous?.createdAt ?? Date(),
                        replacedLayouts: newReplacedLayouts,
                        layoutBackupIDs: updatedLayoutBackupIDs,
                        createdWebClip: true
                    )

                    try fm.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
                    try iconPNG.write(to: thumbnailsURL.appendingPathComponent(webclipID + ".png"), options: .atomic)

                    if let idx = index.records.firstIndex(where: { $0.bundleID == bundleID }) {
                        index.records[idx] = record
                    } else {
                        index.records.insert(record, at: 0)
                    }
                    index.globalLayoutBackupIDs = updatedGlobalBackupIDs
                    try saveIndex(index)
                    return record
                } catch {
                    // Roll back every file write performed in this apply while grants are active.
                    for rec in writtenBackupRecords.reversed() {
                        try? BackupCenter.shared.restore(rec)
                    }
                    if previous == nil {
                        _ = try? moveWebClipDirToQuarantine(webclipID: webclipID)
                    } else {
                        if !iconExistedBefore { try? quarantineCreatedFile(iconURL.path) }
                        if !infoExistedBefore { try? quarantineCreatedFile(infoURL.path) }
                    }
                    throw error
                }
            }
        }
    }

    /// Uses the original app icon from AppIconHelper as PNG (for batch operations without custom art).
    func defaultIconPNG(bundleID: String) -> Data? {
        let image = iconForBundleID(bundleID)
        return image.pngData()
    }

    // MARK: Restore

    private func cleanLayoutForRecord(_ layout: FXLayoutCore.Layout, record: SBXThemedIconRecord, name: String) -> FXLayoutCore.Layout {
        var copy = layout
        let wasReplaced = record.replacedLayouts.contains(name)
        _ = FXLayoutCore.update(
            &copy, bundle: record.bundleID, clip: record.webclipID,
            wasReplaced: wasReplaced, hideOriginal: nil
        )
        // Ensure no managed clip string survives even if layout already changed.
        if FXLayoutCore.contains(record.webclipID, in: copy) {
            copy = FXLayoutCore.mapStringSlots(in: copy) { $0 == record.webclipID ? nil : $0 }
        }
        return copy
    }

    func restore(recordID: UUID) throws {
        var index = loadIndex()
        guard let record = index.records.first(where: { $0.id == recordID }) else {
            throw SBXIconThemeStoreError.recordNotFound
        }

        try SandboxAccess.withGrant(directory: springBoardDirectory, writable: true) {
            try SandboxAccess.withGrant(directory: webClipsDirectory, writable: true) {
                let hasOtherRecords = index.records.contains { $0.id != recordID }

                if !hasOtherRecords {
                    // Last themed icon: restore original layout backup snapshot, then run FXLayoutCore
                    // cleanup to guarantee this clip is gone and structure is valid.
                    for (path, idString) in index.globalLayoutBackupIDs {
                        guard FileEditSafetyPolicy.blockedReason(for: path) == nil,
                              isRegularNonSymlink(path) else { continue }
                        try restoreBackup(idString: idString, expectedPath: path)
                    }
                    let snapshots = try loadLayouts()
                    for snapshot in snapshots {
                        let cleaned = cleanLayoutForRecord(snapshot.root, record: record, name: snapshot.name)
                        _ = try writeLayout(cleaned, to: snapshot.path)
                    }
                } else {
                    // Other themed icons still active: remove ONLY this app's clip via FXLayoutCore
                    // so other themed icons and user layout edits stay untouched.
                    let snapshots = try loadLayouts()
                    for snapshot in snapshots {
                        let cleaned = cleanLayoutForRecord(snapshot.root, record: record, name: snapshot.name)
                        _ = try writeLayout(cleaned, to: snapshot.path)
                    }
                }

                _ = try moveWebClipDirToQuarantine(webclipID: record.webclipID)
            }
        }

        index.records.removeAll { $0.id == recordID }
        if index.records.isEmpty { index.globalLayoutBackupIDs = [:] }
        try saveIndex(index)
        try? fm.removeItem(at: thumbnailsURL.appendingPathComponent(record.webclipID + ".png"))
    }

    func restoreAll() throws {
        let index = loadIndex()
        guard !index.records.isEmpty else { return }
        var remainingRecords = index.records

        try SandboxAccess.withGrant(directory: springBoardDirectory, writable: true) {
            try SandboxAccess.withGrant(directory: webClipsDirectory, writable: true) {
                // Restore earliest backup snapshots first, then run FXLayoutCore cleanup for all
                // managed clips and verify structure before saving via VerifiedFileWriter.
                for (path, idString) in index.globalLayoutBackupIDs {
                    guard FileEditSafetyPolicy.blockedReason(for: path) == nil,
                          isRegularNonSymlink(path) else { continue }
                    try? restoreBackup(idString: idString, expectedPath: path)
                }

                let snapshots = try loadLayouts()
                for snapshot in snapshots {
                    var cleaned = snapshot.root
                    for record in index.records {
                        cleaned = cleanLayoutForRecord(cleaned, record: record, name: snapshot.name)
                    }
                    _ = try writeLayout(cleaned, to: snapshot.path)
                }

                // Only clear records whose WebClip directory was safely moved to quarantine.
                remainingRecords = index.records.filter { record in
                    do {
                        _ = try moveWebClipDirToQuarantine(webclipID: record.webclipID)
                        return false
                    } catch {
                        return true
                    }
                }
            }
        }

        var newIndex = index
        newIndex.records = remainingRecords
        if newIndex.records.isEmpty {
            newIndex.globalLayoutBackupIDs = [:]
            for record in index.records {
                try? fm.removeItem(at: thumbnailsURL.appendingPathComponent(record.webclipID + ".png"))
            }
        }
        try saveIndex(newIndex)
    }
}
