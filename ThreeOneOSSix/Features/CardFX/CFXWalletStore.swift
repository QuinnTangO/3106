// SPDX-License-Identifier: GPL-3.0-only
// Wallet card face scanner, procedural renderer, verified writer and backup index.

import Foundation
import UIKit
import ImageIO
import CoreGraphics

struct CFXWalletCard: Identifiable, Hashable {
    let id: String
    let cardID: String
    let directory: String
    let organization: String
    let title: String
    let descriptionText: String
    let serialNumber: String
    let passType: String
    let artworkNames: [String]
    let previewPNG: Data?
    let isModified: Bool

    var displayTitle: String {
        if !title.isEmpty { return title }
        if !organization.isEmpty { return organization }
        return cardID
    }

    var subtitleText: String {
        var parts: [String] = []
        if !organization.isEmpty { parts.append(organization) }
        if !passType.isEmpty { parts.append(passType) }
        return parts.joined(separator: " · ")
    }
}

struct CFXWalletRenderConfig: Equatable {
    var presetID: String = "sunset"
    var useCustomImage: Bool = false
    var zoom: Double = 1.0
    var offsetX: Double = 0.0
    var offsetY: Double = 0.0
    var title: String = ""
    var subtitle: String = ""
    var showTitle: Bool = true
    var showSubtitle: Bool = true
    var fontScale: Double = 1.0
    var textPosition: String = "bottom" // top / centre / bottom
    var textColorMode: String = "preset" // preset / light / dark
}

struct CFXWalletBackupEntry: Codable {
    var cardID: String
    var backupIDs: [UUID]
    var newlyCreatedPaths: [String]
    var updatedAt: Date
}

struct CFXWalletBackupIndex: Codable {
    var entries: [String: CFXWalletBackupEntry] = [:]
}

struct CFXWalletApplySummary {
    let cardsApplied: Int
    let filesWritten: Int
    let cacheFilesMarked: Int
    let issues: [String]
}

struct CFXWalletRestoreSummary {
    let restoredFiles: Int
    let failures: [String]
}

enum CFXWalletStoreError: LocalizedError {
    case grantFailed(String)
    case noCards
    case noArtwork
    case invalidImage
    case renderFailed
    case noBackup

    var errorDescription: String? {
        switch self {
        case .grantFailed(let key): return key
        case .noCards: return "cfx.wallet.no_cards"
        case .noArtwork: return "cfx.wallet.no_art"
        case .invalidImage: return "cfx.wallet.invalid_image"
        case .renderFailed: return "cfx.wallet.render_failed"
        case .noBackup: return "cfx.wallet.no_backup"
        }
    }
}

enum CFXWalletRenderer {
    static func preset(for config: CFXWalletRenderConfig) -> CFXWalletDesignPreset? {
        CFXWalletCore.presets.first { $0.id == config.presetID } ?? CFXWalletCore.presets.first
    }

    private static func uiColor(_ rgb: [Double], alpha: CGFloat = 1.0) -> UIColor {
        guard rgb.count == 3 else { return UIColor(red: 0.2, green: 0.2, blue: 0.25, alpha: alpha) }
        return UIColor(red: CGFloat(rgb[0]), green: CGFloat(rgb[1]), blue: CGFloat(rgb[2]), alpha: alpha)
    }

