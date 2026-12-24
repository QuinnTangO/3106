import Foundation

/// Configuration backup packages (design inspired by WCMigrate's
/// PreferencesService/BackupManifest; independent implementation).
///
/// A package is a zip of one app's Library/Preferences tree (optionally
/// plist-only recursive) plus an embedded manifest.json recording per-file
/// hashes so an import can prove the archive is intact before it can be
/// applied to any app. Packages travel through ShareLink/UIActivityViewController
/// (export) and DocumentPicker / .3106cfg onOpenURL (import).
enum MigrationConfigBackupService {

    static let packageExtension = "3106cfg"
    static let manifestName = "manifest.json"

    enum ConfigError: Error, Equatable {
        case emptySelection
        case manifestMissing
        case manifestCorrupt(String)
        case hashMismatch(String)
        case unsupportedFormat(Int)
        case archiveInvalid(String)
    }

    struct FileRecord: Codable, Hashable {
        let path: String
        let bytes: Int64
        let modified: Date
        let sha256: String
    }

    struct Manifest: Codable, Hashable {
        var format: Int = 1
        var sourceBundleID: String
        var sourceAppName: String
        var createdAt: Date
        var plistOnly: Bool
        var files: [FileRecord]
    }

    struct ImportedSet: Identifiable, Hashable {
        let id: UUID
        let manifest: Manifest
        let directoryURL: URL
        let importedAt: Date
    }

    // MARK: - Export

    /// Snapshots `app`'s Library/Preferences (or a recursive plist-only walk)
    /// into a .3106cfg zip under tmp; caller shares and cleans it up
    /// (TempSpaceRegistry lease, session retention).
    static func exportPackage(app: InstalledApp, plistOnly: Bool,
                              token: CancellationToken? = nil) throws -> URL {
        let prefsRoot = (app.containerPath as NSString).appendingPathComponent("Library/Preferences")
        let fm = FileManager.default
        guard fm.fileExists(atPath: prefsRoot) else {
            throw ConfigError.emptySelection
        }

        let grant = ContainerStore.grantContainerAccess(app.containerPath)
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }

        // Stage: copy the tree (plistOnly filters non-plist files) so the zip
        // writer reads a stable snapshot even if the app is live.
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("3106-cfg-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let lease = TempSpaceRegistry.register(url: scratch, retention: .session,
                                               purpose: "config export \(app.bundleID)")

        var records: [FileRecord] = []
        let stagedRoot = scratch.appendingPathComponent("payload", isDirectory: true)
        try fm.createDirectory(at: stagedRoot, withIntermediateDirectories: true)

        if plistOnly {
            try stagePlistTree(from: prefsRoot, into: stagedRoot.path,
                               records: &records, token: token, fm: fm)
        } else {
            try stageTree(from: prefsRoot, into: stagedRoot.path,
                          records: &records, token: token, fm: fm)
        }

