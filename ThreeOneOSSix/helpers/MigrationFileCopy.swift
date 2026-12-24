import Foundation
import CryptoKit
import Darwin

/// Single-file write primitives for the migration engine. Payloads land via
/// fd-relative temp creation, clone/stream + SHA-256, fsync, CAS and
/// renameat/renameatx_np — never through an unchecked destination symlink.
enum MigrationFileCopy {

    enum CopyError: Error, Equatable {
        case sourceChanged(String)
        case destinationChanged(String)
        case cloneAndCopyFailed(String)
        case renameFailed(String)
        case swapUnsupported(String)
        case swapFailed(String)
        case destinationSymlinkRejected(String)
    }

    static let partialSuffix = ".3106-partial"

    /// Test-only fault injection for EPERM rename tests (nil in production).
    nonisolated(unsafe) static var overwriteRenameHookForTesting: ((Int32, String, Int32, String) -> Int32)?

    enum CommitOutcome: Equatable {
        case installed
        case keptIdentical
    }

    // MARK: - Clone + stream copy

    @discardableResult
    static func copyToTemp(source: String, tempPath: String,
                           token: CancellationToken?) throws -> String {
        let srcFD = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else {
            throw CopyError.cloneAndCopyFailed("open(source) failed: \(source) errno \(errno)")
        }
        defer { close(srcFD) }
        var srcStat = stat()
        guard fstat(srcFD, &srcStat) == 0, (srcStat.st_mode & S_IFMT) == S_IFREG else {
            throw CopyError.sourceChanged(source)
        }
        let dstFD = open(tempPath, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                         srcStat.st_mode & 0o777)
        guard dstFD >= 0 else {
            throw CopyError.cloneAndCopyFailed("open(temp) failed errno \(errno)")
        }
        defer { close(dstFD) }
        do {
            return try writeOpenDescriptors(srcFD: srcFD, dstFD: dstFD, sourcePath: source, token: token)
        } catch {
            try? FileManager.default.removeItem(atPath: tempPath)
            throw error
        }
    }