    static func normalizedImage(_ image: UIImage, maxDimension: CGFloat = 2560) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let target = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Decodes existing artwork: PNG via ImageIO downsample (<=600px), PDF via CGPDFDocument.
    static func thumbnailData(fromArtData data: Data, maxDimension: CGFloat = 600) -> Data? {
        if data.count >= 4, Array(data.prefix(4)) == [0x25, 0x50, 0x44, 0x46] {
            guard let provider = CGDataProvider(data: data as CFData),
                  let document = CGPDFDocument(provider),
                  let page = document.page(at: 1) else { return nil }
            let rect = page.getBoxRect(.mediaBox)
            guard rect.width > 0, rect.height > 0 else { return nil }
            let s = min(1, maxDimension / max(rect.width, rect.height))
            let size = CGSize(width: floor(rect.width * s), height: floor(rect.height * s))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                let cg = ctx.cgContext
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))
                cg.saveGState()
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
                cg.drawPDFPage(page)
                cg.restoreGState()
            }.pngData()
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension)
              ] as CFDictionary) else { return nil }
        let uiImage = UIImage(cgImage: cgImage)
        let scale = min(1, maxDimension / max(uiImage.size.width, uiImage.size.height))
        let size = CGSize(width: floor(uiImage.size.width * scale), height: floor(uiImage.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: size))
        }.pngData()
    }

    static func renderImage(config: CFXWalletRenderConfig, customImage: UIImage?, size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let preset = preset(for: config)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.interpolationQuality = .high
            let topColor = preset.map { uiColor($0.top) } ?? UIColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
            let bottomColor = preset.map { uiColor($0.bottom) } ?? UIColor(red: 0.08, green: 0.12, blue: 0.3, alpha: 1)
            let accent = preset.map { uiColor($0.accent) } ?? UIColor.white
            let colors = [topColor.cgColor, bottomColor.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let s = size.width / 1536.0

            if let customImage = customImage, config.useCustomImage, let cgImage = customImage.cgImage {
                let sw = Double(cgImage.width)
                let sh = Double(cgImage.height)
                let crop = CFXWalletCore.computeCropRect(
                    sourceWidth: sw, sourceHeight: sh,
                    zoom: config.zoom, offsetX: config.offsetX, offsetY: config.offsetY,
                    targetAspect: Double(size.width) / Double(size.height)
                )
                let cropRect = CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height).integral.intersection(
                    CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
                )
                if cropRect.width > 1, cropRect.height > 1, let piece = cgImage.cropping(to: cropRect) {
                    UIImage(cgImage: piece, scale: 1, orientation: .up).draw(in: CGRect(origin: .zero, size: size))
                } else {
                    customImage.draw(in: CGRect(origin: .zero, size: size))
                }
                // Subtle bottom scrim keeps overlay text legible on busy photos.
                if config.textPosition == "bottom" {
                    cg.saveGState()
                    let scrimColors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.38).cgColor] as CFArray
                    if let scrim = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: scrimColors, locations: [0, 1]) {
                        cg.drawLinearGradient(scrim, start: CGPoint(x: 0, y: size.height * 0.55), end: CGPoint(x: 0, y: size.height), options: [])
                    }
                    cg.restoreGState()
                }
            } else {
                // Procedural design template: diagonal accent bands + circles + decorative chip.
                cg.saveGState()
                cg.setFillColor(accent.withAlphaComponent(0.16).cgColor)
                cg.translateBy(x: size.width * 0.5, y: size.height * 0.5)
                cg.rotate(by: -.pi / 9)
                cg.translateBy(x: -size.width * 0.5, y: -size.height * 0.5)
                for i in 2..<16 {
                    cg.fill(CGRect(x: CGFloat(i) * 170 * s, y: -500 * s, width: 62 * s, height: 2200 * s))
                }
                cg.restoreGState()
                cg.setFillColor(accent.withAlphaComponent(0.26).cgColor)
                cg.fillEllipse(in: CGRect(x: size.width - 330 * s, y: -150 * s, width: 430 * s, height: 430 * s))
                cg.setFillColor(accent.withAlphaComponent(0.18).cgColor)
                cg.fillEllipse(in: CGRect(x: size.width - 230 * s, y: size.height - 230 * s, width: 330 * s, height: 330 * s))
            }

            drawTextOverlay(config: config, preset: preset, size: size, cg: cg)
        }
        return image
    }

    private static func drawTextOverlay(config: CFXWalletRenderConfig, preset: CFXWalletDesignPreset?, size: CGSize, cg: CGContext) {
        let s = size.width / 1536.0
        let headlineText: String
        if config.showTitle {
            let custom = config.title.trimmingCharacters(in: .whitespacesAndNewlines)
            headlineText = custom.isEmpty ? (preset?.headline ?? "") : custom
        } else {
            headlineText = ""
        }
        let subText: String
        if config.showSubtitle {
            let custom = config.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            subText = custom.isEmpty ? (preset?.subline ?? "") : custom
        } else {
            subText = ""
        }
        guard !headlineText.isEmpty || !subText.isEmpty else { return }

        let baseTextColor: UIColor
        switch config.textColorMode {
        case "light": baseTextColor = .white
        case "dark": baseTextColor = UIColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1)
        default: baseTextColor = preset.map { uiColor($0.text) } ?? .white
        }

        let shadow = NSShadow()
        if config.useCustomImage || config.textColorMode != "dark" {
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.45)
            shadow.shadowOffset = CGSize(width: 0, height: 3 * s)
            shadow.shadowBlurRadius = 8 * s
        } else {
            shadow.shadowColor = UIColor.white.withAlphaComponent(0.35)
            shadow.shadowOffset = CGSize(width: 0, height: 1)
            shadow.shadowBlurRadius = 3
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        let fontScale = CGFloat(min(max(config.fontScale, 0.5), 2.5))
        let headAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 104 * s * fontScale, weight: .heavy),
            .foregroundColor: baseTextColor,
            .paragraphStyle: paragraph,
            .shadow: shadow
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 46 * s * fontScale, weight: .semibold),
            .foregroundColor: baseTextColor.withAlphaComponent(0.9),
            .paragraphStyle: paragraph,
            .shadow: shadow
        ]

        let inset = 90 * s
        let maxW = size.width - inset * 2
        let headSize = headlineText.isEmpty ? CGSize.zero : (headlineText as NSString).boundingRect(
            with: CGSize(width: maxW, height: size.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: headAttrs, context: nil
        ).size
        let subSize = subText.isEmpty ? CGSize.zero : (subText as NSString).boundingRect(
            with: CGSize(width: maxW, height: size.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: subAttrs, context: nil
        ).size
        let gap: CGFloat = (!headlineText.isEmpty && !subText.isEmpty) ? 18 * s : 0
        let blockH = min(size.height * 0.8, headSize.height + subSize.height + gap)
        let originY: CGFloat
        switch config.textPosition {
        case "top": originY = 80 * s
        case "centre": originY = (size.height - blockH) / 2
        default: originY = size.height - blockH - 64 * s
        }
        if headSize.height > 0 {
            (headlineText as NSString).draw(in: CGRect(x: inset, y: max(16, originY), width: maxW, height: headSize.height + 8 * s), withAttributes: headAttrs)
        }
        if subSize.height > 0 {
            (subText as NSString).draw(in: CGRect(x: inset, y: max(16, originY) + headSize.height + gap, width: maxW, height: subSize.height + 8 * s), withAttributes: subAttrs)
        }
        _ = cg
    }

    static func pngData(config: CFXWalletRenderConfig, customImage: UIImage?, width: Int, height: Int) -> Data? {
        renderImage(config: config, customImage: customImage, size: CGSize(width: width, height: height))?.pngData()
    }

    static func pdfData(config: CFXWalletRenderConfig, customImage: UIImage?, spec: CFXWalletArtSpec) -> Data? {
        let pageSize = CGSize(width: spec.width, height: spec.height)
        guard let image = renderImage(config: config, customImage: customImage, size: pageSize) else { return nil }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        return renderer.pdfData { ctx in
            ctx.beginPage()
            image.draw(in: CGRect(origin: .zero, size: pageSize))
        }
    }

    /// Renders only the asset names actually requested, caching by name.
    static func buildPayloads(config: CFXWalletRenderConfig, customImageData: Data?, names: [String]) throws -> [String: Data] {
        let customImage: UIImage? = customImageData.flatMap { UIImage(data: $0) }.flatMap { normalizedImage($0) }
        if config.useCustomImage && customImage == nil { throw CFXWalletStoreError.invalidImage }
        var cache: [String: Data] = [:]
        var out: [String: Data] = [:]
        for name in names.sorted() {
            guard let spec = CFXWalletCore.artSpec(for: name) else { continue }
            let key = spec.isPDF ? "pdf_\(spec.width)x\(spec.height)" : "png_\(spec.width)x\(spec.height)"
            if let cached = cache[key] {
                out[name] = cached
                continue
            }
            let data: Data?
            if spec.isPDF {
                data = pdfData(config: config, customImage: customImage, spec: spec)
            } else {
                data = pngData(config: config, customImage: customImage, width: spec.width, height: spec.height)
            }
            guard let rendered = data, !rendered.isEmpty else { throw CFXWalletStoreError.renderFailed }
            cache[key] = rendered
            out[name] = rendered
        }
        return out
    }
}

