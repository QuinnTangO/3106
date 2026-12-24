import Foundation
import Darwin

enum ContainerDiscoveryMerger {
    static func canonicalPath(_ rawPath: String) -> String {
        var path = (rawPath as NSString).standardizingPath
        if path == "/var" || path.hasPrefix("/var/") {
            path = "/private" + path
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func merge<Element>(
        enumerated: [Element],
        identified: [Element],
        path: (Element) -> String
    ) -> [Element] {
        var result: [Element] = []
        var indexByPath: [String: Int] = [:]

        for element in enumerated {
            let key = canonicalPath(path(element))
            guard !key.isEmpty, indexByPath[key] == nil else { continue }
            indexByPath[key] = result.count
            result.append(element)
        }

        for element in identified {
            let key = canonicalPath(path(element))
            guard !key.isEmpty else { continue }
            if let index = indexByPath[key] {
                result[index] = element
            } else {
                indexByPath[key] = result.count
                result.append(element)
            }
        }
        return result
    }
}

enum ContainerAccessPolicy {
    /// A tab can start directly at a favorited subdirectory, so `isRoot` is
    /// not a reliable signal that the process already holds a sandbox grant.
    /// Always ensure the container grant on first load.
    static func shouldRequestGrant(isRoot: Bool) -> Bool {
        _ = isRoot
        return true
    }

    static func shouldAttemptMCM(bundleID: String?) -> Bool {
        guard let bundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty else {
            return false
        }
        return UUID(uuidString: bundleID) == nil
    }
}

enum ContainerBundleCandidateResolver {
    static func candidates(
        savedStateNames: [String],
        preferenceFileNames: [String],
        artifactNames: [String] = []
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        func append(_ rawIdentifier: String, allowAppleIdentifier: Bool) {
            let identifier = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidBundleIdentifier(identifier),
                  !identifier.hasPrefix("group."),
                  !identifier.hasPrefix("systemgroup."),
                  (allowAppleIdentifier || !identifier.hasPrefix("com.apple.")),
                  seen.insert(identifier).inserted else {
                return
            }
            result.append(identifier)
        }

        for name in savedStateNames where name.hasSuffix(".savedState") {
            append(String(name.dropLast(".savedState".count)), allowAppleIdentifier: true)
        }

        for name in preferenceFileNames where name.hasSuffix(".plist") {
            append(String(name.dropLast(".plist".count)), allowAppleIdentifier: false)
        }

        for name in artifactNames {
            if name.hasSuffix(".binarycookies") {
                append(String(name.dropLast(".binarycookies".count)), allowAppleIdentifier: true)
            } else if let separator = name.range(of: " - ") {
                append(String(name[..<separator.lowerBound]), allowAppleIdentifier: true)
            } else {
                append(name, allowAppleIdentifier: true)
            }
        }

        return result
    }

    static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.count <= 255,
              value.contains("."),
              !value.contains(".."),
              value.first != ".",
              value.last != "." else {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func confirmedCandidate(
        candidates: [String],
        launchServicesIdentifiers: Set<String>
    ) -> String? {
        candidates.first { launchServicesIdentifiers.contains($0) }
    }
}

enum LaunchServicesCandidateExtractor {
    private static func isIdentifierByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 45, 46, 48...57, 65...90, 95, 97...122:
            return true
        default:
            return false
        }
    }

    static func identifiers(from data: Data, limit: Int = 65_536) -> [String] {
        guard limit > 0, !data.isEmpty else { return [] }

        return data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var result: [String] = []
            var seen = Set<String>()
            var index = 0

            while index < bytes.count, result.count < limit {
                guard isIdentifierByte(bytes[index]) else {
                    index += 1
                    continue
                }

                let start = index
                while index < bytes.count, isIdentifierByte(bytes[index]) {
                    index += 1
                }
                let length = index - start
                guard (3...255).contains(length),
                      let identifier = String(bytes: bytes[start..<index], encoding: .utf8),
                      ContainerBundleCandidateResolver.isValidBundleIdentifier(identifier),
                      !identifier.hasPrefix("group."),
                      !identifier.hasPrefix("systemgroup."),
                      seen.insert(identifier).inserted else {
                    continue
                }
                result.append(identifier)
            }

            return result
        }
    }
}

enum MHAIdentifierCatalog {
    static func identifiers(
        dynamic: [String],
        installed: [String],
        research: [String],
        custom: [String],
        launchServices: [String],
        limit: Int = 65_536
    ) -> [String] {
        guard limit > 0 else { return [] }

        var result: [String] = []
        var seen = Set<String>()
        for source in [dynamic, installed, research, custom, launchServices] {
            for rawIdentifier in source where result.count < limit {
                let identifier = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard ContainerBundleCandidateResolver.isValidBundleIdentifier(identifier),
                      !identifier.hasPrefix("group."),
                      !identifier.hasPrefix("systemgroup."),
                      seen.insert(identifier).inserted else {
                    continue
                }
                result.append(identifier)
            }
            if result.count == limit { break }
        }
        return result
    }
}

