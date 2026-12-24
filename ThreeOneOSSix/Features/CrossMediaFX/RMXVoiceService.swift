import Foundation
import Darwin

struct RMXVoiceRecording: Identifiable, Equatable {
    let id: String
    let fileURL: URL
    let fileName: String
    let title: String
    let durationSeconds: Double?
    let byteCount: Int64
    let modifiedAt: Date?
    let sourceRoot: String
}

struct RMXSkippedVoiceRoot: Identifiable, Equatable {
    var id: String { path }
    let path: String
    let reason: String
}

struct RMXVoiceScanResult {
    let recordings: [RMXVoiceRecording]
    let scannedRoots: [String]
    let skippedRoots: [RMXSkippedVoiceRoot]
    let metadataRecordCount: Int
}

struct RMXModelCacheItem: Identifiable, Equatable {
    var id: String { path }
    let titleKey: String
    let path: String
    let accessible: Bool
    let fileCount: Int
    let totalBytes: Int64
    let noteKey: String
    let detail: String?
    let truncated: Bool
}

enum RMXVoiceError: LocalizedError {
    case xpcInterrupted
    case noRecordingsSelected
    case exportStagingFailed(String?)
    case archiveFailed(String?)

    var messageKey: String {
        switch self {
        case .xpcInterrupted: return "sandbox.error.xpc_interrupted_4097"
        case .noRecordingsSelected: return "rmx.error.voice_no_selection"
        case .exportStagingFailed: return "rmx.error.voice_staging_failed"
        case .archiveFailed: return "rmx.error.voice_archive_failed"
        }
    }

    var detailText: String? {
        switch self {
        case .exportStagingFailed(let d), .archiveFailed(let d): return d
        default: return nil
        }
    }

    var errorDescription: String? { messageKey }
}

enum RMXVoiceService {
    static let voiceMemosBundleID = "com.apple.VoiceMemos"
    static let recordingsMediaPath = "/private/var/mobile/Media/Recordings"
    static let mobileLibraryCachesPath = "/private/var/mobile/Library/Caches"
    static let mobileSystemGroupRoot = "/private/var/mobile/Library/SystemGroup"
    static let canonicalSystemGroupRoot = "/private/var/containers/Shared/SystemGroup"
    static let sharedAppGroupRoot = "/private/var/mobile/Containers/Shared/AppGroup"

    private struct AudioFileRecord {
        let url: URL
        let fileName: String
        let byteCount: Int64
        let device: Int64
        let inode: Int64
        let modifiedAt: Date?
    }

    private struct RecordingMeta {
        let title: String?
        let duration: Double?
    }

    private struct RootScanOutcome {
        let audioFiles: [AudioFileRecord]
        let metadataByFileName: [String: RecordingMeta]
    }

