import Foundation
import Darwin

/// Configuration rename audit (design inspired by WCMigrate's
/// ConfigurationRenaming; independent implementation).
///
/// After a folder migration or config-set application, plists copied into
/// the target container can still reference the SOURCE app's container by
/// absolute path (group containers, document paths saved by the app). This
/// auditor scans text-representable plists for such references and builds an
/// approval list: each finding maps an old prefix to the target's own
/// container path. The user approves or rejects per file; approved files are
/// rewritten atomically with a version snapshot.
enum MigrationRenameAuditor {

    struct Finding: Identifiable, Hashable {
        let id: UUID
        let plistRelativePath: String
        let oldPrefix: String
        let newPrefix: String
        /// Number of string occurrences of oldPrefix inside the file.
        let occurrenceCount: Int
    }

    enum AuditError: Error, Equatable {
        case plistUnreadable(String)
        case containerMissing
        case symlinkRejected(String)
    }

    // MARK: - Scan

    /// Walks the target container's Preferences + Documents for .plist files
    /// whose serialized content contains the source container path. Returns
    /// one finding per file (deduplicated).
    static func audit(sourceContainerPath: String, targetContainerPath: String,
                      token: CancellationToken? = nil,
                      fileManager: FileManager = .default) throws -> [Finding] {
        let targetRoot = MigrationPathMath.canonicalContainerPath(targetContainerPath)
        let sourcePrefix = MigrationPathMath.canonicalContainerPath(sourceContainerPath)
        var rootStat = stat()
        guard lstat(targetRoot, &rootStat) == 0 else { throw AuditError.containerMissing }
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR else { throw AuditError.symlinkRejected(targetRoot) }
        var findings: [Finding] = []
        var seenRelative = Set<String>()
        for searchRoot in ["Library/Preferences", "Documents"] {
            let root = (targetRoot as NSString).appendingPathComponent(searchRoot)
            var plistPaths: [String] = []
            try collectPlists(root, into: &plistPaths, fm: fileManager)
            for path in plistPaths {
                try token?.check()
                let data = try? Data(contentsOf: URL(fileURLWithPath: path))
                guard let data = data,
                      data.range(of: Data(sourcePrefix.utf8)) != nil else { continue }
                let rawRelative = String(path.dropFirst(targetRoot.count + 1))
                guard let relative = MigrationPathMath.normalizeRelativePath(rawRelative),
                      seenRelative.insert(relative).inserted else { continue }
                findings.append(Finding(
                    id: UUID(),
                    plistRelativePath: relative,
                    oldPrefix: sourcePrefix,
                    newPrefix: targetRoot,
                    occurrenceCount: occurrenceCount(of: sourcePrefix, in: data)
                ))
            }
        }
        return findings.sorted { $0.plistRelativePath < $1.plistRelativePath }
    }

    // MARK: - Apply

    /// Rewrites approved files, replacing the old container prefix with the
    /// target's. Each write goes through BackupCenter's verified writer so a
    /// version snapshot exists before the bytes change.
    static func apply(_ findings: [Finding],
                      targetContainerPath: String,
                      token: CancellationToken? = nil,
                      fileManager: FileManager = .default) throws {
        let rootPath = MigrationPathMath.canonicalContainerPath(targetContainerPath)
        let rootFD = try MigrationDirFD.openRoot(rootPath)
        defer { close(rootFD) }
        var appliedPaths = Set<String>()
        for finding in findings {
            try token?.check()
            guard let relative = MigrationPathMath.normalizeRelativePath(finding.plistRelativePath),
                  appliedPaths.insert(relative).inserted else { continue }
            let parentRel = (relative as NSString).deletingLastPathComponent
            let parentFD = try MigrationDirFD.openDirectoryFD(rootFD: rootFD, relativePath: parentRel)
            defer { close(parentFD) }
            guard let st = MigrationDirFD.lstatAt(parentFD, (relative as NSString).lastPathComponent),
                  (st.st_mode & S_IFMT) != S_IFLNK else {
                throw AuditError.symlinkRejected(relative)
            }
            let fullPath = (rootPath as NSString).appendingPathComponent(relative)
            guard var data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)) else {
                throw AuditError.plistUnreadable(relative)
            }
            let oldBytes = Data(finding.oldPrefix.utf8)
            let newBytes = Data(finding.newPrefix.utf8)
            data = replacing(oldBytes, with: newBytes, in: data)
            try VerifiedFileWriter.write(data, to: URL(fileURLWithPath: fullPath),
                                         feature: .migration, reason: "rename-audit")
        }
        if !findings.isEmpty {
            ActivityHistory.log(.write, feature: "rename-audit",
                                "\(findings.count) plist files path-renamed")
        }
    }

    // MARK: - Primitives

    private static func collectPlists(_ root: String, into result: inout [String], fm: FileManager) throws {
        var stack: [(String, Int)] = [(root, 0)]
        while let (dir, depth) = stack.popLast() {
            var dirStat = stat()
            guard lstat(dir, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else { continue }
            guard depth < 128 else { continue }
            let names = (try? fm.contentsOfDirectory(atPath: dir))?.sorted() ?? []
            for name in names {
                let full = (dir as NSString).appendingPathComponent(name)
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let kind = st.st_mode & S_IFMT
                if kind == S_IFDIR {
                    stack.append((full, depth + 1))
                } else if kind == S_IFREG, name.hasSuffix(".plist") {
                    result.append(full)
                }
            }
        }
    }

    private static func occurrenceCount(of needle: String, in data: Data) -> Int {
        let bytes = Data(needle.utf8)
        guard !bytes.isEmpty else { return 0 }
        var count = 0
        var searchRange = data.startIndex..<data.endIndex
        while let found = data.range(of: bytes, options: [], in: searchRange) {
            count += 1
            searchRange = found.upperBound..<data.endIndex
        }
        return count
    }

    private static func replacing(_ old: Data, with new: Data, in source: Data) -> Data {
        guard !old.isEmpty else { return source }
        var result = Data()
        var searchRange = source.startIndex..<source.endIndex
        var cursor = source.startIndex
        while let found = source.range(of: old, options: [], in: searchRange) {
            result.append(source[cursor..<found.lowerBound])
            result.append(new)
            cursor = found.upperBound
            searchRange = found.upperBound..<source.endIndex
        }
        result.append(source[cursor..<source.endIndex])
        return result
    }
}