    /// Copies from an already-opened source into an owned caller-opened temp
    /// descriptor (O_EXCL, O_NOFOLLOW created relative to a verified dirfd).
    /// Does not close dstFD. Returns the content SHA-256 hex.
    @discardableResult
    static func copyToDescriptor(source: String, destinationFD dstFD: Int32,
                                 expected: MigrationFileRecord?,
                                 token: CancellationToken?) throws -> String {
        let srcFD = open(source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else {
            throw CopyError.cloneAndCopyFailed("open(source) failed: \(source) errno \(errno)")
        }
        defer { close(srcFD) }
        var srcStat = stat()
        guard fstat(srcFD, &srcStat) == 0, (srcStat.st_mode & S_IFMT) == S_IFREG else {
            throw CopyError.sourceChanged(source)
        }
        if let expected {
            let srcMtimeSec = Int64(srcStat.st_mtimespec.tv_sec)
            guard UInt64(srcStat.st_ino) == expected.inode,
                  UInt64(srcStat.st_dev) == expected.device,
                  Int64(srcStat.st_size) == expected.byteCount,
                  srcMtimeSec == Int64(expected.modifiedAt.timeIntervalSince1970) else {
                throw CopyError.sourceChanged(source)
            }
        }
        return try writeOpenDescriptors(srcFD: srcFD, dstFD: dstFD, sourcePath: source,
                                        sourceStat: srcStat, token: token)
    }

    private static func writeOpenDescriptors(srcFD: Int32, dstFD: Int32, sourcePath: String,
                                             sourceStat: stat? = nil,
                                             token: CancellationToken?) throws -> String {
        var st = sourceStat ?? stat()
        if sourceStat == nil { fstat(srcFD, &st) }
        var hasher = SHA256()
        let canClone = fcopyfile(srcFD, dstFD, nil, copyfile_flags_t(COPYFILE_DATA)) == 0
        if canClone {
            guard fsync(dstFD) == 0,
                  lseek(dstFD, 0, SEEK_SET) >= 0 else {
                throw CopyError.cloneAndCopyFailed("fsync/lseek clone failed errno \(errno)")
            }
            try hashInto(hasher: &hasher, fd: dstFD, token: token)
        } else {
            // Reset partial clone state before streaming fallback.
            guard lseek(srcFD, 0, SEEK_SET) >= 0,
                  ftruncate(dstFD, 0) == 0,
                  lseek(dstFD, 0, SEEK_SET) >= 0 else {
                throw CopyError.cloneAndCopyFailed("reset stream offsets failed errno \(errno)")
            }
            var buffer = [UInt8](repeating: 0, count: 4 * 1_048_576)
            while true {
                try token?.check()
                let n = read(srcFD, &buffer, buffer.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw CopyError.cloneAndCopyFailed("read failed errno \(errno)")
                }
                if n == 0 { break }
                hasher.update(data: Data(buffer[0..<n]))
                var offset = 0
                while offset < n {
                    let w = buffer.withUnsafeBytes { raw in
                        write(dstFD, raw.baseAddress!.advanced(by: offset), n - offset)
                    }
                    if w < 0 {
                        if errno == EINTR { continue }
                        throw CopyError.cloneAndCopyFailed("write failed errno \(errno)")
                    }
                    offset += w
                }
            }
        }

        // Preserve POSIX permission bits (including AppGroup group write bits).
        _ = fchmod(dstFD, st.st_mode & 0o777)
        copyNonSystemXattrs(fromFD: srcFD, toFD: dstFD)
        guard fsync(dstFD) == 0 else {
            throw CopyError.cloneAndCopyFailed("fsync failed errno \(errno)")
        }
        var writtenStat = stat()
        guard fstat(dstFD, &writtenStat) == 0,
              writtenStat.st_size == st.st_size else {
            throw CopyError.cloneAndCopyFailed("size verification failed after write")
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Commit

    static func commitTemp(tempPath: String, destination: String,
                           expected: MigrationFileRecord?, token: CancellationToken?) throws {
        try token?.check()
        if let existing = lstatPoint(destination), (existing.st_mode & S_IFMT) == S_IFLNK {
            unlink(tempPath)
            throw CopyError.destinationSymlinkRejected(destination)
        }
        if let expected = expected {
            guard let st = lstatPoint(destination) else {
                try? FileManager.default.removeItem(atPath: tempPath)
                throw CopyError.destinationChanged(destination)
            }
            let nowMtime = TimeInterval(st.st_mtimespec.tv_sec)
            if UInt64(st.st_ino) != expected.inode ||
                UInt64(st.st_dev) != expected.device ||
                nowMtime != expected.modifiedAt.timeIntervalSince1970 {
                try? FileManager.default.removeItem(atPath: tempPath)
                throw CopyError.destinationChanged(destination)
            }
            if rename(tempPath, destination) != 0 {
                let err = errno
                if err == EPERM || err == EACCES {
                    if contentsIdenticalNoFollow(tempPath, destination) {
                        unlink(tempPath)
                        return
                    }
                    // Build 35 keepIdentical=false: leave BOTH originals and
                    // the temp staging file untouched for resume/inspection.
                    throw CopyError.renameFailed("errno \(err), destination differs; temp preserved")
                }
                try? FileManager.default.removeItem(atPath: tempPath)
                throw CopyError.renameFailed("errno \(err)")
            }
        } else {
            if renamex_np(tempPath, destination, UInt32(RENAME_EXCL)) != 0 {
                let err = errno
                try? FileManager.default.removeItem(atPath: tempPath)
                if err == EEXIST { throw CopyError.destinationChanged(destination) }
                throw CopyError.renameFailed("errno \(err)")
            }
        }
    }

    /// dirfd-relative commit. On keepIdentical success removes the temp and
    /// returns `.keptIdentical`; on EPERM with differing content leaves temp
    /// and destination intact and throws. Destination symlinks are refused.
    @discardableResult
    static func commitTempInDirectory(directoryFD: Int32, tempName: String,
                                      destinationName: String,
                                      displayPath: String,
                                      expected: MigrationFileRecord?,
                                      token: CancellationToken?) throws -> CommitOutcome {
        try token?.check()
        if let existing = MigrationDirFD.lstatAt(directoryFD, destinationName) {
            guard (existing.st_mode & S_IFMT) != S_IFLNK else {
                unlinkat(directoryFD, tempName, 0)
                throw CopyError.destinationSymlinkRejected(displayPath)
            }
        }

        if let expected = expected {
            guard let st = MigrationDirFD.lstatAt(directoryFD, destinationName) else {
                unlinkat(directoryFD, tempName, 0)
                throw CopyError.destinationChanged(displayPath)
            }
            let nowMtime = TimeInterval(st.st_mtimespec.tv_sec)
            if UInt64(st.st_ino) != expected.inode ||
                UInt64(st.st_dev) != expected.device ||
                nowMtime != expected.modifiedAt.timeIntervalSince1970 {
                unlinkat(directoryFD, tempName, 0)
                throw CopyError.destinationChanged(displayPath)
            }

            let rc: Int32
            if let hook = overwriteRenameHookForTesting {
                rc = hook(directoryFD, tempName, directoryFD, destinationName)
            } else {
                rc = renameat(directoryFD, tempName, directoryFD, destinationName)
            }
            guard rc == 0 else {
                let err = errno
                if err == EPERM || err == EACCES {
                    if directoryEntriesIdentical(directoryFD, tempName, destinationName) {
                        unlinkat(directoryFD, tempName, 0)
                        return .keptIdentical
                    }
                    throw CopyError.renameFailed("errno \(err), content differs; resumable temp kept")
                }
                unlinkat(directoryFD, tempName, 0)
                throw CopyError.renameFailed("errno \(err)")
            }
            return .installed
        }

        if renameatx_np(directoryFD, tempName, directoryFD, destinationName,
                        UInt32(RENAME_EXCL)) != 0 {
            let err = errno
            unlinkat(directoryFD, tempName, 0)
            if err == EEXIST { throw CopyError.destinationChanged(displayPath) }
            throw CopyError.renameFailed("errno \(err)")
        }
        return .installed
    }

    /// Atomically swaps two paths. Never degrades to copy.
    static func swapPaths(_ pathA: String, _ pathB: String) throws {
        // Refuse to swap through a symlink mapping root.
        guard let stA = lstatPoint(pathA), (stA.st_mode & S_IFMT) != S_IFLNK,
              let stB = lstatPoint(pathB), (stB.st_mode & S_IFMT) != S_IFLNK else {
            throw CopyError.swapFailed("source or target mapping root is a symlink or missing")
        }
        let result = renamex_np(pathA, pathB, UInt32(RENAME_SWAP))
        if result == 0 { return }
        let err = errno
        switch err {
        case ENOTSUP, EXDEV, EINVAL:
            throw CopyError.swapUnsupported("errno \(err) — volume cannot RENAME_SWAP")
        default:
            throw CopyError.swapFailed("errno \(err)")
        }
    }

    // MARK: - Hash / attribute helpers

    private static func directoryEntriesIdentical(_ dirFD: Int32,
                                                  _ nameA: String, _ nameB: String) -> Bool {
        let fdA = openat(dirFD, nameA, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fdA >= 0 else { return false }
        defer { close(fdA) }
        let fdB = openat(dirFD, nameB, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fdB >= 0 else { return false }
        defer { close(fdB) }
        return descriptorsIdentical(fdA, fdB)
    }

    private static func contentsIdenticalNoFollow(_ pathA: String, _ pathB: String) -> Bool {
        let fdA = open(pathA, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fdA >= 0 else { return false }
        defer { close(fdA) }
        let fdB = open(pathB, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fdB >= 0 else { return false }
        defer { close(fdB) }
        return descriptorsIdentical(fdA, fdB)
    }

    /// Streaming SHA-256 equality over two regular-file descriptors.
    /// Same (dev, ino) short-circuits true; never follows symlinks.
    static func descriptorsIdentical(_ fdA: Int32, _ fdB: Int32) -> Bool {
        var a = stat(), b = stat()
        guard fstat(fdA, &a) == 0, fstat(fdB, &b) == 0,
              (a.st_mode & S_IFMT) == S_IFREG, (b.st_mode & S_IFMT) == S_IFREG else {
            return false
        }
        if a.st_dev == b.st_dev && a.st_ino == b.st_ino { return true }
        guard a.st_size == b.st_size, lseek(fdA, 0, SEEK_SET) >= 0,
              lseek(fdB, 0, SEEK_SET) >= 0 else { return false }
        guard let hashA = hashOfOpenFileDescriptor(fdA),
              let hashB = hashOfOpenFileDescriptor(fdB) else { return false }
        return hashA == hashB
    }

    static func hashOfOpenFileDescriptor(_ fd: Int32) -> String? {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            hasher.update(data: Data(buffer[0..<n]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func copyNonSystemXattrs(fromFD srcFD: Int32, toFD dstFD: Int32) {
        let size = flistxattr(srcFD, nil, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= 1_048_576 else { return }
        var listBuffer = [UInt8](repeating: 0, count: size)
        let actual = listBuffer.withUnsafeMutableBytes {
            flistxattr(srcFD, $0.baseAddress, $0.count, XATTR_NOFOLLOW)
        }
        guard actual > 0 else { return }
        var names: [String] = []
        var current: [UInt8] = []
        for byte in listBuffer.prefix(actual) {
            if byte == 0 {
                if !current.isEmpty, let name = String(bytes: current, encoding: .utf8) {
                    names.append(name)
                }
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(byte)
            }
        }
        var skipped = 0
        for name in names {
            guard !name.hasPrefix("com.apple.") else { continue }
            let valueSize = fgetxattr(srcFD, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard valueSize >= 0, valueSize <= 1_048_576 else { skipped += 1; continue }
            var value = [UInt8](repeating: 0, count: max(1, valueSize))
            let readCount = value.withUnsafeMutableBytes {
                fgetxattr(srcFD, name, $0.baseAddress, valueSize, 0, XATTR_NOFOLLOW)
            }
            guard readCount == valueSize else { skipped += 1; continue }
            let rc = value.withUnsafeBytes {
                fsetxattr(dstFD, name, $0.baseAddress, valueSize, 0, 0)
            }
            if rc != 0 { skipped += 1 }
        }
        if skipped > 0 {
            log("migration xattr: skipped \(skipped) non-settable attributes")
        }
    }

    private static func hashInto(hasher: inout SHA256, fd: Int32,
                                 token: CancellationToken?) throws {
        var buffer = [UInt8](repeating: 0, count: 1 * 1_048_576)
        while true {
            try token?.check()
            let n = read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw CopyError.cloneAndCopyFailed("hash read failed errno \(errno)")
            }
            if n == 0 { break }
            hasher.update(data: Data(buffer[0..<n]))
        }
    }

    private static func lstatPoint(_ path: String) -> stat? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st
    }
}