enum CFXWalletStore {
    private static let indexModule = "WalletCard"
    private static let fm = FileManager.default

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

    static func hasAnyBackupIndex() -> Bool {
        let index = CFXStoreSupport.loadIndex(CFXWalletBackupIndex.self, module: indexModule) ?? CFXWalletBackupIndex()
        return !index.entries.isEmpty
    }

    static func modifiedCardIDs() -> Set<String> {
        let index = CFXStoreSupport.loadIndex(CFXWalletBackupIndex.self, module: indexModule) ?? CFXWalletBackupIndex()
        return Set(index.entries.keys)
    }

    /// Runs the outer Passes grant once (fallback Library), then locates Cards or Passes root.
    static func withPassesRoot<T>(writable: Bool, _ body: (String) throws -> T) throws -> T {
        let grantDirs = [CFXWalletCore.passesGrantPath, CFXWalletCore.libraryFallbackGrantPath]
        return try CFXStoreSupport.withGrantFallback(directories: grantDirs, writable: writable) {
            let passes = "/private/var/mobile/Library/Passes"
            let cards = passes + "/Cards"
            if isDirectoryNoSymlink(cards) { return try body(cards) }
            if isDirectoryNoSymlink(passes) { return try body(passes) }
            throw CFXWalletStoreError.noCards
        }
    }

