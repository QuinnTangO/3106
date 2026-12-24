import Foundation
import UIKit

enum KeypadKey: String, CaseIterable, Identifiable {
    case one, two, three, four, five, six, seven, eight, nine, star, zero, pound

    var id: String { rawValue }

    var fileKey: String {
        switch self {
        case .one: return "-1-"
        case .two: return "-2-A B C"
        case .three: return "-3-D E F"
        case .four: return "-4-G H I"
        case .five: return "-5-J K L"
        case .six: return "-6-M N O"
        case .seven: return "-7-P Q R S"
        case .eight: return "-8-T U V"
        case .nine: return "-9-W X Y Z"
        case .star: return "-*-"
        case .zero: return "-0-+"
        case .pound: return "-#-"
        }
    }

    var label: String {
        switch self {
        case .one: return "1"
        case .two: return "2 ABC"
        case .three: return "3 DEF"
        case .four: return "4 GHI"
        case .five: return "5 JKL"
        case .six: return "6 MNO"
        case .seven: return "7 PQRS"
        case .eight: return "8 TUV"
        case .nine: return "9 WXYZ"
        case .star: return "✱"
        case .zero: return "0 +"
        case .pound: return "#"
        }
    }

    static let variants = [
        "--mask.png",
        "--white.png",
        "-hi-mask.png",
        "-hi-white.png",
        "--white-bold.png",
        "--mask-bold.png",
    ]
}

struct KeypadThemeState {
    let containerPath: String
    let telephonyPath: String
    let regCode: String
    let images: [KeypadKey: Data]
}

enum KeypadThemeError: Error, Equatable {
    case phoneAppUnavailable
    case telephonyCacheUnavailable
    case accessDenied
    case imageInvalid
    case writeFailed
    case noBackup
    /// No existing valid cached key PNG matched for replacement — never create
    /// theoretical key files from scratch (they pollute subsequent theme switches).
    case noReplaceableFiles
}

extension KeypadThemeError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .phoneAppUnavailable: return "The Phone app container is unavailable."
        case .telephonyCacheUnavailable: return "The Phone app keypad cache was not found."
        case .accessDenied: return "Sandbox access to the Phone app was denied."
        case .imageInvalid: return "The selected image could not be read."
        case .writeFailed: return "The keypad image could not be written."
        case .noBackup: return "There is no original keypad backup to restore."
        case .noReplaceableFiles: return localizationKey
        }
    }

    var localizationKey: String {
        switch self {
        case .phoneAppUnavailable: return "keypad.error.phone_unavailable"
        case .telephonyCacheUnavailable: return "keypad.error.cache_unavailable"
        case .accessDenied: return "keypad.error.access"
        case .imageInvalid: return "keypad.error.image"
        case .writeFailed: return "keypad.error.write"
        case .noBackup: return "keypad.error.no_backup"
        case .noReplaceableFiles: return "kpz.keypad.no_replaceable_files"
        }
    }
}

enum KeypadThemeService {
    private static let bundleID = "com.apple.mobilephone"
    private static let appliedTargetsKey = "keypad.appliedTargets"

    static func load() throws -> KeypadThemeState {
        let (container, directory, regCode, grant) = try resolve()
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }

        let existingNames = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let prefixes = candidatePrefixes(existingNames: existingNames, savedPrefix: regCode)

        var images: [KeypadKey: Data] = [:]
        for key in KeypadKey.allCases {
            // Only consider files actually present in this cache directory, in
            // `other-` / locale prefix priority order; skip 0-byte placeholders
            // and non-PNG / undecodable files.
            let candidates = KPZKeypadCore.matchingExistingFileNames(
                keyFragment: key.fileKey,
                variantSuffixes: KeypadKey.variants,
                prefixes: prefixes,
                existingFileNames: existingNames
            )
            for name in candidates {
                let url = directory.appendingPathComponent(name)
                if let data = try? Data(contentsOf: url), isValidCachePNG(data) {
                    images[key] = data
                    break
                }
            }
        }

