import Foundation
@preconcurrency import AVFoundation
import Darwin

struct RMXRingtoneLibraryItem: Identifiable, Equatable {
    var id: String { fileName }
    let fileName: String
    let displayName: String
    let byteCount: Int64
    let durationMs: Int?
    let existsOnDisk: Bool
    let isManagedByRMX: Bool
}

struct RMXRingtoneLibrary {
    let items: [RMXRingtoneLibraryItem]
    let directoryReadable: Bool
}

struct RMXRingtoneInstallResult {
    let fileName: String
    let filePath: String
    let displayName: String
    let byteCount: Int64
    let plistUpdated: Bool
}

struct RMXRingtoneRemovalResult {
    let removedFileNames: [String]
    let plistUpdated: Bool
}

private struct RMXRingtoneIndexEntry: Codable {
    let fileName: String
    let displayName: String
    let installedAt: Date
    let byteCount: Int64
}

enum RMXRingtoneError: LocalizedError {
    case unsupportedFormat
    case fileTooLarge
    case invalidSource
    case exportSessionUnavailable
    case exportFailed(String?)
    case outputEmpty
    case safetyBlocked
    case toneNotManaged
    case quarantineMoveFailed

    var messageKey: String {
        switch self {
        case .unsupportedFormat: return "rmx.error.tone_format"
        case .fileTooLarge: return "rmx.error.tone_size"
        case .invalidSource: return "rmx.error.tone_source"
        case .exportSessionUnavailable: return "rmx.error.tone_export_session"
        case .exportFailed: return "rmx.error.tone_export"
        case .outputEmpty: return "rmx.error.tone_output_empty"
        case .safetyBlocked: return "rmx.error.tone_safety_block"
        case .toneNotManaged: return "rmx.error.tone_not_managed"
        case .quarantineMoveFailed: return "rmx.error.tone_move_failed"
        }
    }

    var detailText: String? {
        if case .exportFailed(let detail) = self { return detail }
        return nil
    }

    var errorDescription: String? { messageKey }
}

enum RMXRingtoneService {
    static let tonesDirectoryPath = "/private/var/mobile/Media/iTunes_Control/Ringtones"
    static let iTunesDirectoryPath = "/private/var/mobile/Media/iTunes_Control/iTunes"
    static let ringtonesPlistPath = "/private/var/mobile/Media/iTunes_Control/iTunes/Ringtones.plist"
    static let exportPreset = AVAssetExportPresetAppleM4A