enum AppDataCatalogMerger {
    static func merge<Element>(
        identified: [Element],
        fallback: [Element],
        identifier: (Element) -> String,
        path: (Element) -> String
    ) -> [Element] {
        var result: [Element] = []
        var seenIdentifiers = Set<String>()
        var identifiedPaths = Set<String>()

        for element in identified {
            let bundleID = identifier(element)
            let canonicalPath = ContainerDiscoveryMerger.canonicalPath(path(element))
            guard !bundleID.isEmpty,
                  !canonicalPath.isEmpty,
                  seenIdentifiers.insert(bundleID).inserted else {
                continue
            }
            identifiedPaths.insert(canonicalPath)
            result.append(element)
        }

        for element in fallback {
            let bundleID = identifier(element)
            let canonicalPath = ContainerDiscoveryMerger.canonicalPath(path(element))
            guard !bundleID.isEmpty,
                  !canonicalPath.isEmpty,
                  !identifiedPaths.contains(canonicalPath),
                  seenIdentifiers.insert(bundleID).inserted else {
                continue
            }
            result.append(element)
        }
        return result
    }
}

enum ContainerIdentityClass: Equatable {
    case identified
    case unidentified
}

enum ContainerPresentationPolicy {
    /// A UUID bundle id is a filesystem container whose app identity could
    /// not be resolved. It is still real app data and must stay visible; the
    /// UI puts it in the "unidentified" section and disables write actions.
    static func classification(bundleID: String) -> ContainerIdentityClass {
        UUID(uuidString: bundleID) == nil ? .identified : .unidentified
    }

    static func isIdentified(bundleID: String) -> Bool {
        classification(bundleID: bundleID) == .identified
    }
}

enum AppDisplayNamePolicy {
    static func resolve(bundleID: String, candidates: [String?]) -> String {
        let fallback = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        for rawCandidate in candidates {
            guard let rawCandidate else { continue }
            let candidate = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty,
                  candidate.utf8.count <= 256,
                  candidate.rangeOfCharacter(from: .controlCharacters) == nil,
                  candidate.caseInsensitiveCompare(fallback) != .orderedSame,
                  UUID(uuidString: candidate) == nil else {
                continue
            }
            return candidate
        }
        return fallback
    }
}

struct ApplicationBundleMetadata: Equatable {
    let bundleID: String
    let displayName: String
    let version: String
}

enum ApplicationBundleMetadataReader {
    static func metadata(
        from plistData: Data,
        localizedInfo: [String: Any]? = nil
    ) -> ApplicationBundleMetadata? {
        guard let info = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any],
              let rawBundleID = info["CFBundleIdentifier"] as? String else {
            return nil
        }

        let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ContainerBundleCandidateResolver.isValidBundleIdentifier(bundleID) else {
            return nil
        }

        let displayName = AppDisplayNamePolicy.resolve(
            bundleID: bundleID,
            candidates: [
                localizedInfo?["CFBundleDisplayName"] as? String,
                localizedInfo?["CFBundleName"] as? String,
                info["CFBundleDisplayName"] as? String,
                info["CFBundleName"] as? String
            ]
        )
        let version = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ApplicationBundleMetadata(
            bundleID: bundleID,
            displayName: displayName,
            version: version
        )
    }
}

// MARK: - Container manager identity xattr (iOS 27.2+, read-only)

enum ContainerIdentityAttribute {
    /// Parses `com.apple.containermanager.identity` (WQFiles ad71115 format):
    /// UTF-8 text lines (`v: 01`, `schema: 002`, `uuid: …`, `identifier: …`).
    /// Exactly one well-formed, whitespace-free `identifier:` line is required.
    static func parse(xattrData: Data) -> String? {
        guard !xattrData.isEmpty, xattrData.count <= 4096,
              let text = String(data: xattrData, encoding: .utf8) else {
            return nil
        }
        var found: String?
        // Foundation componentsSeparatedBy: splits CRLF too (\r\n is one
        // Swift Character grapheme, so split(separator: "\n") misses it).
        for raw in text.components(separatedBy: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("identifier:") else { continue }
            let value = String(line.dropFirst("identifier:".count))
                .trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty,
                  value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                return nil
            }
            guard found == nil else { return nil }
            found = value
        }
        return found
    }
}

func parseContainerManagerIdentity(xattrData: Data) -> String? {
    ContainerIdentityAttribute.parse(xattrData: xattrData)
}

// MARK: - Pure target-path normalization and collision checks

enum MigrationTargetSafetyPolicy {
    enum Error: Swift.Error, Equatable {
        case invalidRelativePath(String)
        case symlinkRejected(String)
        case outsideRoot(String)
        case fileMissing(String)
        case operationFailed(String)
    }

