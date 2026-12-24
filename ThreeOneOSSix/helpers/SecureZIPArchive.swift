import Foundation
import CoreFoundation
import Darwin

@_silgen_name("wallpaper_zip_extract_entry")
private func wallpaperZIPExtractEntry(
    _ archivePath: UnsafePointer<CChar>,
    _ dataOffset: UInt64,
    _ compressedSize: UInt64,
    _ compressionMethod: UInt16,
    _ destinationPath: UnsafePointer<CChar>,
    _ expectedSize: UInt64,
    _ expectedCRC32: UInt32
) -> Int32

struct SecureZIPExtraction: Equatable {
    let fileCount: Int
    let expandedBytes: Int64
}

enum SecureZIPArchive {
    private static let localHeaderSignature: UInt32 = 0x0403_4b50
    private static let centralHeaderSignature: UInt32 = 0x0201_4b50
    private static let endSignature: UInt32 = 0x0605_4b50
    private static let maximumPathComponents = 128
    private static let maximumRelativePathBytes = 1024
    private static let maximumCompressionRatio: UInt64 = 200
    private static let compressionRatioMinimumBytes: UInt64 = 50 * 1024 * 1024

    struct Limits: Equatable {
        let maximumArchiveBytes: Int64
        let maximumExpandedBytes: Int64
        let maximumEntryBytes: Int64
        let maximumEntryCount: Int

        static let wallpaper = Limits(
            maximumArchiveBytes: WallpaperLabLimits.maximumArchiveBytes,
            maximumExpandedBytes: WallpaperLabLimits.maximumExpandedBytes,
            maximumEntryBytes: WallpaperLabLimits.maximumEntryBytes,
            maximumEntryCount: WallpaperLabLimits.maximumEntryCount
        )

        /// Full app-data backups routinely exceed wallpaper-package limits;
        /// keep strict streaming, ratio and path checks with wider byte caps.
        static let fullBackup = Limits(
            maximumArchiveBytes: 16 * 1_024 * 1_024 * 1_024,
            maximumExpandedBytes: 32 * 1_024 * 1_024 * 1_024,
            maximumEntryBytes: 8 * 1_024 * 1_024 * 1_024,
            maximumEntryCount: 200_000
        )
    }

