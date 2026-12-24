import Foundation
import Darwin

/// fd-relative directory traversal helpers. Every directory is opened with
/// O_DIRECTORY | O_NOFOLLOW relative to an already-verified parent dirfd, so
/// no operation can traverse a symlink ancestor outside the container root.
enum MigrationDirFD {
    static func openRoot(_ root: String) throws -> Int32 {
        let canonical = MigrationPathMath.canonicalContainerPath(root)
        var before = stat()
        guard lstat(canonical, &before) == 0,
              (before.st_mode & S_IFMT) == S_IFDIR else {
            throw EngineError.targetSymlinkRejected(canonical)
        }
        let fd = open(canonical, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw EngineError.targetSymlinkRejected(canonical) }
        var after = stat()
        guard fstat(fd, &after) == 0, (after.st_mode & S_IFMT) == S_IFDIR,
              after.st_dev == before.st_dev, after.st_ino == before.st_ino else {
            close(fd)
            throw EngineError.targetSymlinkRejected(canonical)
        }
        return fd
    }

    /// Returns an owned directory fd. Caller closes it. All ancestors between
    /// rootFD and relativePath must be real non-symlink directories.
    static func openDirectoryFD(rootFD: Int32, relativePath: String,
                                create: Bool = false, mode: mode_t = 0o755) throws -> Int32 {
        guard let normalized = MigrationPathMath.normalizeRelativePath(relativePath, allowEmpty: true) else {
            throw EngineError.invalidRelativePath(relativePath)
        }
        var current = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else {
            throw EngineError.containerUnavailable("openat root failed errno \(errno)")
        }
        guard !normalized.isEmpty else { return current }

        for component in normalized.split(separator: "/").map(String.init) {
            var next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let openErr = errno
                if openErr == ENOENT && create {
                    if mkdirat(current, component, mode) != 0 && errno != EEXIST {
                        let mkdirErr = errno
                        close(current)
                        throw EngineError.containerUnavailable("mkdirat \(component) errno \(mkdirErr)")
                    }
                    next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }
            guard next >= 0 else {
                let err = errno
                close(current)
                if err == ELOOP || err == ENOTDIR {
                    throw EngineError.targetSymlinkRejected("\(rootDisplayPath(rootFD))/\(normalized)")
                }
                throw EngineError.containerUnavailable("openat \(component) errno \(err)")
            }
            var childStat = stat()
            guard fstat(next, &childStat) == 0, (childStat.st_mode & S_IFMT) == S_IFDIR else {
                close(next)
                close(current)
                throw EngineError.targetSymlinkRejected("\(normalized)/\(component)")
            }
            close(current)
            current = next
        }
        return current
    }

    /// Probes a directory without following symlinks. nil = genuinely absent;
    /// symlink / non-directory ancestors throw instead of returning nil.
    static func openExistingDirectoryFD(rootFD: Int32, relativePath: String) throws -> Int32? {
        guard let normalized = MigrationPathMath.normalizeRelativePath(relativePath, allowEmpty: true) else {
            throw EngineError.invalidRelativePath(relativePath)
        }
        var current = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { return nil }
        if normalized.isEmpty { return current }
        for component in normalized.split(separator: "/").map(String.init) {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let err = errno
                close(current)
                if err == ENOENT { return nil }
                if err == ELOOP || err == ENOTDIR {
                    throw EngineError.targetSymlinkRejected("\(normalized)/\(component)")
                }
                throw EngineError.containerUnavailable("openat \(component) errno \(err)")
            }
            close(current)
            current = next
        }
        return current
    }

    static func lstatAt(_ dirFD: Int32, _ name: String) -> stat? {
        var st = stat()
        guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return st
    }

    static func listNames(_ dirFD: Int32) throws -> [String] {
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else {
            throw EngineError.containerUnavailable("dup dirfd failed errno \(errno)")
        }
        guard let stream = fdopendir(dupFD) else {
            close(dupFD)
            throw EngineError.containerUnavailable("fdopendir failed errno \(errno)")
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 {
                    throw EngineError.containerUnavailable("readdir failed errno \(errno)")
                }
                break
            }
            var nameTuple = entry.pointee.d_name
            let name = withUnsafePointer(to: &nameTuple) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 256) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." || name.isEmpty { continue }
            names.append(name)
        }
        return names.sorted()
    }

    static func realPath(_ path: String) -> String? {
        guard let ptr = realpath(path, nil) else { return nil }
        defer { free(ptr) }
        return String(cString: ptr)
    }

    static func isInsideCanonicalRoot(childFullPath: String, rootFullPath: String) -> Bool {
        guard let childReal = realPath(childFullPath),
              let rootReal = realPath(rootFullPath) else { return false }
        return childReal.hasPrefix(rootReal + "/") && childReal != rootReal
    }

    private static func rootDisplayPath(_ fd: Int32) -> String {
        var path = [CChar](repeating: 0, count: 1024)
        // F_GETPATH is Darwin-specific; failure only degrades an error label.
        if fcntl(fd, F_GETPATH, &path) == 0 {
            return String(cString: path)
        }
        return "."
    }
}

