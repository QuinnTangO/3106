// SPDX-License-Identifier: GPL-3.0-only
// CarPlay wallpaper (.cpbitmap) container discovery, preview decode, apply and restore.

import Foundation
import UIKit
import CoreGraphics

enum CFXCarPlayAppearance: String {
    case dark
    case light
    case unknown
}

struct CFXCarPlayItem: Identifiable, Hashable {
    let id: String
    let path: String
    let fileName: String
    let appearance: CFXCarPlayAppearance
    let byteCount: Int
    let width: Int
    let height: Int
    let format: UInt32
    let thumbnailPNG: Data?
    let isModified: Bool
}

struct CFXCarPlayBackupIndex: Codable {
    var pathToBackupIDs: [String: [UUID]] = [:]
    var newlyCreatedPaths: [String] = []
}

struct CFXCarPlayApplySummary {
    let writtenFiles: Int
    let failures: [String]
}

struct CFXCarPlayRestoreSummary {
    let restoredFiles: Int
    let failures: [String]
}

enum CFXCarPlayStoreError: LocalizedError {
    case containerNotFound
    case templateMissing
    case invalidImage
    case renderFailed
    case grantFailed
    case noBackup

    var errorDescription: String? {
        switch self {
        case .containerNotFound: return "cfx.carplay.not_found"
        case .templateMissing: return "cfx.carplay.no_templates"
        case .invalidImage: return "cfx.carplay.invalid_image"
        case .renderFailed: return "cfx.carplay.render_failed"
        case .grantFailed: return "cfx.carplay.grant_failed"
        case .noBackup: return "cfx.wallet.no_backup"
        }
    }
}

enum CFXCarPlayWallpaperStore {
    static let bundleID = "com.apple.CarPlayApp"
    static let cacheRelative = "Library/Caches/MappedImageCache/com.apple.CarPlayApp.wallpaper-images"
    static let appContainersPath = "/private/var/mobile/Containers/Data/Application"
    static let acceptedMetadataIDs: Set<String> = ["com.apple.CarPlayApp", "com.apple.CarPlayWallpaper"]

    private static let indexModule = "CarPlayWallpaper"
    private static let fm = FileManager.default
    private static let cacheLock = NSLock()
    private static var cachedCacheDir: String?

    static func bitmapInfo(format: UInt32, order: CFXCPChannelOrder) -> CGBitmapInfo {
        let alpha: CGImageAlphaInfo
        if format == 0 { alpha = order == .bgra ? .noneSkipFirst : .noneSkipLast }
        else { alpha = order == .bgra ? .premultipliedFirst : .premultipliedLast }
        return CGBitmapInfo(rawValue: alpha.rawValue)
            .union(order == .bgra ? .byteOrder32Little : .byteOrder32Big)
    }

