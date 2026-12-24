import Foundation
import Darwin

struct ContainerMetadata: Equatable {
    let bundleID: String
    let displayName: String
}

enum ContainerResolution: Equatable {
    case resolved(ContainerMetadata)
    case accessFailed(Int64)
    case metadataUnavailable
    case unsupportedIdentifier(String)

    var logDescription: String {
        switch self {
        case .resolved(let metadata):
            return "resolved \(metadata.bundleID)"
        case .accessFailed(let code):
            return "access failed (\(code))"
        case .metadataUnavailable:
            return "metadata unavailable"
        case .unsupportedIdentifier(let identifier):
            return "identifier '\(identifier)' skipped"
        }
    }
}

enum ContainerIdentityResolver {
    static let legacyIdentifierXattr = "com.apple.mobile_container_manager.identifier"
    static let containerManagerIdentityXattr = "com.apple.containermanager.identity"

    static func parseContainerManagerIdentity(xattrData: Data) -> String? {
        ContainerIdentityAttribute.parse(xattrData: xattrData)
    }

    /// Read-only xattr access with XATTR_NOFOLLOW. Never writes container labels.
    static func readXattrData(containerPath: String, name: String) -> Data? {
        let size = getxattr(containerPath, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= 65_536 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return getxattr(containerPath, name, base, raw.count, 0, XATTR_NOFOLLOW)
        }
        guard readCount > 0 else { return nil }
        return Data(buffer[0..<readCount])
    }

    /// Direct container identity tag: legacy identifier xattr first, then
    /// iOS 27.2+ container-manager identity attribute (before metadata plist).
    static func xattrIdentifier(containerPath: String) -> String? {
        if let legacy = readXattrData(containerPath: containerPath, name: legacyIdentifierXattr),
           let text = String(data: legacy, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
                return trimmed
            }
        }
        if let identity = readXattrData(containerPath: containerPath, name: containerManagerIdentityXattr) {
            return parseContainerManagerIdentity(xattrData: identity)
        }
        return nil
    }

    static func fallbackIdentity(containerPath: String) -> ContainerMetadata {
        let identifier = (containerPath as NSString).lastPathComponent
        let shortIdentifier = String(identifier.prefix(8))
        return ContainerMetadata(
            bundleID: identifier,
            displayName: "Container \(shortIdentifier)"
        )
    }

    static func resolve(
        containerPath: String,
        grantAccess: (String) -> Int64,
        releaseAccess: (Int64) -> Void,
        loadMetadata: (String) -> ContainerMetadata?
    ) -> ContainerResolution {
        let handle = grantAccess(containerPath)
        guard handle >= 0 else { return .accessFailed(handle) }
        defer { releaseAccess(handle) }

        let metadata = loadMetadata(containerPath)
        let attrIdentifier = xattrIdentifier(containerPath: containerPath)
        guard let rawID = attrIdentifier ?? metadata?.bundleID else {
            return .metadataUnavailable
        }
        let bundleID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return .metadataUnavailable }
        guard !bundleID.hasPrefix("systemgroup.") else {
            return .unsupportedIdentifier(bundleID)
        }

        let displayName = (metadata?.displayName.isEmpty == false)
            ? metadata!.displayName : bundleID
        return .resolved(ContainerMetadata(bundleID: bundleID, displayName: displayName))
    }
}