    private static var baseDataDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport.appendingPathComponent("RMXRingtoneData", isDirectory: true)
    }

    private static var indexURL: URL {
        baseDataDirectory.appendingPathComponent("installed-tones.json")
    }

    private static var quarantineBaseDirectory: URL {
        baseDataDirectory.appendingPathComponent("Quarantine", isDirectory: true)
    }

    private static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
    }

    private static func loadIndex() -> [RMXRingtoneIndexEntry] {
        guard let data = try? Data(contentsOf: indexURL),
              let entries = try? JSONDecoder().decode([RMXRingtoneIndexEntry].self, from: data) else {
            return []
        }
        // Never trust tampered entries that try to escape the Ringtones directory.
        return entries.filter { isSafePlainM4RName($0.fileName) }
    }

    private static func saveIndex(_ entries: [RMXRingtoneIndexEntry]) throws {
        try ensureDirectory(baseDataDirectory)
        let data = try JSONEncoder().encode(entries)
        try data.write(to: indexURL, options: .atomic)
    }

    private static func isSafePlainM4RName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix(".") else { return false }
        guard name == (name as NSString).lastPathComponent else { return false }
        guard !name.contains("/"), !name.contains("\\"), name.count <= 100 else { return false }
        return name.lowercased().hasSuffix(".m4r")
    }

    /// Copies a security-scoped fileImporter URL into our sandbox immediately so
    /// later AVFoundation export never depends on external bookmark lifetime.
    static func stageImportedAudio(from externalURL: URL) throws -> URL {
        guard RMXRingtoneCore.isSupportedInput(fileName: externalURL.lastPathComponent) else {
            throw RMXRingtoneError.unsupportedFormat
        }
        let scoped = externalURL.startAccessingSecurityScopedResource()
        defer { if scoped { externalURL.stopAccessingSecurityScopedResource() } }

        let ext = (externalURL.pathExtension.lowercased().isEmpty ? "m4a" : externalURL.pathExtension.lowercased())
        guard RMXRingtoneCore.supportedInputExtensions.contains(ext) else {
            throw RMXRingtoneError.unsupportedFormat
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: externalURL.path)
        if let sizeNumber = attributes?[.size] as? NSNumber {
            guard RMXRingtoneCore.isWithinInputSizeLimit(sizeNumber.int64Value) else {
                throw RMXRingtoneError.fileTooLarge
            }
        }

        let stageDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RMXIncoming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let stagedURL = stageDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.copyItem(at: externalURL, to: stagedURL)
        } catch {
            try? FileManager.default.removeItem(at: stageDir)
            throw error
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: stagedURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard RMXRingtoneCore.isWithinInputSizeLimit(size) else {
            try? FileManager.default.removeItem(at: stageDir)
            throw RMXRingtoneError.fileTooLarge
        }
        return stagedURL
    }

    static func discardStagedSource(_ stagedURL: URL) {
        let folder = stagedURL.deletingLastPathComponent()
        if folder.lastPathComponent.hasPrefix("RMXIncoming-") {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func probeSourceDurationSeconds(at url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return 0 }
        return duration.seconds.isFinite && duration.seconds > 0 ? duration.seconds : 0
    }

    private static func exportM4A(from sourceURL: URL, start: Double, duration: Double) async throws -> (url: URL, durationSeconds: Double) {
        let asset = AVURLAsset(url: sourceURL)
        let tracks = (try? await asset.load(.tracks)) ?? []
        guard tracks.contains(where: { $0.mediaType == .audio }) else {
            throw RMXRingtoneError.invalidSource
        }
        let cmDuration = try? await asset.load(.duration)
        let totalSeconds = cmDuration?.seconds ?? 0
        guard totalSeconds.isFinite, totalSeconds > 0 else {
            throw RMXRingtoneError.invalidSource
        }

        let clamped = RMXRingtoneCore.clampTrimRange(start: start, duration: duration, maxDuration: RMXRingtoneCore.defaultMaxDuration)
        let maxStart = max(0, totalSeconds - min(1.0, totalSeconds))
        let effectiveStart = min(clamped.start, maxStart)
        let available = max(0.05, totalSeconds - effectiveStart)
        let effectiveDuration = min(clamped.end - clamped.start, available)

        let outURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RMXExport-\(UUID().uuidString).m4a")
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw RMXRingtoneError.exportSessionUnavailable
        }
        session.outputURL = outURL
        session.outputFileType = AVFileType.m4a
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: effectiveStart, preferredTimescale: 600),
            duration: CMTime(seconds: effectiveDuration, preferredTimescale: 600)
        )
        session.shouldOptimizeForNetworkUse = false

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.exportAsynchronously {
                if session.status == .completed {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: RMXRingtoneError.exportFailed(session.error?.localizedDescription))
                }
            }
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? FileManager.default.removeItem(at: outURL)
            throw RMXRingtoneError.outputEmpty
        }
        return (outURL, effectiveDuration)
    }

    static func installRingtone(
        sourceURL: URL,
        desiredName: String,
        start: Double,
        duration: Double
    ) async throws -> RMXRingtoneInstallResult {
        try Task.checkCancellation()
        guard RMXRingtoneCore.isSupportedInput(fileName: sourceURL.lastPathComponent) else {
            throw RMXRingtoneError.unsupportedFormat
        }

        let exported = try await exportM4A(from: sourceURL, start: start, duration: duration)
        defer { try? FileManager.default.removeItem(at: exported.url) }
        let audioData = try Data(contentsOf: exported.url)
        guard !audioData.isEmpty else { throw RMXRingtoneError.outputEmpty }

        let displayName = RMXRingtoneCore.sanitizeToneName(desiredName)
        let fm = FileManager.default

        let fileName: String = try SandboxAccess.withGrant(directory: Self.tonesDirectoryPath, writable: true) {
            try ensureDirectory(URL(fileURLWithPath: Self.tonesDirectoryPath, isDirectory: true))
            let dirNames = (try? fm.contentsOfDirectory(atPath: Self.tonesDirectoryPath)) ?? []
            let indexedNames = loadIndex().map { $0.fileName }
            let existing = Set(dirNames + indexedNames)
            let targetName = RMXRingtoneCore.uniqueToneFileName(desired: displayName, existing: existing)
            guard isSafePlainM4RName(targetName) else { throw RMXRingtoneError.safetyBlocked }
            let targetURL = URL(fileURLWithPath: Self.tonesDirectoryPath, isDirectory: true)
                .appendingPathComponent(targetName, isDirectory: false)
            guard targetURL.deletingLastPathComponent().standardizedFileURL.path == URL(fileURLWithPath: Self.tonesDirectoryPath, isDirectory: true).standardizedFileURL.path else {
                throw RMXRingtoneError.safetyBlocked
            }
            guard FileEditSafetyPolicy.blockedReason(for: targetURL.path) == nil else {
                throw RMXRingtoneError.safetyBlocked
            }

            // New target file: BackupRecord? == nil from VerifiedFileWriter is expected.
            _ = try VerifiedFileWriter.write(
                audioData,
                to: targetURL,
                feature: .file,
                reason: "3106 custom ringtone create",
                atomicReplace: false
            )
            _ = chmod(targetURL.path, 0o644)
            let writtenSize = (try? fm.attributesOfItem(atPath: targetURL.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard writtenSize == Int64(audioData.count) else {
                throw RMXRingtoneError.outputEmpty
            }
            return targetName
        }

        var plistUpdated = false
        do {
            try SandboxAccess.withGrant(directory: Self.iTunesDirectoryPath, writable: true) {
                try updateRingtonesPlist(fileName: fileName, displayName: displayName, durationSeconds: exported.durationSeconds)
            }
            plistUpdated = true
        } catch {
            plistUpdated = false
        }

        var index = loadIndex().filter { $0.fileName != fileName }
        index.append(RMXRingtoneIndexEntry(
            fileName: fileName,
            displayName: displayName,
            installedAt: Date(),
            byteCount: Int64(audioData.count)
        ))
        try? saveIndex(index)

        return RMXRingtoneInstallResult(
            fileName: fileName,
            filePath: URL(fileURLWithPath: Self.tonesDirectoryPath, isDirectory: true).appendingPathComponent(fileName).path,
            displayName: displayName,
            byteCount: Int64(audioData.count),
            plistUpdated: plistUpdated
        )
    }

    private static func updateRingtonesPlist(fileName: String, displayName: String, durationSeconds: Double) throws {
        guard FileEditSafetyPolicy.blockedReason(for: Self.ringtonesPlistPath) == nil else {
            throw RMXRingtoneError.safetyBlocked
        }
        let plistURL = URL(fileURLWithPath: Self.ringtonesPlistPath)
        var root: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: plistURL.path) {
            let existingData = try Data(contentsOf: plistURL)
            guard let parsed = (try? PropertyListSerialization.propertyList(from: existingData, options: [], format: nil)) as? [String: Any] else {
                throw RMXRingtoneError.safetyBlocked
            }
            root = parsed
        }
        var tonesMap = root["Ringtones"] as? [String: [String: Any]] ?? [:]

        let guidHex = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).uppercased()
        let randomPID = Int64(UInt64.random(in: 100_000_000_000_000_000...UInt64(Int64.max)))
        let durationMs = max(1, Int((durationSeconds * 1000.0).rounded()))

        tonesMap[fileName] = [
            "GUID": guidHex,
            "Name": displayName,
            "Total Time": durationMs,
            "PID": randomPID,
            "Protected Content": false
        ]
        root["Ringtones"] = tonesMap

        // Upstream writes binary plist format and keeps the root Ringtones dictionary.
        let outputData = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        _ = try VerifiedFileWriter.write(
            outputData,
            to: plistURL,
            feature: .file,
            reason: "3106 register custom ringtone",
            atomicReplace: false
        )
    }

    static func listInstalledTones() -> RMXRingtoneLibrary {
        let fm = FileManager.default
        let index = loadIndex()
        let indexByName = Dictionary(index.map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })

        var diskSizes: [String: Int64] = [:]
        var directoryReadable = false
        do {
            try SandboxAccess.withGrant(directory: Self.tonesDirectoryPath, writable: false) {
                let names = (try? fm.contentsOfDirectory(atPath: Self.tonesDirectoryPath)) ?? []
                directoryReadable = true
                for name in names where name.lowercased().hasSuffix(".m4r") && !name.hasPrefix(".") {
                    let full = (Self.tonesDirectoryPath as NSString).appendingPathComponent(name)
                    var st = stat()
                    guard lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                    diskSizes[name] = Int64(st.st_size)
                }
            }
        } catch {
            directoryReadable = false
        }

        var plistNames: [String: String] = [:]
        var plistDurations: [String: Int] = [:]
        let _ = try? SandboxAccess.withGrant(directory: Self.iTunesDirectoryPath, writable: false) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: Self.ringtonesPlistPath)),
                  let root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                  let map = root["Ringtones"] as? [String: [String: Any]] else { return }
            for (key, value) in map {
                if let name = value["Name"] as? String { plistNames[key] = name }
                if let ms = value["Total Time"] as? NSNumber { plistDurations[key] = ms.intValue }
            }
        }

        var allNames = Set(diskSizes.keys).union(indexByName.keys)
        // Also surface any .m4r filenames registered in Ringtones.plist if known via index/disk only;
        // never expose non-managed entries for deletion (gated by isManagedByRMX below).
        if directoryReadable {
            allNames.formUnion(plistNames.keys)
        }

        let items = allNames.map { name -> RMXRingtoneLibraryItem in
            let managed = indexByName[name] != nil
            let onDisk = diskSizes[name] != nil
            return RMXRingtoneLibraryItem(
                fileName: name,
                displayName: indexByName[name]?.displayName ?? plistNames[name] ?? name,
                byteCount: diskSizes[name] ?? indexByName[name]?.byteCount ?? 0,
                durationMs: plistDurations[name],
                existsOnDisk: directoryReadable ? onDisk : (indexByName[name] != nil),
                isManagedByRMX: managed
            )
        }
        .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

        return RMXRingtoneLibrary(items: items, directoryReadable: directoryReadable)
    }

    /// Removes only tones recorded in our own installed-tones.json. Each `.m4r`
    /// is moved to the App sandbox quarantine folder (never unlinked permanently
    /// first), then its key is removed from Ringtones.plist with a verified backup.
    static func removeManagedTones(_ requestedNames: [String]) throws -> RMXRingtoneRemovalResult {
        let index = loadIndex()
        let managedSet = Set(index.map { $0.fileName })
        let targets = Array(Set(requestedNames.filter { managedSet.contains($0) && isSafePlainM4RName($0) })).sorted()

        guard !targets.isEmpty else { throw RMXRingtoneError.toneNotManaged }

        let fm = FileManager.default
        let batchQuarantine = quarantineBaseDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try ensureDirectory(batchQuarantine)

        let moved: [String] = try SandboxAccess.withGrant(directory: Self.tonesDirectoryPath, writable: true) {
            var movedLocal: [String] = []
            for name in targets {
                let srcURL = URL(fileURLWithPath: Self.tonesDirectoryPath, isDirectory: true)
                    .appendingPathComponent(name, isDirectory: false)
                guard isSafePlainM4RName(srcURL.lastPathComponent) else { continue }

                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: srcURL.path, isDirectory: &isDir)
                guard exists, !isDir.boolValue else {
                    // Stale index entry whose file is already gone; still clean plist/index.
                    movedLocal.append(name)
                    continue
                }

                let dstURL = batchQuarantine.appendingPathComponent(name, isDirectory: false)
                do {
                    try fm.moveItem(at: srcURL, to: dstURL)
                } catch {
                    // Cross-device fallback: copy, verify byte count, then remove source.
                    do {
                        try fm.copyItem(at: srcURL, to: dstURL)
                        let srcSize = (try? fm.attributesOfItem(atPath: srcURL.path)[.size] as? NSNumber)?.int64Value ?? -1
                        let dstSize = (try? fm.attributesOfItem(atPath: dstURL.path)[.size] as? NSNumber)?.int64Value ?? -2
                        guard srcSize >= 0, srcSize == dstSize else {
                            try? fm.removeItem(at: dstURL)
                            throw RMXRingtoneError.quarantineMoveFailed
                        }
                        try fm.removeItem(at: srcURL)
                    } catch {
                        throw RMXRingtoneError.quarantineMoveFailed
                    }
                }
                movedLocal.append(name)
            }
            return movedLocal
        }

        let movedSet = Set(moved)
        let remaining = index.filter { !movedSet.contains($0.fileName) }
        try? saveIndex(remaining)

        var plistUpdated = false
        do {
            try SandboxAccess.withGrant(directory: Self.iTunesDirectoryPath, writable: true) {
                guard FileEditSafetyPolicy.blockedReason(for: Self.ringtonesPlistPath) == nil else {
                    throw RMXRingtoneError.safetyBlocked
                }
                let plistURL = URL(fileURLWithPath: Self.ringtonesPlistPath)
                guard fm.fileExists(atPath: plistURL.path) else {
                    plistUpdated = true
                    return
                }
                let data = try Data(contentsOf: plistURL)
                guard var root = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
                    throw RMXRingtoneError.safetyBlocked
                }
                var tonesMap = root["Ringtones"] as? [String: [String: Any]] ?? [:]
                for name in moved where isSafePlainM4RName(name) {
                    tonesMap.removeValue(forKey: name)
                }
                root["Ringtones"] = tonesMap
                let outData = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
                _ = try VerifiedFileWriter.write(
                    outData,
                    to: plistURL,
                    feature: .file,
                    reason: "3106 unregister custom ringtone",
                    atomicReplace: false
                )
            }
            plistUpdated = true
        } catch {
            plistUpdated = false
        }

        if moved.isEmpty {
            try? fm.removeItem(at: batchQuarantine)
        }
        return RMXRingtoneRemovalResult(removedFileNames: moved, plistUpdated: plistUpdated)
    }
}