    static func scanCards() async throws -> [CFXWalletCard] {
        try await Task.detached(priority: .userInitiated) {
            try scanCardsSync()
        }.value
    }

    private static func scanCardsSync() throws -> [CFXWalletCard] {
        do {
            return try withPassesRoot(writable: false) { root in
                let names = (try? fm.contentsOfDirectory(atPath: root)) ?? []
                let modified = modifiedCardIDs()
                var cards: [CFXWalletCard] = []
                for folderName in names.sorted() where folderName.hasSuffix(".pkpass") {
                    guard let cardID = CFXWalletCore.cardID(fromPassFolderName: folderName),
                          CFXWalletCore.validCardID(cardID) else { continue }
                    let dir = root + "/" + folderName
                    guard isDirectoryNoSymlink(dir) else { continue }

                    var org = "", title = "", desc = "", serial = "", passType = ""
                    if let passData = try? Data(contentsOf: URL(fileURLWithPath: dir + "/pass.json")),
                       let obj = (try? JSONSerialization.jsonObject(with: passData)) as? [String: Any] {
                        passType = obj["passTypeIdentifier"] as? String ?? ""
                        serial = obj["serialNumber"] as? String ?? ""
                        org = obj["organizationName"] as? String ?? ""
                        desc = obj["description"] as? String ?? ""
                        title = obj["logoText"] as? String ?? ""
                    }
                    if title.isEmpty { title = desc.isEmpty ? org : desc }

                    let dirEntries = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
                    let arts = dirEntries.filter { name in
                        CFXWalletCore.isSafeArtworkName(name) && isRegularFileNoSymlink(dir + "/" + name)
                    }.sorted()

                    var previewData: Data?
                    for candidate in CFXWalletCore.artSpecs where arts.contains(candidate.name) {
                        if let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + candidate.name)),
                           let thumb = CFXWalletRenderer.thumbnailData(fromArtData: data, maxDimension: 600) {
                            previewData = thumb
                            break
                        }
                    }

                    cards.append(CFXWalletCard(
                        id: cardID, cardID: cardID, directory: dir,
                        organization: org, title: title, descriptionText: desc,
                        serialNumber: serial, passType: passType,
                        artworkNames: arts, previewPNG: previewData,
                        isModified: modified.contains(cardID)
                    ))
                }
                if cards.isEmpty { throw CFXWalletStoreError.noCards }
                return cards.sorted { lhs, rhs in
                    if lhs.organization != rhs.organization { return lhs.organization < rhs.organization }
                    return lhs.displayTitle < rhs.displayTitle
                }
            }
        } catch let error as CFXWalletStoreError {
            throw error
        } catch {
            throw CFXWalletStoreError.grantFailed("cfx.wallet.grant_failed")
        }
    }

    static func apply(config: CFXWalletRenderConfig, customImageData: Data?, toCardIDs: [String]) async throws -> CFXWalletApplySummary {
        let cleanIDs = Array(Set(toCardIDs)).filter { CFXWalletCore.validCardID($0) }.sorted()
        guard !cleanIDs.isEmpty else { throw CFXWalletStoreError.noCards }
        let neededNames = CFXWalletCore.artSpecs.map { $0.name }
        let payloads = try await Task.detached(priority: .userInitiated) {
            try CFXWalletRenderer.buildPayloads(config: config, customImageData: customImageData, names: neededNames)
        }.value
        guard !payloads.isEmpty else { throw CFXWalletStoreError.renderFailed }

        return try await Task.detached(priority: .userInitiated) {
            do {
                return try withPassesRoot(writable: true) { root in
                    var index = CFXStoreSupport.loadIndex(CFXWalletBackupIndex.self, module: indexModule) ?? CFXWalletBackupIndex()
                    var cardsApplied = 0
                    var filesWritten = 0
                    var cacheMarked = 0
                    var issues: [String] = []

                    for cardID in cleanIDs {
                        guard CFXWalletCore.validCardID(cardID),
                              let folder = CFXWalletCore.passFolderName(forCardID: cardID) else { continue }
                        let passDir = root + "/" + folder
                        guard isDirectoryNoSymlink(passDir) else {
                            issues.append(cardID)
                            continue
                        }
                        var cardNewIDs: [UUID] = []
                        var cardWroteAny = false

                        for spec in CFXWalletCore.artSpecs {
                            guard let data = payloads[spec.name] else { continue }
                            let target = passDir + "/" + spec.name
                            guard fm.fileExists(atPath: target) else { continue } // never create new art files
                            guard isRegularFileNoSymlink(target) else {
                                issues.append("\(cardID): \(spec.name)")
                                continue
                            }
                            guard FileEditSafetyPolicy.blockedReason(for: target) == nil else {
                                issues.append("\(cardID): \(spec.name) blocked")
                                continue
                            }
                            do {
                                let record = try VerifiedFileWriter.write(
                                    data, to: URL(fileURLWithPath: target),
                                    feature: .wallpaper,
                                    reason: "CardFX wallet card artwork",
                                    bundleID: CFXWalletCore.passbookBundleID,
                                    atomicReplace: false
                                )
                                if let id = record?.id { cardNewIDs.append(id) }
                                filesWritten += 1
                                cardWroteAny = true
                            } catch {
                                issues.append("\(spec.name): \(error.localizedDescription)")
                            }
                        }

                        // Cache invalidation per upstream: overwrite existing FrontFace/Preview/PlaceHolder
                        // inside <id>.cache / <id>.pkcache with UTF-8 "corrupted". Never create missing ones.
                        if cardWroteAny {
                            for rel in CFXWalletCore.cacheRelativePaths(cardID: cardID) {
                                let target = root + "/" + rel
                                guard fm.fileExists(atPath: target) else { continue }
                                guard isRegularFileNoSymlink(target),
                                      FileEditSafetyPolicy.blockedReason(for: target) == nil else {
                                    issues.append("\(cardID) cache \(target)")
                                    continue
                                }
                                do {
                                    let record = try VerifiedFileWriter.write(
                                        CFXWalletCore.cacheCorruptedData, to: URL(fileURLWithPath: target),
                                        feature: .wallpaper,
                                        reason: "CardFX wallet PassKit cache invalidation",
                                        bundleID: CFXWalletCore.passbookBundleID,
                                        atomicReplace: false
                                    )
                                    if let id = record?.id { cardNewIDs.append(id) }
                                    cacheMarked += 1
                                } catch {
                                    issues.append("\(specLeaf(target)): \(error.localizedDescription)")
                                }
                            }
                            cardsApplied += 1
                            var entry = index.entries[cardID] ?? CFXWalletBackupEntry(
                                cardID: cardID, backupIDs: [], newlyCreatedPaths: [], updatedAt: Date()
                            )
                            var merged = entry.backupIDs
                            for id in cardNewIDs where !merged.contains(id) { merged.append(id) }
                            entry.backupIDs = merged
                            entry.updatedAt = Date()
                            index.entries[cardID] = entry
                            try? CFXStoreSupport.saveIndex(index, module: indexModule)
                        }
                    }
                    return CFXWalletApplySummary(
                        cardsApplied: cardsApplied, filesWritten: filesWritten,
                        cacheFilesMarked: cacheMarked, issues: issues
                    )
                }
            } catch let error as CFXWalletStoreError {
                throw error
            } catch {
                throw CFXWalletStoreError.grantFailed("cfx.wallet.grant_failed")
            }
        }.value
    }

    private static func specLeaf(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    /// Restore one card (`cardIDs = [id]`) or all indexed cards (`cardIDs == nil`).
    static func restore(cardIDs: [String]?) async throws -> CFXWalletRestoreSummary {
        return try await Task.detached(priority: .userInitiated) {
            do {
                return try withPassesRoot(writable: true) { _ in
                    var index = CFXStoreSupport.loadIndex(CFXWalletBackupIndex.self, module: indexModule) ?? CFXWalletBackupIndex()
                    let targets: [String]
                    if let ids = cardIDs {
                        targets = ids.filter { index.entries[$0] != nil }
                    } else {
                        targets = Array(index.entries.keys).sorted()
                    }
                    guard !targets.isEmpty else { throw CFXWalletStoreError.noBackup }
                    var allIDs: [UUID] = []
                    var allNewPaths: [String] = []
                    for key in targets {
                        if let entry = index.entries[key] {
                            allIDs.append(contentsOf: entry.backupIDs)
                            allNewPaths.append(contentsOf: entry.newlyCreatedPaths)
                        }
                    }
                    let result = CFXStoreSupport.restoreBackupIDs(allIDs)
                    for path in allNewPaths {
                        _ = CFXStoreSupport.quarantine(path: path, module: indexModule)
                    }
                    if result.failures.isEmpty {
                        for key in targets { index.entries.removeValue(forKey: key) }
                    } else {
                        // Only drop entries whose files no longer have failures reported; keep failed paths recoverable.
                        let failedPaths = Set(result.failures.map { $0 })
                        for key in targets {
                            if let entry = index.entries[key],
                               !entry.backupIDs.isEmpty {
                                let allRecords = BackupCenter.shared.records(feature: nil)
                                let entryHasFailure = entry.backupIDs.contains { id in
                                    guard let rec = allRecords.first(where: { $0.id == id }) else { return false }
                                    return failedPaths.contains { $0.hasPrefix(rec.fileName + ":") }
                                }
                                if !entryHasFailure { index.entries.removeValue(forKey: key) }
                            }
                        }
                    }
                    try? CFXStoreSupport.saveIndex(index, module: indexModule)
                    return CFXWalletRestoreSummary(restoredFiles: result.restored, failures: result.failures)
                }
            } catch let error as CFXWalletStoreError {
                throw error
            } catch {
                throw CFXWalletStoreError.grantFailed("cfx.wallet.grant_failed")
            }
        }.value
    }
}