    static func extract(
        archiveURL: URL,
        destinationURL: URL,
        fileManager: FileManager = .default,
        token: CancellationToken? = nil,
        limits: Limits = .wallpaper
    ) throws -> SecureZIPExtraction {
        guard archiveURL.isFileURL,
              fileManager.fileExists(atPath: archiveURL.path) else {
            throw WallpaperLabError.unsupportedPackage
        }
        let archiveValues = try archiveURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        )
        guard archiveValues.isRegularFile == true,
              archiveValues.isSymbolicLink != true else {
            throw WallpaperLabError.symbolicLinkUnsupported
        }
        let archiveSize = Int64(archiveValues.fileSize ?? 0)
        guard archiveSize >= 22,
              archiveSize <= limits.maximumArchiveBytes else {
            throw WallpaperLabError.packageTooLarge
        }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw WallpaperLabError.unsafeArchive
        }

        let handle = try FileHandle(forReadingFrom: archiveURL)
        defer { try? handle.close() }
        let entries = try readEntries(handle: handle, archiveSize: UInt64(archiveSize), limits: limits)
        let expandedBytes = entries.reduce(UInt64(0)) { $0 + $1.uncompressedSize }
        guard entries.count <= limits.maximumEntryCount,
              expandedBytes <= UInt64(limits.maximumExpandedBytes) else {
            throw WallpaperLabError.packageTooLarge
        }

        // Extract into a private sibling staging directory first so a failed
        // or cancelled extraction never exposes a partial tree at destination.
        let parentDirectory = destinationURL.deletingLastPathComponent().standardizedFileURL
        try fileManager.createDirectory(
            at: parentDirectory,
            withIntermediateDirectories: true
        )
        if let attrs = try? fileManager.attributesOfFileSystem(forPath: parentDirectory.path),
           let freeBytes = (attrs[.systemFreeSize] as? NSNumber)?.int64Value {
            let expandedTotal = Int64(expandedBytes)
            let reserve = max(Int64(64 * 1_024 * 1_024), expandedTotal / 20)
            guard freeBytes >= expandedTotal + reserve else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        let stagingURL = parentDirectory.appendingPathComponent(
            ".import-staging-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: false)
        try? fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: stagingURL.path)
        defer { try? fileManager.removeItem(at: stagingURL) }

        do {
            for entry in entries {
                guard token?.isCancelled != true else {
                    throw WallpaperLabError.unsafeArchive
                }
                let targetURL = try destination(
                    for: entry.pathComponents,
                    root: stagingURL,
                    isDirectory: entry.isDirectory
                )
                if entry.isDirectory {
                    try fileManager.createDirectory(
                        at: targetURL,
                        withIntermediateDirectories: true
                    )
                    continue
                }
                try fileManager.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let status = archiveURL.path.withCString { archivePath in
                    targetURL.path.withCString { destinationPath in
                        wallpaperZIPExtractEntry(
                            archivePath,
                            entry.dataOffset,
                            entry.compressedSize,
                            entry.compressionMethod,
                            destinationPath,
                            entry.uncompressedSize,
                            entry.crc32
                        )
                    }
                }
                guard status == 0 else { throw WallpaperLabError.unsafeArchive }
            }
            guard token?.isCancelled != true else {
                throw WallpaperLabError.unsafeArchive
            }
            guard !lstatExists(destinationURL.path) else {
                throw WallpaperLabError.unsafeArchive
            }
            // One-time atomic publish via RENAME_EXCL.
            let published = stagingURL.path.withCString { src in
                destinationURL.path.withCString { dst in
                    renamex_np(src, dst, UInt32(RENAME_EXCL))
                }
            }
            if published != 0 {
                guard errno == ENOTSUP || errno == EINVAL else {
                    throw WallpaperLabError.unsafeArchive
                }
                guard rename(stagingURL.path, destinationURL.path) == 0,
                      lstatExists(destinationURL.path) else {
                    throw WallpaperLabError.unsafeArchive
                }
            }
            try? fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: destinationURL.path)
        } catch let error as WallpaperLabError {
            throw error
        } catch {
            throw WallpaperLabError.unsafeArchive
        }

        return SecureZIPExtraction(
            fileCount: entries.filter { !$0.isDirectory }.count,
            expandedBytes: Int64(expandedBytes)
        )
    }

    private static func readEntries(
        handle: FileHandle,
        archiveSize: UInt64,
        limits: Limits
    ) throws -> [Entry] {
        let tailSize = min(archiveSize, 65_557)
        let tailOffset = archiveSize - tailSize
        let tail = try read(handle: handle, offset: tailOffset, count: Int(tailSize))
        // CR-05: scan every EOCD candidate in the tail; only candidates whose
        // comment runs to exact EOF AND whose central directory matches the
        // record area are consistent. 0 consistent -> invalid; >1 -> ambiguous.
        var consistent: [(offset: Int, diskNumber: UInt16, centralDisk: UInt16, diskEntries: UInt16, entryCount: UInt16, centralSize: UInt32, centralOffset: UInt32)] = []
        if tail.count >= 22 {
            for index in 0...(tail.count - 22) where u32(tail, index) == endSignature {
                guard let candidate = validatedEOCDCandidate(
                    tail: tail,
                    relativeOffset: index,
                    archiveSize: archiveSize,
                    handle: handle,
                    limits: limits
                ) else { continue }
                consistent.append(candidate)
            }
        }
        guard consistent.count == 1, let first = consistent.first else {
            throw WallpaperLabError.unsafeArchive
        }
        let diskNumber = first.diskNumber
        let centralDisk = first.centralDisk
        let diskEntries = first.diskEntries
        let entryCount = first.entryCount
        let centralSize = first.centralSize
        let centralOffset = first.centralOffset
        guard diskNumber == 0,
              centralDisk == 0,
              diskEntries == entryCount,
              Int(entryCount) <= limits.maximumEntryCount else {
            throw WallpaperLabError.unsafeArchive
        }

        var entries: [Entry] = []
        var seenPaths = Set<String>()
        var cursor = UInt64(centralOffset)
        let centralEnd = cursor + UInt64(centralSize)
        var totalExpanded: UInt64 = 0

        for _ in 0..<Int(entryCount) {
            let header = try read(handle: handle, offset: cursor, count: 46)
            guard u32(header, 0) == centralHeaderSignature else {
                throw WallpaperLabError.unsafeArchive
            }
            let flags = u16(header, 8)
            let method = u16(header, 10)
            let checksum = u32(header, 16)
            let compressedSize = u32(header, 20)
            let uncompressedSize = u32(header, 24)
            let nameLength = Int(u16(header, 28))
            let extraLength = Int(u16(header, 30))
            let commentLength = Int(u16(header, 32))
            let diskStart = u16(header, 34)
            let externalAttributes = u32(header, 38)
            let localOffset = u32(header, 42)
            let ratioSuspect = UInt64(uncompressedSize) > compressionRatioMinimumBytes
                && (compressedSize == 0
                    || UInt64(uncompressedSize) / UInt64(compressedSize) > maximumCompressionRatio)
            let variableCount = nameLength + extraLength + commentLength
            if nameLength == 0 {
                log("wallpaper: zip entry has an empty name")
            }
            if flags & 0x0001 != 0 {
                log("wallpaper: zip entry is encrypted")
            }
            if method != 0 && method != 8 {
                log("wallpaper: zip unsupported compression method=\(method)")
            }
            if UInt64(uncompressedSize) > UInt64(limits.maximumEntryBytes) {
                log("wallpaper: zip entry too large bytes=\(uncompressedSize)")
            }
            guard !ratioSuspect,
                  nameLength > 0,
                  nameLength <= maximumRelativePathBytes,
                  nameLength <= WallpaperLabLimits.maximumPathBytes,
                  cursor + 46 + UInt64(variableCount) <= centralEnd,
                  flags & 0x0001 == 0,
                  method == 0 || method == 8,
                  diskStart == 0,
                  compressedSize != 0xffff_ffff,
                  uncompressedSize != 0xffff_ffff,
                  localOffset != 0xffff_ffff,
                  UInt64(uncompressedSize) <= UInt64(limits.maximumEntryBytes) else {
                throw WallpaperLabError.unsafeArchive
            }

            let nameData = try read(handle: handle, offset: cursor + 46, count: nameLength)
            guard let rawName = decodeEntryName(nameData) else {
                log("wallpaper: zip entry name decode failed")
                throw WallpaperLabError.unsafeArchive
            }
            let mode = UInt16((externalAttributes >> 16) & 0xffff)
            let fileType = mode & 0o170000
            guard fileType != 0o120000 else {
                throw WallpaperLabError.symbolicLinkUnsupported
            }
            let nameIsDirectory = rawName.hasSuffix("/")
            guard fileType == 0 || fileType == 0o100000 || fileType == 0o040000 else {
                throw WallpaperLabError.unsafeArchive
            }
            let isDirectory = nameIsDirectory || fileType == 0o040000
            guard isDirectory || fileType != 0o040000 else {
                throw WallpaperLabError.unsafeArchive
            }
            let components = try safeComponents(rawName, isDirectory: isDirectory)
            let normalized = components.joined(separator: "/").lowercased()
            if !seenPaths.insert(normalized).inserted {
                // Some Windows/Chinese ZIPs repeat the directory entry. Ignore
                // a duplicate directory, but still reject duplicate files.
                if isDirectory {
                    cursor += 46 + UInt64(variableCount)
                    continue
                }
                log("wallpaper: zip duplicate file entry \(normalized)")
                throw WallpaperLabError.unsafeArchive
            }
            totalExpanded += UInt64(uncompressedSize)
            guard totalExpanded <= UInt64(limits.maximumExpandedBytes) else {
                throw WallpaperLabError.packageTooLarge
            }

            let localHeader = try read(handle: handle, offset: UInt64(localOffset), count: 30)
            guard u32(localHeader, 0) == localHeaderSignature,
                  u16(localHeader, 6) & 0x0001 == 0,
                  u16(localHeader, 8) == method else {
                throw WallpaperLabError.unsafeArchive
            }
            let localNameLength = UInt64(u16(localHeader, 26))
            let localExtraLength = UInt64(u16(localHeader, 28))
            let dataOffset = UInt64(localOffset) + 30 + localNameLength + localExtraLength
            guard dataOffset <= UInt64(centralOffset),
                  UInt64(compressedSize) <= UInt64(centralOffset) - dataOffset else {
                throw WallpaperLabError.unsafeArchive
            }

            entries.append(
                Entry(
                    pathComponents: components,
                    isDirectory: isDirectory,
                    compressionMethod: method,
                    crc32: checksum,
                    compressedSize: UInt64(compressedSize),
                    uncompressedSize: UInt64(uncompressedSize),
                    dataOffset: dataOffset
                )
            )
            cursor += 46 + UInt64(variableCount)
        }
        guard cursor == centralEnd else { throw WallpaperLabError.unsafeArchive }
        return entries
    }

    private static func safeComponents(
        _ rawName: String,
        isDirectory: Bool
    ) throws -> [String] {
        // Windows-created ZIPs use backslashes. Normalize them to the ZIP
        // separator instead of rejecting the whole package; `..` components
        // are still rejected below and the destination stays inside the root.
        let normalizedName = rawName.replacingOccurrences(of: "\\", with: "/")
        guard !normalizedName.isEmpty,
              !normalizedName.hasPrefix("/"),
              !normalizedName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              normalizedName.utf8.count <= maximumRelativePathBytes,
              normalizedName.utf8.count <= WallpaperLabLimits.maximumPathBytes else {
            throw WallpaperLabError.unsafeArchive
        }
        var components = normalizedName.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if isDirectory, components.last == "" { components.removeLast() }
        guard !components.isEmpty,
              components.count <= maximumPathComponents,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw WallpaperLabError.unsafeArchive
        }
        return components
    }

    private static let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )

    /// Windows/Chinese ZIP tools often omit the UTF-8 flag and store names in
    /// GB18030. Try UTF-8 first, then GB18030, then a byte-preserving fallback.
    private static func decodeEntryName(_ data: Data) -> String? {
        if let name = String(data: data, encoding: .utf8) { return name }
        if let name = String(data: data, encoding: gb18030Encoding) {
            log("wallpaper: zip entry name decoded as GB18030")
            return name
        }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func destination(
        for components: [String],
        root: URL,
        isDirectory: Bool
    ) throws -> URL {
        var result = root
        for (index, component) in components.enumerated() {
            result.appendPathComponent(
                component,
                isDirectory: isDirectory && index == components.count - 1
            )
        }
        guard WallpaperLayoutScanner.isContained(result, in: root) else {
            throw WallpaperLabError.unsafeArchive
        }
        return result
    }

    private static func read(
        handle: FileHandle,
        offset: UInt64,
        count: Int
    ) throws -> Data {
        guard count >= 0 else { throw WallpaperLabError.unsafeArchive }
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw WallpaperLabError.unsafeArchive
        }
        return data
    }

    private static func lstatExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func validatedEOCDCandidate(
        tail: Data,
        relativeOffset: Int,
        archiveSize: UInt64,
        handle: FileHandle,
        limits: Limits
    ) -> (offset: Int, diskNumber: UInt16, centralDisk: UInt16, diskEntries: UInt16, entryCount: UInt16, centralSize: UInt32, centralOffset: UInt32)? {
        guard relativeOffset >= 0, relativeOffset + 22 <= tail.count else { return nil }
        let end = tail.subdata(in: relativeOffset..<(relativeOffset + 22))
        let diskNumber = u16(end, 4)
        let centralDisk = u16(end, 6)
        let diskEntries = u16(end, 8)
        let entryCount = u16(end, 10)
        let centralSize = u32(end, 12)
        let centralOffset = u32(end, 16)
        let commentLength = u16(end, 20)
        let tailOffset = archiveSize - UInt64(tail.count)
        let endOffset = tailOffset + UInt64(relativeOffset)

        guard diskNumber == 0,
              centralDisk == 0,
              diskEntries == entryCount,
              entryCount != 0xffff,
              centralSize != 0xffff_ffff,
              centralOffset != 0xffff_ffff,
              Int(entryCount) <= limits.maximumEntryCount,
              relativeOffset + 22 + Int(commentLength) == tail.count,
              UInt64(centralOffset) + UInt64(centralSize) == endOffset else {
            return nil
        }
        if entryCount == 0 {
            guard centralSize == 0 else { return nil }
        } else {
            guard UInt32(entryCount) <= centralSize / 46,
                  let firstCD = try? read(handle: handle, offset: UInt64(centralOffset), count: 4),
                  u32(firstCD, 0) == centralHeaderSignature else { return nil }
        }
        return (relativeOffset, diskNumber, centralDisk, diskEntries, entryCount, centralSize, centralOffset)
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

private struct Entry {
    let pathComponents: [String]
    let isDirectory: Bool
    let compressionMethod: UInt16
    let crc32: UInt32
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let dataOffset: UInt64
}