    static func normalizeRelativePath(_ raw: String, allowEmpty: Bool = false) -> String? {
        guard !raw.contains("\0"), !raw.hasPrefix("/") else { return nil }
        var parts: [String] = []
        for component in raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if component == ".." { return nil }
            if component == "." || component.isEmpty { continue }
            parts.append(component)
        }
        if parts.isEmpty { return allowEmpty ? "" : nil }
        return parts.joined(separator: "/")
    }

    static func canonicalContainerPath(_ raw: String) -> String {
        var path = (raw as NSString).standardizingPath
        if path == "/var" || path.hasPrefix("/var/") {
            path = "/private" + path
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func hasImmutableFlags(_ flags: UInt32) -> Bool {
        let mask = UInt32(SF_IMMUTABLE) | UInt32(UF_IMMUTABLE)
            | UInt32(SF_APPEND) | UInt32(UF_APPEND)
        return (flags & mask) != 0
    }

    /// Detects duplicate normalized targets and file-vs-descendant collisions.
    static func targetPathCollisions(_ entries: [(relativePath: String, isDirectory: Bool)]) -> [String] {
        var seen: [String: String] = [:]
        var files = Set<String>()
        var allPaths = Set<String>()
        var conflicts = Set<String>()
        for entry in entries {
            guard let normalized = normalizeRelativePath(entry.relativePath) else {
                conflicts.insert(entry.relativePath)
                continue
            }
            if seen[normalized] != nil {
                conflicts.insert(normalized)
            } else {
                seen[normalized] = entry.relativePath
            }
            allPaths.insert(normalized)
            if !entry.isDirectory { files.insert(normalized) }
        }
        for path in allPaths {
            var components = path.split(separator: "/").map(String.init)
            while components.count > 1 {
                components.removeLast()
                let ancestor = components.joined(separator: "/")
                if files.contains(ancestor) { conflicts.insert(ancestor) }
            }
        }
        return conflicts.sorted()
    }

    /// Opens an owned dirfd to a real directory under root, rejecting any
    /// symlink component via openat(O_NOFOLLOW | O_DIRECTORY).
    static func openDirectoryChainNoFollow(root: String,
                                           relativeDirectory: String,
                                           createMissing: Bool = false) throws -> Int32 {
        let canonicalRoot = canonicalContainerPath(root)
        var rootStat = stat()
        guard lstat(canonicalRoot, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            throw Error.symlinkRejected(canonicalRoot)
        }
        let rootFD = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw Error.symlinkRejected(canonicalRoot) }
        defer { close(rootFD) }
        var currentFD = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard currentFD >= 0 else { throw Error.operationFailed("openat(.): \(errno)") }
        var transferOwnership = false
        defer { if !transferOwnership { close(currentFD) } }
        guard let normalized = normalizeRelativePath(relativeDirectory, allowEmpty: true) else {
            throw Error.invalidRelativePath(relativeDirectory)
        }
        if normalized.isEmpty {
            transferOwnership = true
            return currentFD
        }
        for component in normalized.split(separator: "/").map(String.init) {
            var next = openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 && errno == ENOENT && createMissing {
                _ = mkdirat(currentFD, component, 0o755)
                next = openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard next >= 0 else {
                let err = errno
                if err == ELOOP || err == ENOTDIR {
                    throw Error.symlinkRejected("\(canonicalRoot)/\(normalized)")
                }
                throw Error.operationFailed("openat(\(component)): errno \(err)")
            }
            close(currentFD)
            currentFD = next
        }
        transferOwnership = true
        return currentFD
    }

    static func writeFileNoFollow(targetRoot: String, relativePath: String, data: Data) throws {
        guard let normalized = normalizeRelativePath(relativePath) else {
            throw Error.invalidRelativePath(relativePath)
        }
        let parentRel = (normalized as NSString).deletingLastPathComponent
        let name = (normalized as NSString).lastPathComponent
        let parentFD = try openDirectoryChainNoFollow(root: targetRoot, relativeDirectory: parentRel)
        defer { close(parentFD) }
        let fd = openat(parentFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            throw Error.symlinkRejected(relativePath)
        }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Error.operationFailed("write errno \(errno)")
                }
                offset += written
            }
        }
    }

    static func removeFileNoFollow(targetRoot: String, relativePath: String) throws {
        guard let normalized = normalizeRelativePath(relativePath) else {
            throw Error.invalidRelativePath(relativePath)
        }
        let parentRel = (normalized as NSString).deletingLastPathComponent
        let name = (normalized as NSString).lastPathComponent
        let parentFD = try openDirectoryChainNoFollow(root: targetRoot, relativeDirectory: parentRel)
        defer { close(parentFD) }
        var st = stat()
        guard fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw Error.fileMissing(relativePath)
        }
        guard (st.st_mode & S_IFMT) != S_IFLNK else {
            throw Error.symlinkRejected(relativePath)
        }
        let fullPath = canonicalContainerPath(targetRoot) + "/" + normalized
        guard let rootReal = realPathString(canonicalContainerPath(targetRoot)),
              let itemReal = realPathString(fullPath),
              itemReal.hasPrefix(rootReal + "/") else {
            throw Error.outsideRoot(relativePath)
        }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        guard unlinkat(parentFD, name, isDir ? AT_REMOVEDIR : 0) == 0 else {
            throw Error.operationFailed("unlinkat errno \(errno)")
        }
    }

    private static func realPathString(_ path: String) -> String? {
        guard let ptr = realpath(path, nil) else { return nil }
        defer { free(ptr) }
        return String(cString: ptr)
    }
}