    private static func isDirectoryNoSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isRegularFileNoSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return CFXCallToneCore.isRegularNonSymlinkMode(UInt32(st.st_mode))
    }

    private static func containerIdentifier(_ container: String) -> String? {
        let metaURL = URL(fileURLWithPath: container + "/.com.apple.mobile_container_manager.metadata.plist")
        guard let data = try? Data(contentsOf: metaURL),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
            return nil
        }
        return plist["MCMMetadataIdentifier"] as? String
    }

    /// Scans App data containers off the main thread. Returns cache directory path.
    static func locateCacheDir() async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try locateCacheDirSync()
        }.value
    }

    private static func locateCacheDirSync() throws -> String {
        cacheLock.lock()
        let remembered = cachedCacheDir
        cacheLock.unlock()
        if let remembered, isDirectoryNoSymlink(remembered) {
            return remembered
        }

        do {
            let found: String? = try CFXStoreSupport.withGrantFallback(
                directories: [appContainersPath, "/private/var/mobile/Containers"],
                writable: false
            ) {
                let uuids = ((try? fm.contentsOfDirectory(atPath: appContainersPath)) ?? [])
                    .filter { !$0.hasPrefix(".") && !$0.contains("/") }
                    .sorted()
                    .prefix(2000)

                // Fast pass: one parent grant covers the subtree; no per-container XPC calls.
                for uuid in uuids {
                    let container = appContainersPath + "/" + uuid
                    let cacheDir = container + "/" + cacheRelative
                    if isDirectoryNoSymlink(cacheDir) {
                        if let identifier = containerIdentifier(container), !acceptedMetadataIDs.contains(identifier) {
                            continue
                        }
                        return cacheDir
                    }
                }

                // Fallback pass: per-container grants for metadata-matching CarPlay containers.
                var metadataCandidates: [String] = []
                for uuid in uuids {
                    let container = appContainersPath + "/" + uuid
                    if let identifier = containerIdentifier(container), acceptedMetadataIDs.contains(identifier) {
                        metadataCandidates.append(container)
                        if metadataCandidates.count >= 500 { break }
                    }
                }
                for container in metadataCandidates {
                    let cacheDir = container + "/" + cacheRelative
                    let ok = (try? SandboxAccess.withGrant(directory: container, writable: false) {
                        isDirectoryNoSymlink(cacheDir)
                    }) ?? false
                    if ok { return cacheDir }
                }
                return nil
            }
            guard let found else { throw CFXCarPlayStoreError.containerNotFound }
            cacheLock.lock()
            cachedCacheDir = found
            cacheLock.unlock()
            return found
        } catch let error as CFXCarPlayStoreError {
            throw error
        } catch {
            throw CFXCarPlayStoreError.grantFailed
        }
    }

    static func withCacheGrant<T>(writable: Bool, _ body: (String) throws -> T) throws -> T {
        let cacheDir = try locateCacheDirSync()
        let suffix = "/" + cacheRelative
        let containerRoot = cacheDir.hasSuffix(suffix)
            ? String(cacheDir.dropLast(suffix.count))
            : cacheDir
        return try CFXStoreSupport.withGrantFallback(
            directories: [containerRoot, cacheDir, appContainersPath],
            writable: writable
        ) {
            try body(cacheDir)
        }
    }

    static func listWallpapers(channelOrder: CFXCPChannelOrder) async throws -> [CFXCarPlayItem] {
        try await Task.detached(priority: .userInitiated) {
            do {
                return try withCacheGrant(writable: false) { cacheDir in
                    try scanItemsSync(cacheDir: cacheDir, channelOrder: channelOrder)
                }
            } catch let error as CFXCarPlayStoreError {
                throw error
            } catch {
                throw CFXCarPlayStoreError.grantFailed
            }
        }.value
    }

    private static func scanItemsSync(cacheDir: String, channelOrder: CFXCPChannelOrder) throws -> [CFXCarPlayItem] {
        let names = ((try? fm.contentsOfDirectory(atPath: cacheDir)) ?? [])
            .filter { $0.hasSuffix(".cpbitmap") && !$0.contains("/") && !$0.contains("..") }
            .sorted()
        guard !names.isEmpty else { throw CFXCarPlayStoreError.templateMissing }
        let index = CFXStoreSupport.loadIndex(CFXCarPlayBackupIndex.self, module: indexModule) ?? CFXCarPlayBackupIndex()
        var items: [CFXCarPlayItem] = []
        for name in names {
            let path = cacheDir + "/" + name
            guard isRegularFileNoSymlink(path),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let info = CFXCarPlayCore.parseFile(data) else { continue }
            let thumb = decodePreviewPNG(data: data, info: info, order: channelOrder, maxDimension: 600)
            let appearance: CFXCarPlayAppearance = name.contains("-Dark")
                ? .dark : (name.contains("-Light") ? .light : .unknown)
            items.append(CFXCarPlayItem(
                id: path, path: path, fileName: name, appearance: appearance,
                byteCount: data.count, width: info.width, height: info.height, format: info.format,
                thumbnailPNG: thumb, isModified: index.pathToBackupIDs[path] != nil
            ))
        }
        if items.isEmpty { throw CFXCarPlayStoreError.templateMissing }
        return items
    }

    static func decodePreviewPNG(data: Data, info: CFXCPTrailerInfo, order: CFXCPChannelOrder, maxDimension: CGFloat) -> Data? {
        guard let layout = CFXCarPlayCore.pixelPayloadLayout(info: info) else { return nil }
        let bytes = Data(data)
        let pixelData = bytes.subdata(in: 0..<layout.pixelLength)
        guard let provider = CGDataProvider(data: pixelData as CFData),
              let cgImage = CGImage(
                width: info.width, height: info.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: layout.stride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo(format: info.format, order: order),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }
        let uiImage = UIImage(cgImage: cgImage, scale: 1, orientation: .up)
        let scale = min(1, maxDimension / max(uiImage.size.width, uiImage.size.height))
        let size = CGSize(width: max(1, floor(uiImage.size.width * scale)),
                          height: max(1, floor(uiImage.size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: size))
        }.pngData()
    }

    /// `fileNames == nil` applies to every `.cpbitmap` slot; otherwise only matching file names.
    static func apply(imageData: Data, fileNames: [String]? = nil, zoom: Double, offsetX: Double, offsetY: Double,
                      channelOrder: CFXCPChannelOrder) async throws -> CFXCarPlayApplySummary {
        return try await Task.detached(priority: .userInitiated) {
            guard let sourceUIImage = UIImage(data: imageData),
                  let normalized = CFXWalletRenderer.normalizedImage(sourceUIImage, maxDimension: 4096),
                  let cgImage = normalized.cgImage else {
                throw CFXCarPlayStoreError.invalidImage
            }
            do {
                return try withCacheGrant(writable: true) { cacheDir in
                    let allNames = ((try? fm.contentsOfDirectory(atPath: cacheDir)) ?? [])
                        .filter { $0.hasSuffix(".cpbitmap") && !$0.contains("/") && !$0.contains("..") }
                        .sorted()
                    let targets: [String]
                    if let filter = fileNames {
                        let allowed = Set(filter.filter { !$0.contains("/") && !$0.contains("..") && $0.hasSuffix(".cpbitmap") })
                        targets = allNames.filter { allowed.contains($0) }
                    } else {
                        targets = allNames
                    }
                    guard !targets.isEmpty else { throw CFXCarPlayStoreError.templateMissing }

                    var index = CFXStoreSupport.loadIndex(CFXCarPlayBackupIndex.self, module: indexModule) ?? CFXCarPlayBackupIndex()
                    var written = 0
                    var failures: [String] = []

                    for name in targets {
                        let path = cacheDir + "/" + name
                        guard isRegularFileNoSymlink(path),
                              let original = try? Data(contentsOf: URL(fileURLWithPath: path)),
                              let info = CFXCarPlayCore.parseFile(original),
                              let layout = CFXCarPlayCore.pixelPayloadLayout(info: info) else {
                            failures.append(name)
                            continue
                        }
                        if FileEditSafetyPolicy.blockedReason(for: path) != nil {
                            failures.append(name)
                            continue
                        }

                        var pixels = [UInt8](repeating: 0, count: layout.pixelLength)
                        let drew: Bool = pixels.withUnsafeMutableBytes { raw in
                            guard let ctx = CGContext(
                                data: raw.baseAddress, width: info.width, height: info.height,
                                bitsPerComponent: 8, bytesPerRow: layout.stride,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: bitmapInfo(format: info.format, order: channelOrder).rawValue
                            ) else { return false }
                            ctx.interpolationQuality = .high
                            ctx.setFillColor(UIColor.black.cgColor)
                            ctx.fill(CGRect(x: 0, y: 0, width: info.width, height: info.height))

                            let sw = Double(cgImage.width), sh = Double(cgImage.height)
                            let crop = CFXWalletCore.computeCropRect(
                                sourceWidth: sw, sourceHeight: sh,
                                zoom: zoom, offsetX: offsetX, offsetY: offsetY,
                                targetAspect: Double(info.width) / Double(info.height)
                            )
                            let cropRect = CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)
                                .integral.intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
                            if cropRect.width >= 1, cropRect.height >= 1, let piece = cgImage.cropping(to: cropRect) {
                                ctx.draw(piece, in: CGRect(x: 0, y: 0, width: info.width, height: info.height))
                            } else {
                                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: info.width, height: info.height))
                            }
                            return true
                        }
                        guard drew,
                              let rebuilt = CFXCarPlayCore.buildCPBitmap(
                                pixels: pixels, width: info.width, height: info.height,
                                templateTrailerOrMetadata: original, format: info.format
                              ),
                              let check = CFXCarPlayCore.parseFile(rebuilt),
                              check.width == info.width, check.height == info.height else {
                            failures.append("\(name): render")
                            continue
                        }

                        do {
                            let record = try VerifiedFileWriter.write(
                                rebuilt, to: URL(fileURLWithPath: path),
                                feature: .wallpaper,
                                reason: "CardFX CarPlay wallpaper",
                                bundleID: bundleID,
                                atomicReplace: false
                            )
                            written += 1
                            var ids = index.pathToBackupIDs[path] ?? []
                            if let id = record?.id, !ids.contains(id) { ids.append(id) }
                            index.pathToBackupIDs[path] = ids
                            try? CFXStoreSupport.saveIndex(index, module: indexModule)
                        } catch {
                            failures.append("\(name): \(error.localizedDescription)")
                        }
                    }
                    return CFXCarPlayApplySummary(writtenFiles: written, failures: failures)
                }
            } catch let error as CFXCarPlayStoreError {
                throw error
            } catch {
                throw CFXCarPlayStoreError.grantFailed
            }
        }.value
    }

    static func restore(fileNames: [String]? = nil) async throws -> CFXCarPlayRestoreSummary {
        try await Task.detached(priority: .userInitiated) {
            do {
                return try withCacheGrant(writable: true) { cacheDir in
                    var index = CFXStoreSupport.loadIndex(CFXCarPlayBackupIndex.self, module: indexModule) ?? CFXCarPlayBackupIndex()
                    let keys: [String]
                    if let filter = fileNames {
                        let targets = Set(filter.map { cacheDir + "/" + ($0 as NSString).lastPathComponent })
                        keys = index.pathToBackupIDs.keys.filter { targets.contains($0) }.sorted()
                    } else {
                        keys = index.pathToBackupIDs.keys.sorted()
                    }
                    guard !keys.isEmpty else { throw CFXCarPlayStoreError.noBackup }
                    var ids: [UUID] = []
                    for key in keys { ids.append(contentsOf: index.pathToBackupIDs[key] ?? []) }
                    let result = CFXStoreSupport.restoreBackupIDs(ids)
                    if result.failures.isEmpty {
                        for key in keys { index.pathToBackupIDs.removeValue(forKey: key) }
                    }
                    for path in index.newlyCreatedPaths {
                        _ = CFXStoreSupport.quarantine(path: path, module: indexModule)
                    }
                    index.newlyCreatedPaths = []
                    try? CFXStoreSupport.saveIndex(index, module: indexModule)
                    return CFXCarPlayRestoreSummary(restoredFiles: result.restored, failures: result.failures)
                }
            } catch let error as CFXCarPlayStoreError {
                throw error
            } catch {
                throw CFXCarPlayStoreError.grantFailed
            }
        }.value
    }
}
