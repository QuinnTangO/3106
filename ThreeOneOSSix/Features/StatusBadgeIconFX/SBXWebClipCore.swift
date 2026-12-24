import Foundation

struct SBXRect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct SBXThemedIconRecord: Codable, Equatable, Identifiable {
    var id: UUID
    var bundleID: String
    var webclipID: String
    var title: String
    var hideOriginal: Bool
    var createdAt: Date
    var replacedLayouts: [String]
    /// path -> BackupRecord UUID string captured before our first write of that file.
    var layoutBackupIDs: [String: String]
    /// WebClip directory was created by this module (safe to move to quarantine on restore).
    var createdWebClip: Bool

    init(id: UUID = UUID(), bundleID: String, webclipID: String, title: String,
         hideOriginal: Bool, createdAt: Date = Date(), replacedLayouts: [String] = [],
         layoutBackupIDs: [String: String] = [:], createdWebClip: Bool = true) {
        self.id = id
        self.bundleID = bundleID
        self.webclipID = webclipID
        self.title = title
        self.hideOriginal = hideOriginal
        self.createdAt = createdAt
        self.replacedLayouts = replacedLayouts
        self.layoutBackupIDs = layoutBackupIDs
        self.createdWebClip = createdWebClip
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleID = try c.decode(String.self, forKey: .bundleID)
        webclipID = try c.decode(String.self, forKey: .webclipID)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        hideOriginal = try c.decodeIfPresent(Bool.self, forKey: .hideOriginal) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        replacedLayouts = try c.decodeIfPresent([String].self, forKey: .replacedLayouts) ?? []
        layoutBackupIDs = try c.decodeIfPresent([String: String].self, forKey: .layoutBackupIDs) ?? [:]
        createdWebClip = try c.decodeIfPresent(Bool.self, forKey: .createdWebClip) ?? true
    }
}

struct SBXIconThemeIndex: Codable {
    var version: Int = 1
    var records: [SBXThemedIconRecord] = []
    /// Global layout backups keyed by file path, used by restore-all.
    var globalLayoutBackupIDs: [String: String] = [:]
}

/// Pure WebClip directory-name, Info.plist and icon-crop helpers.
enum SBXWebClipCore {
    static let iconFileName = "icon.png"
    static let infoPlistFileName = "Info.plist"
    static let webClipExtension = ".webclip"
    static let iconPixelSize = 180
    static let infoPlistKeyCount = 8

    static func generateWebClipID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    static func isValidWebClipID(_ id: String) -> Bool {
        id.count == 32 && id.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 70) || ($0.value >= 97 && $0.value <= 102)
        }
    }

    static func isSafeWebClipDirectoryName(_ name: String) -> Bool {
        guard name.hasSuffix(webClipExtension), !name.contains("/"), !name.contains("\0") else { return false }
        let idPart = String(name.dropLast(webClipExtension.count))
        return isValidWebClipID(idPart)
    }

    static func expectedWebClipDirectoryName(forWebClipID id: String) -> String? {
        guard isValidWebClipID(id) else { return nil }
        return id + webClipExtension
    }

    static func isExpectedWebClipDirectoryName(_ name: String, matchingWebClipID id: String) -> Bool {
        guard let expected = expectedWebClipDirectoryName(forWebClipID: id) else { return false }
        return name == expected && isSafeWebClipDirectoryName(name)
    }

    /// Exact 8-key WebClip Info.plist verified against Facet IconThemeStore.swift.
    /// `ApplicationBundleIdentifier` is the ORIGINAL app's bundle ID (cleanID).
    static func infoPlist(bundleID: String, title: String) -> [String: Any] {
        [
            "ApplicationBundleIdentifier": bundleID,
            "Title": title,
            "FullScreen": true,
            "ClassicMode": false,
            "IconIsPrecomposed": true,
            "IconIsScreenShotBased": false,
            "RemovalDisallowed": false,
            "URL": "",
        ]
    }

    static func infoPlistProblem(_ plist: [String: Any]) -> String? {
        guard plist.count == infoPlistKeyCount else { return "sbx.error.iconInfoInvalid" }
        guard let bundle = plist["ApplicationBundleIdentifier"] as? String, validBundleID(bundle) else {
            return "sbx.error.iconInfoInvalid"
        }
        guard let title = plist["Title"] as? String, !title.isEmpty, !title.contains("\0") else {
            return "sbx.error.iconTitleInvalid"
        }
        guard plist["URL"] as? String == "" else { return "sbx.error.iconInfoInvalid" }
        for key in ["FullScreen", "IconIsPrecomposed"] {
            guard let v = plist[key] as? Bool, v == true else { return "sbx.error.iconInfoInvalid" }
        }
        for key in ["ClassicMode", "IconIsScreenShotBased", "RemovalDisallowed"] {
            guard let v = plist[key] as? Bool, v == false else { return "sbx.error.iconInfoInvalid" }
        }
        return nil
    }

    static func validBundleID(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 255, !value.contains("\0") else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
            }
        }
    }

    /// Clamps pan translation (in canvas points) so the zoomed image always covers the square canvas.
    static func clampPan(x: Double, y: Double, imageWidth: Double, imageHeight: Double,
                         zoom: Double, canvasSide: Double) -> (x: Double, y: Double) {
        let safeZoom = max(1, min(8, zoom))
        let minSide = max(1, min(imageWidth, imageHeight))
        let baseScale = canvasSide / minSide
        let drawW = imageWidth * baseScale * safeZoom
        let drawH = imageHeight * baseScale * safeZoom
        let maxX = max(0, (drawW - canvasSide) / 2)
        let maxY = max(0, (drawH - canvasSide) / 2)
        return (min(maxX, max(-maxX, x)), min(maxY, max(-maxY, y)))
    }

    /// Destination rectangle (in output pixels) used to draw the source UIImage for the final square PNG.
    static func destinationDrawRect(imageWidth: Double, imageHeight: Double, zoom: Double,
                                    panX: Double, panY: Double, canvasSide: Double,
                                    outputSide: Double) -> SBXRect {
        let safeZoom = max(1, min(8, zoom))
        let clamped = clampPan(x: panX, y: panY, imageWidth: imageWidth, imageHeight: imageHeight,
                               zoom: safeZoom, canvasSide: canvasSide)
        let minSide = max(1, min(imageWidth, imageHeight))
        let ratio = outputSide / canvasSide
        let baseScale = canvasSide / minSide
        let drawW = imageWidth * baseScale * safeZoom * ratio
        let drawH = imageHeight * baseScale * safeZoom * ratio
        return SBXRect(x: (outputSide - drawW) / 2 + clamped.x * ratio,
                       y: (outputSide - drawH) / 2 + clamped.y * ratio,
                       width: drawW, height: drawH)
    }
}