/// Tree snapshot for migration prepare. Walks each mapped source tree
/// iteratively with lstat (never follows symlinks) and also provides safe
/// target-side tree enumeration for sweep preflight and cleanup.
enum MigrationTreeScanner {

    enum ScanError: Error, Equatable {
        case symlinkRejected(String)
        case specialFileRejected(String)
        case scanFailed(String)
    }

    struct ScanResult {
        var files: [MigrationFileRecord] = []
        var totalBytes: Int64 = 0
        var immutableCount: Int = 0
        var immutableSamples: [String] = []
    }

    struct TargetTreeEntry {
        let path: String
        let relativePath: String
        let name: String
        let isDirectory: Bool
        let isSymlink: Bool
        let inode: UInt64
        let device: UInt64
        let mode: UInt32
        let flags: UInt32
    }

    struct TargetTreeResult {
        var entries: [TargetTreeEntry] = []
        var symlinkPaths: [String] = []
    }

    static let maxDepth = 128
    static let maxEntries = 200_000

    private static func isImmutable(_ st: stat) -> Bool {
        let flags = UInt32(st.st_flags)
        let mask = UInt32(SF_IMMUTABLE) | UInt32(UF_IMMUTABLE)
            | UInt32(SF_APPEND) | UInt32(UF_APPEND)
        return (flags & mask) != 0
    }