    static var exportDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return docs.appendingPathComponent("RMXExports", isDirectory: true)
    }

    // MARK: - Root discovery

    static func candidateVoiceRoots() -> [String] {
        var roots: [String] = []

        if let resolved = ContainerStore.resolveAppContainerPath(bundleID: voiceMemosBundleID),
           !resolved.isEmpty {
            roots.append(resolved)
        }
        if let fallbackAppContainer = discoverVoiceMemosAppContainerByScan() {
            roots.append(fallbackAppContainer)
        }

        // AppGroup containers whose xattr/metadata identifier mentions VoiceMemos.
        if let groupRoots = discoverVoiceMemosGroupContainers() {
            roots.append(contentsOf: groupRoots)
        }

        // Legacy / direct Media Recordings directory.
        roots.append(recordingsMediaPath)

        var seen = Set<String>()
        return roots.filter { path in
            let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !path.contains("\0") else { return false }
            if seen.contains(canonical) { return false }
            seen.insert(canonical)
            return true
        }
    }

    private static func discoverVoiceMemosAppContainerByScan() -> String? {
        let root = "/private/var/mobile/Containers/Data/Application"
        let found = (try? SandboxAccess.withGrant(directory: root, writable: false, body: { () -> String? in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            for name in names where !name.hasPrefix(".") {
                let full = (root as NSString).appendingPathComponent(name)
                if let meta = ContainerStore.readContainerMetadata(containerPath: full),
                   meta.bundleID == voiceMemosBundleID {
                    return full
                }
            }
            return nil
        })) ?? nil
        return found
    }

    private static func discoverVoiceMemosGroupContainers() -> [String]? {
        let found: [String]? = try? SandboxAccess.withGrant(directory: Self.sharedAppGroupRoot, writable: false) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.sharedAppGroupRoot)) ?? []
            var out: [String] = []
            for name in names where !name.hasPrefix(".") {
                let full = (Self.sharedAppGroupRoot as NSString).appendingPathComponent(name)
                let idText = ContainerIdentityResolver.xattrIdentifier(containerPath: full)
                    ?? ContainerStore.readContainerMetadata(containerPath: full)?.bundleID
                    ?? ""
                if idText.localizedCaseInsensitiveContains("voicememos") {
                    out.append(full)
                }
            }
            return out
        }
        return found
    }

    // MARK: - Recording scan (read-only grant, lstat depth <= 8, no symlinks)

    static func scanRecordings() throws -> RMXVoiceScanResult {
        if Hotd0gAccess.isXPCInterruptedActive() {
            throw RMXVoiceError.xpcInterrupted
        }

        let roots = candidateVoiceRoots()
        var seenIdentities = Set<String>()
        var recordings: [RMXVoiceRecording] = []
        var scannedRoots: [String] = []
        var skipped: [RMXSkippedVoiceRoot] = []
        var globalMeta: [String: RecordingMeta] = [:]
        var globalMetaLower: [String: RecordingMeta] = [:]

        for root in roots {
            do {
                let outcome: RootScanOutcome = try SandboxAccess.withGrant(directory: root, writable: false) {
                    var audioFiles: [AudioFileRecord] = []
                    var dbPaths: [String] = []
                    var walkBudget = 500_000
                    walkAudioDirectory(
                        rootPath: root,
                        currentPath: root,
                        depth: 0,
                        audioFiles: &audioFiles,
                        dbPaths: &dbPaths,
                        visitedDirs: Set<String>(),
                        budget: &walkBudget
                    )

                    var metaMap: [String: RecordingMeta] = [:]
                    for dbPath in dbPaths.prefix(4) {
                        if let parsed = readCloudRecordingsMetadata(dbPath: dbPath) {
                            for (key, value) in parsed {
                                if metaMap[key] == nil || metaMap[key]?.title == nil {
                                    metaMap[key] = value
                                }
                            }
                        }
                    }
                    return RootScanOutcome(audioFiles: audioFiles, metadataByFileName: metaMap)
                }

                scannedRoots.append(root)
                for (key, value) in outcome.metadataByFileName {
                    if globalMeta[key] == nil { globalMeta[key] = value }
                    globalMetaLower[key.lowercased()] = globalMeta[key] ?? value
                }

                for file in outcome.audioFiles {
                    let key = RMXVoiceCore.deduplicationKey(device: file.device, inode: file.inode)
                    guard !seenIdentities.contains(key) else { continue } // hard-link dedup
                    seenIdentities.insert(key)

                    let meta = outcome.metadataByFileName[file.fileName]
                        ?? globalMeta[file.fileName]
                        ?? globalMetaLower[file.fileName.lowercased()]
                    let fallbackTitle = ((file.fileName as NSString).deletingPathExtension).isEmpty
                        ? file.fileName
                        : (file.fileName as NSString).deletingPathExtension
                    recordings.append(RMXVoiceRecording(
                        id: key,
                        fileURL: file.url,
                        fileName: file.fileName,
                        title: (meta?.title?.isEmpty == false ? meta?.title : nil) ?? fallbackTitle,
                        durationSeconds: meta?.duration,
                        byteCount: file.byteCount,
                        modifiedAt: file.modifiedAt,
                        sourceRoot: root
                    ))
                }
            } catch {
                if RMXVoiceError.isXPCError(error) {
                    throw RMXVoiceError.xpcInterrupted
                }
                skipped.append(RMXSkippedVoiceRoot(path: root, reason: error.localizedDescription))
            }
        }

        let sorted = recordings.sorted { lhs, rhs in
            let lDate = lhs.modifiedAt ?? .distantPast
            let rDate = rhs.modifiedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        return RMXVoiceScanResult(
            recordings: sorted,
            scannedRoots: scannedRoots,
            skippedRoots: skipped,
            metadataRecordCount: globalMeta.count
        )
    }

    private static func walkAudioDirectory(
        rootPath: String,
        currentPath: String,
        depth: Int,
        audioFiles: inout [AudioFileRecord],
        dbPaths: inout [String],
        visitedDirs: Set<String>,
        budget: inout Int
    ) {
        if depth > RMXVoiceCore.maxScanDepth || budget <= 0 { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: currentPath) else { return }

        var dirVisits = visitedDirs
        for name in names {
            if budget <= 0 { return }
            if name.isEmpty || name.contains("/") { continue }
            let full = (currentPath as NSString).appendingPathComponent(name)

            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            // Never follow or read symbolic links.
            if kind == S_IFLNK { continue }

            if kind == S_IFDIR {
                let dirKey = RMXVoiceCore.deduplicationKey(device: Int64(st.st_dev), inode: Int64(truncatingIfNeeded: st.st_ino))
                if dirVisits.contains(dirKey) { continue }
                dirVisits.insert(dirKey)
                if depth < RMXVoiceCore.maxScanDepth {
                    walkAudioDirectory(
                        rootPath: rootPath,
                        currentPath: full,
                        depth: depth + 1,
                        audioFiles: &audioFiles,
                        dbPaths: &dbPaths,
                        visitedDirs: dirVisits,
                        budget: &budget
                    )
                }
            } else if kind == S_IFREG {
                budget -= 1
                if RMXVoiceCore.isAudioFileName(name) {
                    let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    audioFiles.append(AudioFileRecord(
                        url: URL(fileURLWithPath: full),
                        fileName: name,
                        byteCount: Int64(st.st_size),
                        device: Int64(st.st_dev),
                        inode: Int64(truncatingIfNeeded: st.st_ino),
                        modifiedAt: modified
                    ))
                } else if name == "CloudRecordings.db", dbPaths.count < 8 {
                    dbPaths.append(full)
                }
            }
        }
    }

    /// Reads CloudRecordings metadata from a sandbox clone only. Caller must hold
    /// a read grant on the directory containing `dbPath` (already active here).
    private static func readCloudRecordingsMetadata(dbPath: String) -> [String: RecordingMeta]? {
        let result: [String: RecordingMeta]? = try? RMXSQLiteCopyReader.withClonedDatabase(at: URL(fileURLWithPath: dbPath)) { db in
            let tables = RMXSQLiteCopyReader.tableNames(in: db)
            guard !tables.isEmpty else { return [:] }

            var targetTable: String?
            var pathCol: String?
            var sortCol: String?
            var customCol: String?
            var durCol: String?

            let sortedTables = tables.sorted { lhs, rhs in
                let lMatch = lhs.uppercased().contains("CLOUDRECORDING") || lhs.uppercased() == "ZRECORDING"
                let rMatch = rhs.uppercased().contains("CLOUDRECORDING") || rhs.uppercased() == "ZRECORDING"
                if lMatch != rMatch { return lMatch && !rMatch }
                return lhs < rhs
            }

            for table in sortedTables {
                let cols = RMXSQLiteCopyReader.columnNames(in: table, db: db)
                let findCol: (String) -> String? = { wanted in cols.first { $0.caseInsensitiveCompare(wanted) == .orderedSame } }
                let p = findCol("ZPATH") ?? findCol("ZFILENAME") ?? findCol("path") ?? findCol("filename")
                guard let foundPath = p else { continue }
                targetTable = table
                pathCol = foundPath
                sortCol = findCol("ZCUSTOMLABELFORSORTING") ?? findCol("title") ?? findCol("ZTITLE")
                customCol = findCol("ZCUSTOMLABEL") ?? findCol("ZCUSTOMTITLE") ?? findCol("customtitle")
                durCol = findCol("ZDURATION") ?? findCol("duration")
                break
            }

            guard let table = targetTable, let path = pathCol else { return [:] }
            let sortExpr = sortCol.map { RMXSQLiteCopyReader.quotedIdentifier($0) } ?? "''"
            let customExpr = customCol.map { RMXSQLiteCopyReader.quotedIdentifier($0) } ?? "''"
            let durExpr = durCol.map { "CAST(\(RMXSQLiteCopyReader.quotedIdentifier($0)) AS TEXT)" } ?? "NULL"

            let sql = "SELECT \(RMXSQLiteCopyReader.quotedIdentifier(path)), \(sortExpr), \(customExpr), \(durExpr) FROM \(RMXSQLiteCopyReader.quotedIdentifier(table)) WHERE \(RMXSQLiteCopyReader.quotedIdentifier(path)) IS NOT NULL LIMIT 50000"
            let rows = try RMXSQLiteCopyReader.queryRows(sql, db: db) { stmt in
                let rawPath = RMXSQLiteCopyReader.textColumn(stmt, 0) ?? ""
                let sort = RMXSQLiteCopyReader.textColumn(stmt, 1) ?? ""
                let custom = RMXSQLiteCopyReader.textColumn(stmt, 2) ?? ""
                let durText = RMXSQLiteCopyReader.textColumn(stmt, 3)
                return (rawPath: rawPath, sort: sort, custom: custom, dur: durText.flatMap { Double($0) })
            }

            var out: [String: RecordingMeta] = [:]
            for row in rows where !row.rawPath.isEmpty {
                let cleanedPath = row.rawPath.replacingOccurrences(of: "file://", with: "").replacingOccurrences(of: "\\", with: "/")
                let fileName = (cleanedPath as NSString).lastPathComponent
                guard !fileName.isEmpty else { continue }
                let label = normalizedLabel(sortingLabel: row.sort, customLabel: row.custom)
                let dur = (row.dur ?? 0) > 0 ? row.dur : nil
                out[fileName] = RecordingMeta(title: label, duration: dur)
            }
            return out
        }
        return result
    }

    private static func normalizedLabel(sortingLabel: String, customLabel: String) -> String? {
        let candidates = [customLabel, sortingLabel]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for candidate in candidates {
            // Skip ISO timestamps like "2026-01-01 12:00:00" — they are default DB sort keys.
            if !candidate.hasPrefix("20"), !candidate.hasPrefix("19") {
                return candidate
            }
            if candidate.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Lossless ZIP export (hardlink staging + ZIPArchiveWriter store-only)

    static func exportRecordingsZIP(_ selected: [RMXVoiceRecording]) throws -> URL {
        guard !selected.isEmpty else { throw RMXVoiceError.noRecordingsSelected }
        let fm = FileManager.default
        let stagingDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RMXVoiceStaging-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            throw RMXVoiceError.exportStagingFailed(error.localizedDescription)
        }
        // Unlinking hard links in staging never removes the original audio inode data.
        defer { try? fm.removeItem(at: stagingDir) }

        // Precompute unique flat names deterministically so a retry never double-stages.
        var taken = Set<String>()
        var stagedPlan: [(item: RMXVoiceRecording, destination: URL)] = []
        for item in selected {
            guard RMXVoiceCore.isAudioFileName(item.fileName) else { continue }
            let flat = RMXVoiceCore.uniqueFlatName(for: item.fileName, taken: taken)
            taken.insert(flat)
            stagedPlan.append((item, stagingDir.appendingPathComponent(flat, isDirectory: false)))
        }

        let grouped = Dictionary(grouping: stagedPlan) { $0.item.fileURL.deletingLastPathComponent().path }
        var stagedURLs: [URL] = []

        for dirPath in grouped.keys.sorted() {
            guard let groupEntries = grouped[dirPath] else { continue }
            do {
                let groupURLs: [URL] = try SandboxAccess.withGrant(directory: dirPath, writable: false) {
                    var produced: [URL] = []
                    for entry in groupEntries {
                        let srcPath = entry.item.fileURL.path
                        let dstPath = entry.destination.path

                        if fm.fileExists(atPath: dstPath) {
                            produced.append(entry.destination)
                            continue
                        }

                        // link(2) first: zero-copy hard link in staging.
                        let linked: Int32 = srcPath.withCString { srcC in
                            dstPath.withCString { dstC in Darwin.link(srcC, dstC) }
                        }
                        if linked != 0 {
                            // Cross-device or filesystem limitation: fall back to byte copy.
                            let data = try Data(contentsOf: entry.item.fileURL, options: .mappedIfSafe)
                            try data.write(to: entry.destination, options: .atomic)
                        }

                        var st = stat()
                        guard lstat(dstPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else {
                            throw RMXVoiceError.exportStagingFailed(entry.item.fileName)
                        }
                        produced.append(entry.destination)
                    }
                    return produced
                }
                stagedURLs.append(contentsOf: groupURLs)
            } catch {
                if RMXVoiceError.isXPCError(error) { throw RMXVoiceError.xpcInterrupted }
                if let voiceError = error as? RMXVoiceError { throw voiceError }
                throw RMXVoiceError.exportStagingFailed("\(dirPath): \(error.localizedDescription)")
            }
        }

        guard stagedURLs.count == stagedPlan.count, !stagedURLs.isEmpty else {
            throw RMXVoiceError.exportStagingFailed("count mismatch \(stagedURLs.count)/\(stagedPlan.count)")
        }

        let exportDir = Self.exportDirectory
        do {
            try fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let shortID = String(UUID().uuidString.prefix(6))
            let archiveURL = exportDir.appendingPathComponent("VoiceMemos-\(formatter.string(from: Date()))-\(shortID).zip")
            // ZIPArchiveWriter stores uncompressed entries (raw lossless audio bytes)
            // and refuses a pre-existing destination URL — we pass fresh unique URL.
            let writeResult = try ZIPArchiveWriter.write(items: stagedURLs, to: archiveURL)
            guard writeResult.entryCount == stagedURLs.count, writeResult.sourceBytes > 0 else {
                try? fm.removeItem(at: archiveURL)
                throw RMXVoiceError.archiveFailed("zip entry count \(writeResult.entryCount)")
            }
            return archiveURL
        } catch let voiceError as RMXVoiceError {
            throw voiceError
        } catch {
            throw RMXVoiceError.archiveFailed(error.localizedDescription)
        }
    }

    // MARK: - AI model cache read-only inspection

    static func scanModelCaches() -> [RMXModelCacheItem] {
        var candidates: [(titleKey: String, path: String, rootPath: String)] = [
            (
                "rmx.voice.cache_translation_title",
                (Self.canonicalSystemGroupRoot as NSString).appendingPathComponent("systemgroup.com.apple.translationd"),
                Self.canonicalSystemGroupRoot
            ),
            (
                "rmx.voice.cache_mediaanalysis_title",
                (Self.canonicalSystemGroupRoot as NSString).appendingPathComponent("systemgroup.com.apple.mediaanalysisd"),
                Self.canonicalSystemGroupRoot
            )
        ]

        // Discover matching children under /private/var/mobile/Library/SystemGroup if present.
        let mobileSystemRoot = Self.mobileSystemGroupRoot
        if let mobileChildren: [String] = try? SandboxAccess.withGrant(directory: mobileSystemRoot, writable: false, body: {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: mobileSystemRoot)) ?? []
            return names.filter { RMXVoiceCore.isAllowedModelCacheName($0) }
        }) {
            for child in mobileChildren where candidates.count < 24 {
                let full = (mobileSystemRoot as NSString).appendingPathComponent(child)
                let key = child.localizedCaseInsensitiveContains("mediaanalysis")
                    ? "rmx.voice.cache_mediaanalysis_title"
                    : "rmx.voice.cache_translation_title"
                candidates.append((key, full, mobileSystemRoot))
            }
        }

        // Discover matching children under /private/var/mobile/Library/Caches if present.
        let cachesRoot = Self.mobileLibraryCachesPath
        if let cacheChildren: [String] = try? SandboxAccess.withGrant(directory: cachesRoot, writable: false, body: {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: cachesRoot)) ?? []
            return names.filter { RMXVoiceCore.isAllowedModelCacheName($0) }
        }) {
            for child in cacheChildren where candidates.count < 32 {
                let full = (cachesRoot as NSString).appendingPathComponent(child)
                candidates.append(("rmx.voice.cache_other_title", full, cachesRoot))
            }
        }

        var seenPaths = Set<String>()
        candidates = candidates.filter { candidate in
            let canonical = URL(fileURLWithPath: candidate.path).standardizedFileURL.path
            guard !seenPaths.contains(canonical) else { return false }
            seenPaths.insert(canonical)
            return RMXVoiceCore.isAllowedCachePath(candidatePath: candidate.path, underRoot: candidate.rootPath)
        }

        var results: [RMXModelCacheItem] = []
        let isHotd0g = SandboxAccess.backend == .hotd0g

        for candidate in candidates {
            let isSystemGroup = candidate.rootPath == Self.canonicalSystemGroupRoot || candidate.rootPath == Self.mobileSystemGroupRoot
            do {
                let stats: (fileCount: Int, bytes: Int64, truncated: Bool)? = try SandboxAccess.withGrant(directory: candidate.path, writable: false) {
                    var isDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else {
                        return nil
                    }
                    return measureCacheDirectory(at: candidate.path)
                }

                if let stats {
                    let noteKey = stats.truncated ? "rmx.voice.cache_truncated_note" : "rmx.voice.cache_ok_note"
                    results.append(RMXModelCacheItem(
                        titleKey: candidate.titleKey,
                        path: candidate.path,
                        accessible: true,
                        fileCount: stats.fileCount,
                        totalBytes: stats.bytes,
                        noteKey: noteKey,
                        detail: nil,
                        truncated: stats.truncated
                    ))
                } else if isSystemGroup {
                    // Fixed known SystemGroup target did not exist at this path — show as not found (informational).
                    results.append(RMXModelCacheItem(
                        titleKey: candidate.titleKey,
                        path: candidate.path,
                        accessible: false,
                        fileCount: 0,
                        totalBytes: 0,
                        noteKey: "rmx.voice.cache_missing_note",
                        detail: nil,
                        truncated: false
                    ))
                }
            } catch {
                let noteKey: String
                if isHotd0g && isSystemGroup {
                    noteKey = "rmx.voice.cache_backend_unsupported"
                } else {
                    noteKey = "rmx.voice.cache_grant_denied"
                }
                results.append(RMXModelCacheItem(
                    titleKey: candidate.titleKey,
                    path: candidate.path,
                    accessible: false,
                    fileCount: 0,
                    totalBytes: 0,
                    noteKey: noteKey,
                    detail: error.localizedDescription,
                    truncated: false
                ))
            }
        }
        return results
    }

    private static func measureCacheDirectory(at root: String) -> (fileCount: Int, bytes: Int64, truncated: Bool) {
        var count = 0
        var bytes: Int64 = 0
        var budget = RMXVoiceCore.maxCacheFileCount
        var truncated = false
        accumulateFiles(currentPath: root, depth: 0, count: &count, bytes: &bytes, budget: &budget, truncated: &truncated, visited: Set<String>())
        return (count, bytes, truncated)
    }

    private static func accumulateFiles(
        currentPath: String,
        depth: Int,
        count: inout Int,
        bytes: inout Int64,
        budget: inout Int,
        truncated: inout Bool,
        visited: Set<String>
    ) {
        if depth >= RMXVoiceCore.maxCacheDepth {
            truncated = true
            return
        }
        guard budget > 0, let names = try? FileManager.default.contentsOfDirectory(atPath: currentPath) else {
            if budget <= 0 { truncated = true }
            return
        }

        var dirVisits = visited
        for name in names {
            if budget <= 0 {
                truncated = true
                return
            }
            let full = (currentPath as NSString).appendingPathComponent(name)
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { continue }

            if kind == S_IFDIR {
                let dirKey = RMXVoiceCore.deduplicationKey(device: Int64(st.st_dev), inode: Int64(truncatingIfNeeded: st.st_ino))
                if dirVisits.contains(dirKey) { continue }
                dirVisits.insert(dirKey)
                accumulateFiles(currentPath: full, depth: depth + 1, count: &count, bytes: &bytes, budget: &budget, truncated: &truncated, visited: dirVisits)
            } else if kind == S_IFREG {
                budget -= 1
                count += 1
                let sum = bytes.addingReportingOverflow(Int64(st.st_size))
                bytes = sum.overflow ? Int64.max : sum.partialValue
            }
        }
    }
}

extension RMXVoiceError {
    static func isXPCError(_ error: Error) -> Bool {
        if Hotd0gAccess.isXPCInterruptedActive() { return true }
        if let failure = error as? GrantFailure,
           case .denied(let code, _, _) = failure,
           code == Hotd0gAccess.xpcInterruptedCode {
            return true
        }
        if let key = (error as? LocalizedError)?.errorDescription,
           key == "sandbox.error.xpc_interrupted_4097" {
            return true
        }
        if (error as NSError).code == -4097 { return true }
        if case RMXVoiceError.xpcInterrupted = error { return true }
        return false
    }
}
