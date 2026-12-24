import Darwin
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct KLXCacheTarget: Equatable, Identifiable, Sendable {
    let path: String
    let directory: String
    let fileName: String
    let group: String
    let digit: Int
    let width: Int
    let height: Int
    let byteCount: Int
    let device: UInt64
    let inode: UInt64

    var id: String { path }
    var groupKey: String { directory + "/" + group }
}

struct KLXCacheInspection: Sendable {
    var directories: [String]
    var targets: [KLXCacheTarget]
    var completeGroupCount: Int
    var incompleteGroupCount: Int
    var issues: [String]
    var skippedCount: Int
    var hasApplyBackup: Bool
    var lastAppliedAt: Date?
    var lastBackupCount: Int
    var verificationChecked: Bool
    var verifiedCount: Int
    var verifiedTotal: Int
}

struct KLXImportedTheme: Sendable {
    let sourceName: String
    let digits: [Int: Data]
    let wasSingleImage: Bool
}

struct KLXApplySummary: Sendable {
    let writtenCount: Int
    let verifiedCount: Int
    let recordIDs: [UUID]
    let totalBytes: Int
}

struct KLXRestoreSummary: Sendable {
    let restoredCount: Int
    let failedCount: Int
    let quarantinedCount: Int
}

enum KLXLockKeypadService {
    private struct RenderChange {
        let target: KLXCacheTarget
        let data: Data
        let width: Int
        let height: Int
    }

    private struct DirectoryScan {
        let exists: Bool
        let isDirectory: Bool
        let targets: [KLXCacheTarget]
        let issues: [String]
        let skipped: Int
        let verifiedCount: Int
        let verifiedTotal: Int
    }