    /// Walks every mapping root iteratively, emitting container-relative
    /// records in deterministic DFS order. Source symlinks stay rejected.
    static func scan(containerPath: String, mappings: [MigrationMapping],
                     fileManager: FileManager = .default) throws -> ScanResult {
        let canonicalRoot = MigrationPathMath.canonicalContainerPath(containerPath)
        let rootFD = try openRootFD(canonicalRoot)
        close(rootFD)

        var result = ScanResult()
        var seenSourceRoots = Set<String>()
        for mapping in mappings {
            guard let sourceRel = MigrationPathMath.normalizeRelativePath(
                mapping.sourceRelativePath, allowEmpty: true
            ) else {
                throw ScanError.scanFailed("invalid mapping source: \(mapping.sourceRelativePath)")
            }
            guard seenSourceRoots.insert(sourceRel).inserted else { continue }
            let root = sourceRel.isEmpty
                ? canonicalRoot
                : (canonicalRoot as NSString).appendingPathComponent(sourceRel)
            guard let rootStat = lstatPoint(root) else {
                if errno == ENOENT { continue }
                continue // vanished between selection and prepare
            }
            if (rootStat.st_mode & S_IFMT) == S_IFLNK {
                throw ScanError.symlinkRejected(sourceRel)
            }
            if (rootStat.st_mode & S_IFMT) == S_IFDIR {
                try appendStat(rootStat, relative: sourceRel, into: &result)
                try walkIterative(directory: root, relativePrefix: sourceRel,
                                  into: &result, fileManager: fileManager)
            } else if (rootStat.st_mode & S_IFMT) == S_IFREG {
                try appendStat(rootStat, relative: sourceRel, into: &result)
            } else {
                throw ScanError.specialFileRejected(root)
            }
        }
        result.totalBytes = result.files.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.byteCount) }
        return result
    }

    private struct WalkFrame {
        let directory: String
        let relativePrefix: String
        let names: [String]
        var index: Int
        let depth: Int
    }

    private static func walkIterative(directory: String, relativePrefix: String,
                                      into result: inout ScanResult,
                                      fileManager: FileManager) throws {
        let rootNames = try sortedNames(directory, fileManager: fileManager)
        var stack = [WalkFrame(directory: directory, relativePrefix: relativePrefix,
                              names: rootNames, index: 0, depth: 0)]
        while !stack.isEmpty {
            let lastIndex = stack.count - 1
            if stack[lastIndex].index >= stack[lastIndex].names.count {
                stack.removeLast()
                continue
            }
            let frame = stack[lastIndex]
            let name = frame.names[frame.index]
            stack[lastIndex].index += 1

            try autoreleasepool {
                let fullPath = (frame.directory as NSString).appendingPathComponent(name)
                let relative = frame.relativePrefix.isEmpty
                    ? name : frame.relativePrefix + "/" + name
                guard let st = lstatPoint(fullPath) else {
                    throw ScanError.scanFailed("lstat failed: \(fullPath)")
                }
                let kind = st.st_mode & S_IFMT
                if kind == S_IFLNK { throw ScanError.symlinkRejected(relative) }
                guard kind == S_IFDIR || kind == S_IFREG else {
                    throw ScanError.specialFileRejected(fullPath)
                }
                guard frame.depth + 1 <= maxDepth else {
                    throw ScanError.scanFailed("directory depth limit \(maxDepth) exceeded")
                }
                guard result.files.count < maxEntries else {
                    throw EngineError.tooManyEntries(result.files.count + 1)
                }
                try appendStat(st, relative: relative, into: &result)
                if kind == S_IFDIR {
                    let childNames = try sortedNames(fullPath, fileManager: fileManager)
                    stack.append(WalkFrame(directory: fullPath, relativePrefix: relative,
                                          names: childNames, index: 0, depth: frame.depth + 1))
                }
            }
        }
    }

    private static func sortedNames(_ directory: String, fileManager: FileManager) throws -> [String] {
        do {
            return try fileManager.contentsOfDirectory(atPath: directory).sorted()
        } catch {
            throw ScanError.scanFailed("\(directory): \(error.localizedDescription)")
        }
    }

    private static func appendStat(_ st: stat, relative: String, into result: inout ScanResult) throws {
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        if isImmutable(st) {
            result.immutableCount += 1
            if result.immutableSamples.count < 20 {
                result.immutableSamples.append(relative)
            }
        }
        guard result.files.count < maxEntries else {
            throw EngineError.tooManyEntries(result.files.count + 1)
        }
        result.files.append(MigrationFileRecord(
            relativePath: relative,
            isDirectory: isDir,
            byteCount: isDir ? 0 : Int64(st.st_size),
            inode: UInt64(st.st_ino),
            device: UInt64(st.st_dev),
            modifiedAt: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
            sha256: nil,
            mode: UInt32(st.st_mode & 0o777)
        ))
    }

    /// Safe target-side tree enumeration: iterative, lstat/fstatat only,
    /// never descends into symlinks and records symlinks separately.
    static func collectTargetTree(targetContainerRoot: String,
                                  relativeRoot: String) throws -> TargetTreeResult {
        let canonicalRoot = MigrationPathMath.canonicalContainerPath(targetContainerRoot)
        guard let rootRel = MigrationPathMath.normalizeRelativePath(relativeRoot, allowEmpty: true) else {
            throw EngineError.invalidRelativePath(relativeRoot)
        }
        let rootFD = try MigrationDirFD.openRoot(canonicalRoot)
        defer { close(rootFD) }

        guard let mappedFD = try MigrationDirFD.openExistingDirectoryFD(
            rootFD: rootFD, relativePath: rootRel
        ) else {
            return TargetTreeResult() // absent target mapping root
        }
        close(mappedFD)

        var result = TargetTreeResult()
        var stack: [(relativePath: String, depth: Int)] = [(rootRel, 0)]
        while let frame = stack.popLast() {
            try autoreleasepool {
                guard let dirFD = try MigrationDirFD.openExistingDirectoryFD(
                    rootFD: rootFD, relativePath: frame.relativePath
                ) else { return }
                defer { close(dirFD) }
                let names = try MigrationDirFD.listNames(dirFD)
                var childDirs: [(relativePath: String, depth: Int)] = []
                for name in names {
                    guard let st = MigrationDirFD.lstatAt(dirFD, name) else {
                        throw EngineError.containerUnavailable("target lstat failed: \(name)")
                    }
                    let rel = frame.relativePath.isEmpty ? name : frame.relativePath + "/" + name
                    guard let normalizedRel = MigrationPathMath.normalizeRelativePath(rel) else {
                        throw EngineError.invalidRelativePath(rel)
                    }
                    let kind = st.st_mode & S_IFMT
                    let isLink = kind == S_IFLNK
                    let isDir = kind == S_IFDIR && !isLink
                    guard result.entries.count < maxEntries else {
                        throw EngineError.tooManyEntries(result.entries.count + 1)
                    }
                    let fullPath = (canonicalRoot as NSString).appendingPathComponent(normalizedRel)
                    result.entries.append(TargetTreeEntry(
                        path: fullPath, relativePath: normalizedRel, name: name,
                        isDirectory: isDir, isSymlink: isLink,
                        inode: UInt64(st.st_ino), device: UInt64(st.st_dev),
                        mode: UInt32(st.st_mode), flags: UInt32(st.st_flags)
                    ))
                    if isLink {
                        result.symlinkPaths.append(normalizedRel)
                    } else if isDir {
                        guard frame.depth + 1 < maxDepth else {
                            throw EngineError.containerUnavailable("target depth limit exceeded")
                        }
                        childDirs.append((normalizedRel, frame.depth + 1))
                    }
                }
                stack.append(contentsOf: childDirs.reversed())
            }
        }
        return result
    }

    /// Records one entry at an explicitly given container-relative path.
    static func statEntry(_ path: String, relative: String) throws -> MigrationFileRecord {
        guard let st = lstatPoint(path) else {
            throw ScanError.scanFailed("lstat failed: \(path)")
        }
        let kind = st.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else {
            throw ScanError.specialFileRejected(path)
        }
        let isDir = kind == S_IFDIR
        return MigrationFileRecord(
            relativePath: relative,
            isDirectory: isDir,
            byteCount: isDir ? 0 : Int64(st.st_size),
            inode: UInt64(st.st_ino),
            device: UInt64(st.st_dev),
            modifiedAt: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
            sha256: nil,
            mode: UInt32(st.st_mode & 0o777)
        )
    }

    private static func openRootFD(_ path: String) throws -> Int32 {
        try MigrationDirFD.openRoot(path)
    }

    private static func lstatPoint(_ path: String) -> stat? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st
    }

    /// Joins a canonical container root with a safe container-relative path.
    static func joinRoot(_ containerPath: String, _ relative: String) -> String {
        let root = (containerPath as NSString).standardizingPath
        let cleaned = MigrationPathMath.normalizeRelativePath(relative, allowEmpty: true) ?? ""
        guard !cleaned.isEmpty else { return root }
        return (root as NSString).appendingPathComponent(cleaned)
    }

    static func spaceEstimate(bytesToAdd: Int64, largestFile: Int64) -> Int64 {
        bytesToAdd + max(0, largestFile) + 32 * 1_048_576
    }
}