        let manifest = Manifest(sourceBundleID: app.bundleID,
                                sourceAppName: app.displayName,
                                createdAt: Date(),
                                plistOnly: plistOnly,
                                files: records)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: scratch.appendingPathComponent(manifestName), options: [.atomic])

        let output = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("3106-\(app.displayName.safeFilename)-config.\(packageExtension)")
        try? fm.removeItem(at: output) // share target name is ours to overwrite
        _ = try ZIPArchiveWriter.write(items: [stagedRoot, scratch.appendingPathComponent(manifestName)],
                                       to: output)
        TempSpaceRegistry.release(lease) // staging done; zip stays for the share sheet
        return output
    }

    // MARK: - Import

    /// Extracts and verifies a picked package into the app sandbox library.
    /// Hash verification runs BEFORE the set is usable — a tampered entry
    /// rejects the whole package.
    static func importPackage(at url: URL) throws -> ImportedSet {
        let fm = FileManager.default
        let staging = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("3106-cfg-import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let lease = TempSpaceRegistry.register(url: staging, retention: .session,
                                               purpose: "config import")

        var securityScoped = false
        if url.startAccessingSecurityScopedResource() { securityScoped = true }
        defer {
            if securityScoped { url.stopAccessingSecurityScopedResource() }
        }

        let extraction = try ZIPArchiveExtractor.extract(archiveURL: url, into: staging, fileManager: fm)
        let extractedRoot = extraction.destinationURL.standardizedFileURL
        let stagingRootPath = staging.standardizedFileURL.path
        guard extractedRoot.path.hasPrefix(stagingRootPath + "/") else {
            throw ConfigError.archiveInvalid("extraction escaped staging")
        }

        let manifestURL = extractedRoot.appendingPathComponent(manifestName)
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw ConfigError.manifestMissing
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(Manifest.self, from: try Data(contentsOf: manifestURL)) else {
            throw ConfigError.manifestCorrupt("decode failed")
        }
        guard manifest.format == 1 else {
            throw ConfigError.unsupportedFormat(manifest.format)
        }

        let declared = manifest.files.map(\.path)
        let declaredSet = Set(declared)
        guard declaredSet.count == declared.count else {
            throw ConfigError.archiveInvalid("duplicate manifest record path")
        }
        for path in declared where !ConfigRelativePathPolicy.isValid(path) {
            throw ConfigError.archiveInvalid("unsafe record path: \(path)")
        }

        let actualFiles = try collectUnpackedFiles(root: extractedRoot)
        let allowedSet = declaredSet.union([manifestName])
        guard actualFiles.isSubset(of: allowedSet), declaredSet.isSubset(of: actualFiles) else {
            throw ConfigError.archiveInvalid("archive contains undeclared files")
        }

        let payloadRoot = extractedRoot.appendingPathComponent("payload", isDirectory: true)
        for record in manifest.files {
            let sourceURL = try verifiedPayloadURL(recordPath: record.path, payloadRoot: payloadRoot)
            let data = try Data(contentsOf: sourceURL)
            guard Int64(data.count) == record.bytes else {
                throw ConfigError.hashMismatch(record.path)
            }
            let hex = try MigrationResumeService.fileHash(sourceURL.path, fileManager: fm)
            if hex != record.sha256 { throw ConfigError.hashMismatch(record.path) }
        }

        let storeID = UUID()
        let storeParent = configStoreDirectory()
        try fm.createDirectory(at: storeParent, withIntermediateDirectories: true)
        let store = storeParent.appendingPathComponent(storeID.uuidString, isDirectory: true)
        if fm.fileExists(atPath: store.path) { try fm.removeItem(at: store) }
        try fm.moveItem(at: extractedRoot, to: store)
        TempSpaceRegistry.forget(lease)
        return ImportedSet(id: storeID, manifest: manifest, directoryURL: store, importedAt: Date())
    }
    private static func verifiedPayloadURL(recordPath: String, payloadRoot: URL) throws -> URL {
        guard ConfigRelativePathPolicy.isValid(recordPath) else {
            throw ConfigError.archiveInvalid("unsafe record path")
        }
        let rootPath = payloadRoot.standardizedFileURL.path
        let sourceURL = URL(fileURLWithPath: (rootPath as NSString).appendingPathComponent(recordPath))
            .standardizedFileURL
        guard sourceURL.path.hasPrefix(rootPath + "/") else {
            throw ConfigError.archiveInvalid("source escaped payload root")
        }
        let relComponents = recordPath.split(separator: "/").map(String.init)
        var current = payloadRoot.standardizedFileURL.path
        for (index, component) in relComponents.enumerated() {
            current = (current as NSString).appendingPathComponent(component)
            var st = stat()
            guard lstat(current, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else {
                throw ConfigError.archiveInvalid("symlink or missing component in record path")
            }
            if index < relComponents.count - 1 {
                guard (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw ConfigError.archiveInvalid("non-directory ancestor")
                }
            } else {
                guard (st.st_mode & S_IFMT) == S_IFREG else {
                    throw ConfigError.archiveInvalid("payload entry not regular file")
                }
            }
        }
        return sourceURL
    }

    private static func collectUnpackedFiles(root: URL) throws -> Set<String> {
        let rootPath = root.standardizedFileURL.path
        var result = Set<String>()
        var pending: [(full: String, rel: String)] = [(rootPath, "")]
        while let item = pending.popLast() {
            for name in try FileManager.default.contentsOfDirectory(atPath: item.full) {
                let full = (item.full as NSString).appendingPathComponent(name)
                let rel = item.rel.isEmpty ? name : item.rel + "/" + name
                var st = stat()
                guard lstat(full, &st) == 0 else {
                    throw ConfigError.archiveInvalid("unreadable staging entry")
                }
                let type = st.st_mode & S_IFMT
                if type == S_IFLNK {
                    throw ConfigError.archiveInvalid("symlink entry in package")
                } else if type == S_IFDIR {
                    pending.append((full, rel))
                } else if type == S_IFREG {
                    result.insert(rel)
                } else {
                    throw ConfigError.archiveInvalid("special file entry in package")
                }
            }
        }
        return result
    }

    private static func assertNoSymlinkAncestors(root: URL, descendant: URL) throws {
        let rootPath = root.standardizedFileURL.path
        let destPath = descendant.standardizedFileURL.path
        guard destPath.hasPrefix(rootPath + "/") else {
            throw ConfigError.archiveInvalid("path escaped Preferences root")
        }
        var current = rootPath
        var st = stat()
        guard lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw ConfigError.archiveInvalid("Preferences root is not a real directory")
        }
        let rel = String(destPath.dropFirst(rootPath.count + 1))
        for part in rel.split(separator: "/").map(String.init).dropLast() {
            current = (current as NSString).appendingPathComponent(part)
            guard lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
                throw ConfigError.archiveInvalid("ancestor is symlink or non-directory")
            }
        }
    }

    /// Lists verified sets currently stored in the sandbox library.
    static func storedSets() -> [ImportedSet] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: configStoreDirectory(), includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]) else { return [] }
        var sets: [ImportedSet] = []
        for dir in dirs.sorted(by: { $0.path < $1.path }) {
            let manifestURL = dir.appendingPathComponent(manifestName)
            guard let data = try? Data(contentsOf: manifestURL) else { continue }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let manifest = try? decoder.decode(Manifest.self, from: data) else { continue }
            sets.append(ImportedSet(id: UUID(), manifest: manifest,
                                    directoryURL: dir, importedAt: manifest.createdAt))
        }
        return sets
    }

    static func deleteSet(_ set: ImportedSet) {
        try? FileManager.default.removeItem(at: set.directoryURL)
    }

    // MARK: - Apply

    /// Applies a stored set onto an arbitrary app with replace or merge
    /// semantics (same-name overwrite; merge preserves target-only files).
    /// Exchange is meaningless for one-way config application and is refused.
    static func apply(_ set: ImportedSet, to app: InstalledApp,
                      mode: TransferMode, token: CancellationToken? = nil) throws {
        guard mode == .replace || mode == .merge else {
            throw ConfigError.archiveInvalid("exchange not applicable to config sets")
        }
        let fm = FileManager.default
        guard !app.containerPath.isEmpty else {
            throw ConfigError.archiveInvalid("empty target container")
        }
        let containerPath = ContainerStore.resolveAppContainerPath(bundleID: app.bundleID)
            ?? app.containerPath
        guard !AppRunStateProbe.isRunning(bundleID: app.bundleID) else {
            throw ConfigError.archiveInvalid(NSLocalizedString("migration.error.running_apps", comment: ""))
        }
        let prefsRoot = URL(fileURLWithPath: containerPath)
            .appendingPathComponent("Library/Preferences", isDirectory: true).standardizedFileURL
        let prefsPath = prefsRoot.path

        let payloadRoot = set.directoryURL.appendingPathComponent("payload", isDirectory: true)
        let declared = set.manifest.files.map(\.path)
        guard Set(declared).count == declared.count else {
            throw ConfigError.archiveInvalid("duplicate record path")
        }
        struct PreparedItem { let destination: URL; let data: Data }
        var prepared: [PreparedItem] = []
        for record in set.manifest.files {
            if token?.isCancelled == true { throw CancellationError() }
            guard ConfigRelativePathPolicy.isValid(record.path) else {
                throw ConfigError.archiveInvalid("unsafe record path: \(record.path)")
            }
            let source = try verifiedPayloadURL(recordPath: record.path, payloadRoot: payloadRoot)
            let data = try Data(contentsOf: source)
            guard Int64(data.count) == record.bytes,
                  (try? MigrationResumeService.fileHash(source.path, fileManager: fm)) == record.sha256 else {
                throw ConfigError.hashMismatch(record.path)
            }
            let destination = URL(fileURLWithPath: (prefsPath as NSString).appendingPathComponent(record.path))
                .standardizedFileURL
            guard destination.path.hasPrefix(prefsPath + "/") else {
                throw ConfigError.archiveInvalid("destination escaped Preferences")
            }
            prepared.append(PreparedItem(destination: destination, data: data))
        }

        let rollbackDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("3106-cfg-rollback-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: rollbackDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: rollbackDir) }

        struct PriorState { let destination: URL; let backupURL: URL?; let existed: Bool }
        var applied: [PriorState] = []

        let grant = ContainerStore.grantContainerAccess(containerPath)
        defer { SandboxAccess.release(grant) }

        do {
            for (index, item) in prepared.enumerated() {
                if token?.isCancelled == true { throw CancellationError() }
                try fm.createDirectory(at: item.destination.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try assertNoSymlinkAncestors(root: prefsRoot, descendant: item.destination)

                var st = stat()
                let existed = lstat(item.destination.path, &st) == 0
                var backupURL: URL? = nil
                if existed {
                    guard (st.st_mode & S_IFMT) == S_IFREG else {
                        throw ConfigError.archiveInvalid("target is not a regular file")
                    }
                    let copy = rollbackDir.appendingPathComponent("prior-\(index)")
                    try fm.copyItem(at: item.destination, to: copy)
                    backupURL = copy
                }
                applied.append(PriorState(destination: item.destination, backupURL: backupURL, existed: existed))
                _ = try VerifiedFileWriter.write(
                    item.data,
                    to: item.destination,
                    feature: .migration,
                    reason: "config-apply \(app.bundleID)",
                    containerPath: containerPath,
                    bundleID: app.bundleID
                )
            }
        } catch {
            for prior in applied.reversed() {
                if prior.existed, let backupURL = prior.backupURL,
                   let bytes = try? Data(contentsOf: backupURL) {
                    _ = try? VerifiedFileWriter.write(
                        bytes,
                        to: prior.destination,
                        feature: .migration,
                        reason: "config-apply-rollback",
                        containerPath: containerPath,
                        bundleID: app.bundleID
                    )
                } else if !prior.existed {
                    var cur = stat()
                    if lstat(prior.destination.path, &cur) == 0,
                       (cur.st_mode & S_IFMT) == S_IFREG {
                        _ = unlink(prior.destination.path)
                    }
                }
            }
            throw error
        }

        let actionLabel = mode == .replace ? "replace" : "merge"
        ActivityHistory.log(.restore, feature: "configbackup",
                            "\(app.bundleID) · \(actionLabel) \(prepared.count) prefs files")
    }

    // MARK: - Staging helpers

    private static func stageTree(from sourceRoot: String, into stagedRoot: String,
                                  records: inout [FileRecord],
                                  token: CancellationToken?, fm: FileManager) throws {
        let names = (try? fm.contentsOfDirectory(atPath: sourceRoot).sorted()) ?? []
        for name in names {
            try token?.check()
            let source = (sourceRoot as NSString).appendingPathComponent(name)
            let staged = (stagedRoot as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                try fm.createDirectory(atPath: staged, withIntermediateDirectories: true)
                try stageTree(from: source, into: staged, records: &records, token: token, fm: fm)
            } else {
                try fm.copyItem(atPath: source, toPath: staged)
                records.append(try recordFor(staged, relativeTo: stagedRoot, fm: fm))
            }
        }
    }

    private static func stagePlistTree(from sourceRoot: String, into stagedRoot: String,
                                       records: inout [FileRecord],
                                       token: CancellationToken?, fm: FileManager) throws {
        let names = (try? fm.contentsOfDirectory(atPath: sourceRoot).sorted()) ?? []
        for name in names {
            try token?.check()
            let source = (sourceRoot as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let staged = (stagedRoot as NSString).appendingPathComponent(name)
                try fm.createDirectory(atPath: staged, withIntermediateDirectories: true)
                try stagePlistTree(from: source, into: staged, records: &records, token: token, fm: fm)
            } else if name.hasSuffix(".plist") {
                let staged = (stagedRoot as NSString).appendingPathComponent(name)
                try fm.copyItem(atPath: source, toPath: staged)
                records.append(try recordFor(staged, relativeTo: stagedRoot, fm: fm))
            }
        }
    }

    private static func recordFor(_ path: String, relativeTo root: String, fm: FileManager) throws -> FileRecord {
        let dict = try fm.attributesOfItem(atPath: path)
        let bytes = (dict[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (dict[.modificationDate] as? Date) ?? Date()
        let sha256 = try MigrationResumeService.fileHash(path, fileManager: fm)
        return FileRecord(path: String(path.dropFirst(root.count + 1)),
                          bytes: bytes, modified: modified,
                          sha256: sha256)
    }

    static func configStoreDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("3106", isDirectory: true)
            .appendingPathComponent("Migration", isDirectory: true)
            .appendingPathComponent("Configs", isDirectory: true)
    }
}

extension String {
    /// Share-sheet-safe filename fragment.
    var safeFilename: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let mapped = unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(mapped).isEmpty ? "app" : String(mapped)
    }
}

/// Strict relative-path validator for .3106cfg manifest entries (pure Foundation).
enum ConfigRelativePathPolicy {
    static let maximumComponents = 64
    static let maximumUTF8Bytes = 1024

    static func isValid(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasPrefix("~"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return false }
        guard path.utf8.count <= maximumUTF8Bytes else { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.count <= maximumComponents else { return false }
        for segment in segments where segment.isEmpty || segment == "." || segment == ".." {
            return false
        }
        return true
    }
}