    private static func supportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("3106/FeatureBackups/keypad-lock", isDirectory: true)
    }

    private static func manifestURL() -> URL {
        supportDirectory().appendingPathComponent("last_apply.json", isDirectory: false)
    }

    private static func quarantineRootURL() -> URL {
        supportDirectory().appendingPathComponent("quarantine", isDirectory: true)
    }

    static func loadManifest() -> KLXLockKeypadApplyManifest? {
        guard let data = try? Data(contentsOf: manifestURL()) else { return nil }
        return try? JSONDecoder().decode(KLXLockKeypadApplyManifest.self, from: data)
    }

    private static func saveManifest(_ manifest: KLXLockKeypadApplyManifest) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: supportDirectory(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL(), options: .atomic)
    }

    // MARK: - Import (ZIP / .passthm via SecureZIPArchive, or single PNG)

    static func loadImport(from url: URL) throws -> KLXImportedTheme {
        let ext = url.pathExtension.lowercased()
        guard ["zip", "passthm", "png"].contains(ext) else {
            throw KLXLockKeypadError.unsupportedFormat
        }
        guard url.isFileURL else { throw KLXLockKeypadError.unsupportedFormat }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw KLXLockKeypadError.invalidPackage
        }
        let fileSize = Int64(info.st_size)

        if ext == "png" {
            guard fileSize > 0, fileSize <= KLXCore.maximumEntryBytes else {
                throw KLXLockKeypadError.imageInvalid
            }
            let raw = try readFileData(url, maxBytes: KLXCore.maximumEntryBytes)
            let normalized = try normalizedInputPNG(from: raw, requirePNGHeader: true)
            var digits: [Int: Data] = [:]
            for digit in 0...9 { digits[digit] = normalized }
            return KLXImportedTheme(sourceName: url.lastPathComponent, digits: digits, wasSingleImage: true)
        }

        guard KLXCore.isArchiveInputSizeAllowed(fileSize) else {
            throw KLXLockKeypadError.archiveSize
        }

        let fm = FileManager.default
        let destination = fm.temporaryDirectory
            .appendingPathComponent("KLXImport-\(UUID().uuidString)", isDirectory: true)
        guard !fm.fileExists(atPath: destination.path) else {
            throw KLXLockKeypadError.invalidPackage
        }
        defer { try? fm.removeItem(at: destination) }

        let limits = SecureZIPArchive.Limits(
            maximumArchiveBytes: 16 * 1_048_576,
            maximumExpandedBytes: 24 * 1_048_576,
            maximumEntryBytes: 4 * 1_048_576,
            maximumEntryCount: 256
        )
        do {
            _ = try SecureZIPArchive.extract(
                archiveURL: url,
                destinationURL: destination,
                fileManager: fm,
                token: nil,
                limits: limits
            )
        } catch {
            throw KLXLockKeypadError.budgetExceeded
        }

        guard let enumerator = fm.enumerator(
            at: destination,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            throw KLXLockKeypadError.invalidPackage
        }

        var allFileSizes: [Int64] = []
        var candidatePaths: [String] = []
        let rootPath = destination.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                throw KLXLockKeypadError.invalidPackage
            }
            guard values?.isRegularFile == true else { continue }
            var st = stat()
            guard lstat(fileURL.path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_size > 0,
                  st.st_size <= KLXCore.maximumEntryBytes else {
                throw KLXLockKeypadError.budgetExceeded
            }
            let size = Int64(st.st_size)
            allFileSizes.append(size)
            guard KLXCore.fitsArchiveBudget(inputBytes: fileSize, entryByteCounts: allFileSizes) else {
                throw KLXLockKeypadError.budgetExceeded
            }
            let stdPath = fileURL.standardizedFileURL.path
            guard stdPath.hasPrefix(rootPath + "/") else { continue }
            let relative = String(stdPath.dropFirst(rootPath.count + 1))
            if KLXCore.isWhitelistedArchivePath(relative) {
                guard KLXCore.entryAllowed(
                    path: relative,
                    uncompressedBytes: size,
                    isDirectory: false,
                    isSymbolicLink: false,
                    remainingExpandedBytes: KLXCore.maximumExpandedBytes
                ) else {
                    throw KLXLockKeypadError.budgetExceeded
                }
                candidatePaths.append(relative)
            }
        }

        let mapping = try KLXCore.resolveDigitMapping(filenames: candidatePaths)
        var digits: [Int: Data] = [:]
        var normalizedTotal = 0
        for digit in 0...9 {
            guard let relative = mapping[digit] else {
                throw KLXLockKeypadError.missingDigits([digit])
            }
            let fileURL = destination.appendingPathComponent(relative, isDirectory: false)
            let raw = try readFileData(fileURL, maxBytes: KLXCore.maximumEntryBytes)
            let normalized = try normalizedInputPNG(from: raw, requirePNGHeader: false)
            normalizedTotal += normalized.count
            guard normalizedTotal <= Int(KLXCore.maximumExpandedBytes) else {
                throw KLXLockKeypadError.budgetExceeded
            }
            digits[digit] = normalized
        }
        return KLXImportedTheme(sourceName: url.lastPathComponent, digits: digits, wasSingleImage: false)
    }

    private static func readFileData(_ url: URL, maxBytes: Int64) throws -> Data {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard Int64(data.count) <= maxBytes else { throw KLXLockKeypadError.budgetExceeded }
        return data
    }

    private static func cgImage(from data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) >= 1,
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              cgImage.width >= 1, cgImage.height >= 1,
              cgImage.width <= KLXCore.maximumImageDimension,
              cgImage.height <= KLXCore.maximumImageDimension else {
            throw KLXLockKeypadError.imageInvalid
        }
        return cgImage
    }

    private static func pixelRendererFormat() -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return format
    }

    private static func normalizedInputPNG(from data: Data, requirePNGHeader: Bool) throws -> Data {
        if requirePNGHeader, !KLXCore.hasPNGHeader(data) {
            throw KLXLockKeypadError.imageInvalid
        }
        let cgImage = try cgImage(from: data)
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let renderer = UIGraphicsImageRenderer(size: size, format: pixelRendererFormat())
        let image = UIImage(cgImage: cgImage)
        let png = renderer.pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard KLXCore.hasPNGHeader(png), png.count <= Int(KLXCore.maximumEntryBytes) else {
            throw KLXLockKeypadError.imageInvalid
        }
        return png
    }

    private static func renderTargetPNG(
        sourceData: Data,
        targetWidth: Int,
        targetHeight: Int
    ) throws -> (data: Data, width: Int, height: Int) {
        let cgImage = try cgImage(from: sourceData)
        let image = UIImage(cgImage: cgImage)
        var factor: CGFloat = 1
        for attempt in 0..<8 {
            let width = max(8, Int((CGFloat(targetWidth) * factor).rounded()))
            let height = max(8, Int((CGFloat(targetHeight) * factor).rounded()))
            let size = CGSize(width: width, height: height)
            let renderer = UIGraphicsImageRenderer(size: size, format: pixelRendererFormat())
            let sourceAspect = CGFloat(cgImage.width) / CGFloat(cgImage.height)
            let canvasAspect = CGFloat(width) / CGFloat(height)
            var drawWidth: CGFloat
            var drawHeight: CGFloat
            if sourceAspect > canvasAspect {
                drawWidth = CGFloat(width)
                drawHeight = CGFloat(width) / sourceAspect
            } else {
                drawHeight = CGFloat(height)
                drawWidth = CGFloat(height) * sourceAspect
            }
            drawWidth = max(1, min(CGFloat(width), drawWidth))
            drawHeight = max(1, min(CGFloat(height), drawHeight))
            let rect = CGRect(
                x: (CGFloat(width) - drawWidth) / 2,
                y: (CGFloat(height) - drawHeight) / 2,
                width: drawWidth,
                height: drawHeight
            )
            let data = renderer.pngData { context in
                context.cgContext.clear(CGRect(origin: .zero, size: size))
                image.draw(in: rect)
            }
            if data.count <= KLXCore.maximumTargetFileBytes || attempt == 7 {
                guard data.count <= KLXCore.maximumTargetFileBytes,
                      let measured = KLXCore.pngDimensions(data) else {
                    throw KLXLockKeypadError.imageInvalid
                }
                return (data, measured.width, measured.height)
            }
            factor *= 0.85
        }
        throw KLXLockKeypadError.imageInvalid
    }

    // MARK: - Inspection & verification

    static func inspect(verifyReadback: Bool = false) -> KLXCacheInspection {
        var directories: [String] = []
        var allTargets: [KLXCacheTarget] = []
        var allIssues: [String] = []
        var skipped = 0
        var verifiedCount = 0
        var verifiedTotal = 0

        for directory in KLXCore.cacheDirectories {
            let scan: DirectoryScan? = try? SandboxAccess.withGrant(directory: directory, writable: false) {
                scanDirectory(directory, verifyReadback: verifyReadback)
            }
            guard let scan, scan.exists, scan.isDirectory else { continue }
            directories.append(directory)
            allTargets.append(contentsOf: scan.targets)
            allIssues.append(contentsOf: scan.issues)
            skipped += scan.skipped
            verifiedCount += scan.verifiedCount
            verifiedTotal += scan.verifiedTotal
        }

        allTargets.sort { $0.path < $1.path }
        if allTargets.count > KLXCore.maximumTargetCount {
            allTargets = Array(allTargets.prefix(KLXCore.maximumTargetCount))
            allIssues.append("target-count-limit")
        }

        var groupDigits: [String: Set<Int>] = [:]
        for target in allTargets {
            groupDigits[target.groupKey, default: []].insert(target.digit)
        }
        let incompleteKeys = KLXCore.groupKeysWithIncompleteDigits(groupDigits)
        let manifest = loadManifest()

        return KLXCacheInspection(
            directories: directories,
            targets: allTargets,
            completeGroupCount: groupDigits.count - incompleteKeys.count,
            incompleteGroupCount: incompleteKeys.count,
            issues: allIssues,
            skippedCount: skipped,
            hasApplyBackup: (manifest?.recordIDs.isEmpty == false) || (manifest?.createdPaths.isEmpty == false),
            lastAppliedAt: manifest?.appliedAt,
            lastBackupCount: manifest?.recordIDs.count ?? 0,
            verificationChecked: verifyReadback,
            verifiedCount: verifiedCount,
            verifiedTotal: verifiedTotal
        )
    }

    private static func scanDirectory(_ directory: String, verifyReadback: Bool) -> DirectoryScan {
        var dirStat = stat()
        guard lstat(directory, &dirStat) == 0 else {
            return DirectoryScan(exists: false, isDirectory: false, targets: [], issues: [], skipped: 0, verifiedCount: 0, verifiedTotal: 0)
        }
        let dirType = dirStat.st_mode & S_IFMT
        guard dirType == S_IFDIR else {
            return DirectoryScan(exists: true, isDirectory: false, targets: [], issues: [directory], skipped: 0, verifiedCount: 0, verifiedTotal: 0)
        }

        let fm = FileManager.default
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: directory).sorted()
        } catch {
            return DirectoryScan(exists: true, isDirectory: true, targets: [], issues: [directory], skipped: 0, verifiedCount: 0, verifiedTotal: 0)
        }
        guard names.count <= KLXCore.maximumEntriesPerDirectory else {
            return DirectoryScan(exists: true, isDirectory: true, targets: [], issues: ["entry-limit"], skipped: 0, verifiedCount: 0, verifiedTotal: 0)
        }

        var targets: [KLXCacheTarget] = []
        var issues: [String] = []
        var skipped = 0
        var verifiedCount = 0
        var verifiedTotal = 0

        for name in names {
            guard let info = KLXCore.targetKeyInfo(forCacheFilename: name) else { continue }
            let path = directory + "/" + name
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            let nodeKind = nodeKind(from: st.st_mode)
            guard KLXCore.isSafeCacheTarget(fileName: name, directory: directory, nodeKind: nodeKind) else {
                issues.append(path)
                skipped += 1
                continue
            }
            let size = Int(st.st_size)
            guard let data = try? readFileData(
                URL(fileURLWithPath: path, isDirectory: false),
                maxBytes: Int64(KLXCore.maximumTargetFileBytes)
            ), let dimensions = KLXCore.pngDimensions(data),
            KLXCore.isTargetPNGSizeAllowed(byteCount: data.count, width: dimensions.width, height: dimensions.height),
            size == data.count else {
                issues.append(path)
                skipped += 1
                continue
            }
            targets.append(KLXCacheTarget(
                path: path,
                directory: directory,
                fileName: name,
                group: info.group,
                digit: info.digit,
                width: dimensions.width,
                height: dimensions.height,
                byteCount: data.count,
                device: UInt64(st.st_dev),
                inode: UInt64(st.st_ino)
            ))
            if verifyReadback {
                verifiedTotal += 1
                if KLXCore.verifyReadbackData(
                    data,
                    expectedWidth: dimensions.width,
                    expectedHeight: dimensions.height
                ) {
                    verifiedCount += 1
                }
            }
        }

        return DirectoryScan(
            exists: true,
            isDirectory: true,
            targets: targets,
            issues: issues,
            skipped: skipped,
            verifiedCount: verifiedCount,
            verifiedTotal: verifiedTotal
        )
    }

    private static func nodeKind(from mode: mode_t) -> KLXFileNodeKind {
        switch mode & S_IFMT {
        case S_IFREG: return .regularFile
        case S_IFDIR: return .directory
        case S_IFLNK: return .symbolicLink
        default: return .other
        }
    }

    // MARK: - Apply

    static func apply(digits: [Int: Data]) throws -> KLXApplySummary {
        let missing = KLXCore.missingDigits(in: Set(digits.keys))
        guard missing.isEmpty else { throw KLXLockKeypadError.missingDigits(missing) }
        let inputTotal = digits.values.reduce(0) { $0 + $1.count }
        guard inputTotal > 0, inputTotal <= Int(KLXCore.maximumArchiveBytes) else {
            throw KLXLockKeypadError.archiveSize
        }

        let scan = inspect(verifyReadback: false)
        guard !scan.targets.isEmpty else { throw KLXLockKeypadError.noTargets }
        guard scan.completeGroupCount > 0, scan.issues.isEmpty else {
            throw KLXLockKeypadError.incompleteCache
        }

        var changes: [RenderChange] = []
        var totalOutput = 0
        for target in scan.targets {
            guard let source = digits[target.digit] else {
                throw KLXLockKeypadError.missingDigits([target.digit])
            }
            let rendered = try renderTargetPNG(sourceData: source, targetWidth: target.width, targetHeight: target.height)
            totalOutput += rendered.data.count
            guard totalOutput <= KLXCore.maximumTotalOutputBytes else {
                throw KLXLockKeypadError.outputBudget
            }
            changes.append(RenderChange(
                target: target,
                data: rendered.data,
                width: rendered.width,
                height: rendered.height
            ))
        }

        for change in changes {
            let targetPath = change.target.path
            let canonical = FileEditSafetyPolicy.canonicalizedPath(targetPath)
            guard FileEditSafetyPolicy.blockedReason(for: targetPath) == nil,
                  FileEditSafetyPolicy.blockedReason(for: canonical) == nil else {
                throw KLXLockKeypadError.writeBlocked
            }
        }

        let grouped = Dictionary(grouping: changes) { $0.target.directory }
        var recordIDs: [UUID] = []
        var targetPaths: [String] = []
        let appliedAt = Date()
        var verifiedCount = 0

        do {
            for directory in grouped.keys.sorted() {
                guard let dirChanges = grouped[directory] else { continue }
                try SandboxAccess.withGrant(directory: directory, writable: true) {
                    for change in dirChanges {
                        let targetPath = change.target.path
                        let targetURL = URL(fileURLWithPath: targetPath, isDirectory: false)
                        var st = stat()
                        guard lstat(targetPath, &st) == 0,
                              nodeKind(from: st.st_mode) == .regularFile,
                              UInt64(st.st_dev) == change.target.device,
                              UInt64(st.st_ino) == change.target.inode else {
                            throw KLXLockKeypadError.writeBlocked
                        }
                        guard let record = try VerifiedFileWriter.write(
                            change.data,
                            to: targetURL,
                            feature: .keypad,
                            reason: "3106 lock-screen passcode keypad theme",
                            atomicReplace: false
                        ) else {
                            throw KLXLockKeypadError.verificationFailed
                        }
                        recordIDs.append(record.id)
                        targetPaths.append(targetPath)
                        // Persist after every file so an interrupted batch is
                        // always recoverable through the on-disk manifest.
                        try saveManifest(KLXLockKeypadApplyManifest(
                            appliedAt: appliedAt,
                            recordIDs: recordIDs,
                            targetPaths: targetPaths,
                            createdPaths: []
                        ))

                        let readBack = try readFileData(targetURL, maxBytes: Int64(KLXCore.maximumTargetFileBytes))
                        guard KLXCore.verifyReadbackData(
                            readBack,
                            expectedWidth: change.width,
                            expectedHeight: change.height
                        ) else {
                            throw KLXLockKeypadError.verificationFailed
                        }
                        verifiedCount += 1
                    }
                }
            }
        } catch {
            let rollbackIDs = Set(recordIDs)
            let rollback = restoreBackupRecords(ids: rollbackIDs, allowedPaths: Set(targetPaths))
            if rollback.failed == 0 {
                try? FileManager.default.removeItem(at: manifestURL())
            }
            throw error
        }

        return KLXApplySummary(
            writtenCount: recordIDs.count,
            verifiedCount: verifiedCount,
            recordIDs: recordIDs,
            totalBytes: totalOutput
        )
    }

    // MARK: - Restore (BackupCenter records + quarantine for newly created files)

    static func restore() throws -> KLXRestoreSummary {
        guard let manifest = loadManifest(),
              !manifest.recordIDs.isEmpty || !manifest.createdPaths.isEmpty else {
            throw KLXLockKeypadError.noBackup
        }

        let idSet = Set(manifest.recordIDs)
        let pathSet = Set(manifest.targetPaths)
        let allKeypadRecords = BackupCenter.shared.records(feature: .keypad)
        let matchedRecords = allKeypadRecords.filter { record in
            guard idSet.contains(record.id), pathSet.contains(record.targetPath) else { return false }
            let parent = (record.targetPath as NSString).deletingLastPathComponent
            return KLXCore.isCacheDirectoryPath(parent)
        }
        let matchedIDs = Set(matchedRecords.map(\.id))
        let missingRecordCount = manifest.recordIDs.filter { !matchedIDs.contains($0) }.count
        let foundOutcome = restoreBackupRecords(
            ids: Set(matchedRecords.map(\.id)),
            allowedPaths: pathSet,
            preloadedRecords: matchedRecords
        )

        var failed = foundOutcome.failed + missingRecordCount
        var quarantined = 0
        var remainingCreated: [String] = []
        let fm = FileManager.default
        let batchQuarantineDir = quarantineRootURL().appendingPathComponent(UUID().uuidString, isDirectory: true)

        for createdPath in manifest.createdPaths {
            let parent = (createdPath as NSString).deletingLastPathComponent
            let leaf = (createdPath as NSString).lastPathComponent
            guard KLXCore.isCacheDirectoryPath(parent), !leaf.isEmpty, leaf != ".", leaf != ".." else {
                continue
            }
            do {
                try SandboxAccess.withGrant(directory: parent, writable: true) {
                    var st = stat()
                    guard lstat(createdPath, &st) == 0 else { return }
                    guard nodeKind(from: st.st_mode) == .regularFile else {
                        throw KLXLockKeypadError.writeBlocked
                    }
                    try fm.createDirectory(at: batchQuarantineDir, withIntermediateDirectories: true)
                    let destination = batchQuarantineDir.appendingPathComponent(leaf, isDirectory: false)
                    try fm.moveItem(at: URL(fileURLWithPath: createdPath), to: destination)
                    quarantined += 1
                }
            } catch {
                remainingCreated.append(createdPath)
                failed += 1
            }
        }

        let restored = foundOutcome.restored
        if failed == 0 {
            try? fm.removeItem(at: manifestURL())
        } else {
            let remainingIDs = manifest.recordIDs.filter { id in
                !foundOutcome.restoredIDs.contains(id)
            }
            try? saveManifest(KLXLockKeypadApplyManifest(
                appliedAt: manifest.appliedAt,
                recordIDs: remainingIDs,
                targetPaths: manifest.targetPaths,
                createdPaths: remainingCreated
            ))
        }
        return KLXRestoreSummary(
            restoredCount: restored,
            failedCount: failed,
            quarantinedCount: quarantined
        )
    }

    private static func restoreBackupRecords(
        ids: Set<UUID>,
        allowedPaths: Set<String>,
        preloadedRecords: [BackupRecord]? = nil
    ) -> (restored: Int, failed: Int, restoredIDs: [UUID]) {
        guard !ids.isEmpty else { return (0, 0, []) }
        let source = preloadedRecords ?? BackupCenter.shared.records(feature: .keypad)
        let records = source.filter { ids.contains($0.id) && allowedPaths.contains($0.targetPath) }
        let grouped = Dictionary(grouping: records) {
            ($0.targetPath as NSString).deletingLastPathComponent
        }
        var restored = 0
        var failed = 0
        var restoredIDs: [UUID] = []

        for directory in grouped.keys.sorted() {
            guard let groupRecords = grouped[directory] else { continue }
            var didFailGrant = false
            do {
                try SandboxAccess.withGrant(directory: directory, writable: true) {
                    for record in groupRecords {
                        let targetPath = record.targetPath
                        let parent = (targetPath as NSString).deletingLastPathComponent
                        let canonical = FileEditSafetyPolicy.canonicalizedPath(targetPath)
                        guard KLXCore.isCacheDirectoryPath(parent),
                              FileEditSafetyPolicy.blockedReason(for: targetPath) == nil,
                              FileEditSafetyPolicy.blockedReason(for: canonical) == nil else {
                            failed += 1
                            continue
                        }
                        do {
                            try BackupCenter.shared.restore(record)
                            restored += 1
                            restoredIDs.append(record.id)
                        } catch {
                            failed += 1
                        }
                    }
                }
            } catch {
                didFailGrant = true
            }
            if didFailGrant {
                let alreadyRestored = groupRecords.filter { restoredIDs.contains($0.id) }.count
                failed += groupRecords.count - alreadyRestored
            }
        }
        return (restored, failed, restoredIDs)
    }

    // MARK: - Staging temp cache cleanup

    static func clearStagingCaches() throws -> Int {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory
        let urls = try fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
        var removed = 0
        for url in urls where url.lastPathComponent.hasPrefix("KLXImport-") {
            do {
                try fm.removeItem(at: url)
                removed += 1
            } catch {
                continue
            }
        }
        return removed
    }
}