        return KeypadThemeState(
            containerPath: container.path,
            telephonyPath: directory.path,
            regCode: regCode,
            images: images
        )
    }

    static func apply(images: [KeypadKey: Data]) throws {
        guard !images.isEmpty else { return }

        // Decode all user images up front so invalid input fails before any
        // cache file is touched.
        var decoded: [KeypadKey: UIImage] = [:]
        for (key, data) in images {
            guard !data.isEmpty, let image = UIImage(data: data) else {
                throw KeypadThemeError.imageInvalid
            }
            decoded[key] = image
        }

        let (container, directory, regCode, grant) = try resolve()
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }

        try SandboxAccess.withGrant(directory: directory.path, writable: true) {
            let directoryPath = directory.path
            let existingNames = (try? FileManager.default.contentsOfDirectory(atPath: directoryPath)) ?? []
            let prefixes = candidatePrefixes(existingNames: existingNames, savedPrefix: regCode)

            // Validate target cache PNGs once: PNG magic header + non-empty +
            // decodable image. Zero-byte placeholders / corrupted files are
            // excluded from replacement candidates.
            var validExistingPNG: [String: Data] = [:]
            for name in existingNames where KPZKeypadCore.isPNGFileName(name) {
                let url = directory.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url), isValidCachePNG(data) else { continue }
                validExistingPNG[name] = data
            }

            var replacedPaths: [String] = []
            var appliedTargets = Set(UserDefaults.standard.stringArray(forKey: appliedTargetsKey) ?? [])
            let orderedKeys = decoded.keys.sorted { $0.rawValue < $1.rawValue }

            for key in orderedKeys {
                guard let sourceImage = decoded[key] else { continue }
                // Never synthesize theoretical filenames: replace ONLY matching
                // PNG files that already exist in the target cache directory.
                let matchedNames = KPZKeypadCore.matchingExistingFileNames(
                    keyFragment: key.fileKey,
                    variantSuffixes: KeypadKey.variants,
                    prefixes: prefixes,
                    existingFileNames: Array(validExistingPNG.keys)
                )
                for name in matchedNames {
                    guard let originalData = validExistingPNG[name] else { continue }
                    let targetURL = directory.appendingPathComponent(name)
                    let pixelSize = originalPixelSize(of: originalData)
                    let size = KPZKeypadCore.targetPixelSize(
                        originalPixelWidth: pixelSize.width,
                        originalPixelHeight: pixelSize.height
                    )
                    let outputData = try renderPNG(image: sourceImage, pixelWidth: size.width, pixelHeight: size.height)
                    do {
                        try VerifiedFileWriter.write(
                            outputData,
                            to: targetURL,
                            feature: .keypad,
                            reason: "keypad apply \(key.rawValue)",
                            containerPath: container.path,
                            atomicReplace: false
                        )
                    } catch {
                        throw KeypadThemeError.writeFailed
                    }
                    replacedPaths.append(targetURL.path)
                    appliedTargets.insert(targetURL.path)
                }
            }

            // Nothing existing was replaced: ask the user to cycle a keyboard
            // theme in Settings first so TelephonyUI populates real key PNGs.
            guard !replacedPaths.isEmpty else {
                throw KeypadThemeError.noReplaceableFiles
            }

            UserDefaults.standard.set(Array(appliedTargets), forKey: appliedTargetsKey)
        }
    }

    static func reset() throws {
        let (_, directory, _, grant) = try resolve()
        defer {
            if grant >= 0 { SandboxAccess.release(grant) }
        }

        let restoredRecords = BackupCenter.shared.records(feature: .keypad)
            .filter { $0.kind == .original }
        var restoredPaths = Set<String>()
        for record in restoredRecords {
            let parent = URL(fileURLWithPath: record.targetPath).deletingLastPathComponent().path
            guard parent == directory.path else { continue }
            do {
                try BackupCenter.shared.restore(record)
                restoredPaths.insert(record.targetPath)
            } catch {
                throw KeypadThemeError.noBackup
            }
        }

        let applied = Set(UserDefaults.standard.stringArray(forKey: appliedTargetsKey) ?? [])
        let fileManager = FileManager.default
        var failedRemoval = false
        for path in applied.sorted() where (path as NSString).deletingLastPathComponent == directory.path {
            // Never delete files for which an original backup was restored.
            guard !restoredPaths.contains(path) else { continue }
            if fileManager.fileExists(atPath: path) {
                // Only legacy leftovers created by older builds (which created
                // non-existent key files) may be removed here.
                do {
                    try fileManager.removeItem(atPath: path)
                } catch {
                    failedRemoval = true
                }
            }
        }
        if failedRemoval || (restoredPaths.isEmpty && applied.isEmpty) {
            throw KeypadThemeError.noBackup
        }

        UserDefaults.standard.removeObject(forKey: appliedTargetsKey)
        UserDefaults.standard.removeObject(forKey: "keypad.defaultPrefix")
    }

    // MARK: - Private helpers

    private static func isValidCachePNG(_ data: Data) -> Bool {
        KPZKeypadCore.isValidPNGHeader(data) && UIImage(data: data) != nil
    }

    private static func originalPixelSize(of data: Data) -> (width: Int, height: Int) {
        guard let image = UIImage(data: data) else { return (0, 0) }
        if let cgImage = image.cgImage {
            return (cgImage.width, cgImage.height)
        }
        return (Int(image.size.width * image.scale), Int(image.size.height * image.scale))
    }

    /// Renders at exact target pixel dimensions (`scale = 1` overrides device
    /// 2x/3x screen scale) and encodes as PNG, eliminating legacy fixed-size or
    /// 80%-scaled artifacts. Matches upstream rule: output is always PNG, never
    /// JPEG.
    private static func renderPNG(image: UIImage, pixelWidth: Int, pixelHeight: Int) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: pixelWidth, height: pixelHeight),
            format: format
        )
        let output = renderer.image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        }
        guard let data = output.pngData(), KPZKeypadCore.isValidPNGHeader(data) else {
            throw KeypadThemeError.writeFailed
        }
        return data
    }

    private static func candidatePrefixes(existingNames: [String], savedPrefix: String) -> [String] {
        let discovered: [String] = existingNames.compactMap { name in
            guard let parsed = KPZKeypadCore.parseDialerKeyToken(name) else { return nil }
            return parsed.prefix
        }
        return KPZKeypadCore.candidatePrefixes(
            discovered: discovered,
            preferredLanguages: Locale.preferredLanguages,
            savedPrefix: savedPrefix
        )
    }

    private static func resolve() throws -> (container: URL, directory: URL, regCode: String, grant: Int64) {
        let container: String
        if let resolved = ContainerStore.resolveAppContainerPath(bundleID: bundleID),
           ContainerStore.isApplicationContainerPath(resolved) {
            container = resolved
        } else if let mapped = ContainerStore.launchServicesSnapshot()?
                    .containerPath(forBundleID: bundleID),
                  ContainerStore.isApplicationContainerPath(mapped) {
            container = mapped
        } else {
            throw KeypadThemeError.phoneAppUnavailable
        }

        let grant = ContainerStore.grantContainerAccess(container)
        if grant < 0, SandboxAccess.backend != .kernel {
            throw KeypadThemeError.accessDenied
        }
        let containerURL = URL(fileURLWithPath: container, isDirectory: true)

        do {
            let cachesURL = containerURL.appendingPathComponent("Library/Caches", isDirectory: true)
            let cacheEntries = (try? FileManager.default.contentsOfDirectory(
                at: cachesURL,
                includingPropertiesForKeys: [URLResourceKey.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            var directoryNames: [String] = []
            for entry in cacheEntries {
                guard entry.lastPathComponent.hasPrefix(KPZKeypadCore.telephonyDirectoryPrefix) else { continue }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue else { continue }
                directoryNames.append(entry.lastPathComponent)
            }

            guard let chosenName = KPZKeypadCore.preferredTelephonyDirectoryName(in: directoryNames) else {
                throw KeypadThemeError.telephonyCacheUnavailable
            }
            let directory = cachesURL.appendingPathComponent(chosenName)

            let existingNames = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            let discovered = existingNames.compactMap { KPZKeypadCore.parseDialerKeyToken($0)?.prefix }
            let uniqueDiscovered = discovered.reduce(into: [String]()) { acc, item in
                if !acc.contains(item) { acc.append(item) }
            }
            let regCode = uniqueDiscovered.first ?? "other"
            return (containerURL, directory, regCode, grant)
        } catch let error as KeypadThemeError {
            if grant >= 0 { SandboxAccess.release(grant) }
            throw error
        } catch {
            if grant >= 0 { SandboxAccess.release(grant) }
            throw KeypadThemeError.telephonyCacheUnavailable
        }
    }
}
