import Foundation
import Darwin

enum FileManagerOperationError: Error, Equatable, LocalizedError {
    case invalidName
    case nameTooLong
    case itemAlreadyExists
    case sourceMissing
    case destinationMissing
    case sourceIsDirectory
    case destinationIsDirectory
    case destinationNotDirectory
    case symbolicLinkUnsupported
    case recursiveDestination
    case sourceTooLarge
    case cannotCreate
    case cannotRename
    case cannotDelete
    case cannotImport
    case cannotCopy
    case cannotMove
    case cannotArchive
    case cannotExtract
    case unsafeArchive
    case insufficientSpace
    case readOnlyDenied
    case protectedPath
    case sqliteSidecarStandalone
    case databaseBusy

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Enter a valid file or folder name."
        case .nameTooLong: return "The name is too long."
        case .itemAlreadyExists: return "An item with this name already exists."
        case .sourceMissing: return "The selected source file is unavailable."
        case .destinationMissing: return "The destination no longer exists."
        case .sourceIsDirectory: return "Select a file, not a folder."
        case .destinationIsDirectory: return "A folder with this name already exists."
        case .destinationNotDirectory: return "The destination is not a folder."
        case .symbolicLinkUnsupported: return "Symbolic links are not supported."
        case .recursiveDestination: return "A folder cannot be copied or moved into itself."
        case .sourceTooLarge: return "The selected file is too large."
        case .cannotCreate: return "The item could not be created."
        case .cannotRename: return "The item could not be renamed."
        case .cannotDelete: return "The item could not be deleted."
        case .cannotImport: return "The file could not be imported safely."
        case .cannotCopy: return "The selected items could not be copied."
        case .cannotMove: return "The selected items could not be moved."
        case .cannotArchive: return "The ZIP archive could not be created."
        case .cannotExtract: return "The ZIP archive could not be extracted."
        case .unsafeArchive: return "The ZIP archive contains unsafe or unsupported entries."
        case .insufficientSpace: return "There is not enough free space to extract this archive."
        case .readOnlyDenied: return "browser.error_read_only"
        case .protectedPath: return "browser.error_protected_path"
        case .sqliteSidecarStandalone: return "browser.error_sqlite_family"
        case .databaseBusy: return NSLocalizedString("avx.error.databaseBusy", value: "The database is currently in use by an app. Quit the app before modifying, replacing, or deleting its database files.", comment: "Active SQLite database lock")
        }
    }
}

enum FileTransferMode: Equatable {
    case copy
    case move
}

enum FileConflictPolicy: Equatable {
    case fail
    case replace
    case keepBoth
}

enum FileTransferDisposition: Equatable {
    case copied
    case moved
    case replaced
    case renamed
}

struct FileTransferResult: Equatable {
    let sourceURL: URL
    let destinationURL: URL
    let disposition: FileTransferDisposition
}

struct FileArchiveResult: Equatable {
    let archiveURL: URL
    let entryCount: Int
    let sourceBytes: Int64
}

enum FileImportDisposition: Equatable {
    case imported
    case replaced
}

struct FileImportResult: Equatable {
    let destinationURL: URL
    let byteCount: Int64
    let disposition: FileImportDisposition
}

struct FileImportSession: Equatable {
    let destinationDirectory: URL
    private(set) var pendingSourceURLs: [URL]
    private(set) var replaceAll = false
    private(set) var importedCount = 0
    private(set) var replacedCount = 0
    private(set) var failedCount = 0
    private(set) var isCancelled = false

    init(destinationDirectory: URL, sourceURLs: [URL]) {
        self.destinationDirectory = destinationDirectory
        self.pendingSourceURLs = sourceURLs
    }

    var isComplete: Bool { pendingSourceURLs.isEmpty }

    mutating func takeNext() -> URL? {
        guard !pendingSourceURLs.isEmpty else { return nil }
        return pendingSourceURLs.removeFirst()
    }

    mutating func enableReplaceAll() {
        replaceAll = true
    }

    mutating func record(_ disposition: FileImportDisposition) {
        switch disposition {
        case .imported: importedCount += 1
        case .replaced: replacedCount += 1
        }
    }

    mutating func recordFailure() {
        failedCount += 1
    }

    mutating func cancel() {
        pendingSourceURLs.removeAll()
        isCancelled = true
    }
}

enum FileManagerService {
    private static let maximumNameByteCount = 255
    private static let copyChunkSize = 1_024 * 1_024

    static func validatedName(_ rawName: String) throws -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw FileManagerOperationError.invalidName
        }
        guard name.lengthOfBytes(using: .utf8) <= maximumNameByteCount else {
            throw FileManagerOperationError.nameTooLong
        }
        return name
    }

    static func destinationURL(
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try validateDirectory(directoryURL, fileManager: fileManager)
        let name = try validatedName(rawName)
        return directoryURL.appendingPathComponent(name, isDirectory: false)
    }

    static func createFile(
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> URL {
        try guardAllowedWrite(path: directoryURL.path, readOnly: readOnly)
        let destinationURL = try destinationURL(
            named: rawName,
            in: directoryURL,
            fileManager: fileManager
        )
        try guardAllowedWrite(path: destinationURL.path, readOnly: readOnly)
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        try createExclusiveFile(
            at: destinationURL,
            existingError: .itemAlreadyExists,
            failureError: .cannotCreate
        )
        return destinationURL
    }

    static func createFolder(
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> URL {
        try guardAllowedWrite(path: directoryURL.path, readOnly: readOnly)
        let destinationURL = try destinationURL(
            named: rawName,
            in: directoryURL,
            fileManager: fileManager
        )
        try guardAllowedWrite(path: destinationURL.path, readOnly: readOnly)
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        do {
            try fileManager.createDirectory(
                at: destinationURL,
                withIntermediateDirectories: false
            )
            return destinationURL
        } catch {
            throw FileManagerOperationError.cannotCreate
        }
    }

    static func renameItem(
        at sourceURL: URL,
        to rawName: String,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> URL {
        let requestedDestination = sourceURL.deletingLastPathComponent()
            .appendingPathComponent(rawName.trimmingCharacters(in: .whitespacesAndNewlines)).path
        return try withSQLiteWriteLocks(paths: [sourceURL.path, requestedDestination]) {
            try renameItemUnlocked(
                at: sourceURL, to: rawName, fileManager: fileManager, readOnly: readOnly
            )
        }
    }

    private static func renameItemUnlocked(
        at sourceURL: URL,
        to rawName: String,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> URL {
        let sourcePath = sourceURL.standardizedFileURL.path
        try guardAllowedWrite(path: sourcePath, readOnly: readOnly, mutatingFolder: true)
        var sourceStat = stat()
        guard lstat(sourcePath, &sourceStat) == 0 else {
            throw FileManagerOperationError.sourceMissing
        }
        let destinationURL = try destinationURL(
            named: rawName,
            in: sourceURL.deletingLastPathComponent(),
            fileManager: fileManager
        )
        let destinationPath = destinationURL.standardizedFileURL.path
        try guardAllowedWrite(path: destinationPath, readOnly: readOnly, mutatingFolder: true)
        if destinationURL.standardizedFileURL == sourceURL.standardizedFileURL {
            return sourceURL
        }

        if SQLiteSidecarPolicy.groupRootPath(for: sourcePath) != nil {
            throw FileManagerOperationError.sqliteSidecarStandalone
        }
        if SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: sourcePath) {
            let pairs = try familyRenamePairs(
                mainPath: sourcePath,
                newMainPath: destinationPath,
                allowExistingDestination: false
            )
            try executeRenamePairs(pairs, failureError: .cannotRename)
            return destinationURL
        }

        // Darwin rename(2) moves the directory entry itself — if source is a
        // symlink the link is renamed and its target is never followed.
        guard sourcePath.withCString({ oldC in
            destinationPath.withCString { newC in rename(oldC, newC) }
        }) == 0 else {
            throw FileManagerOperationError.cannotRename
        }
        return destinationURL
    }

    static func deleteItem(
        at itemURL: URL,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws {
        try withSQLiteWriteLocks(paths: [itemURL.path]) {
            try deleteItemUnlocked(at: itemURL, fileManager: fileManager, readOnly: readOnly)
        }
    }

    private static func deleteItemUnlocked(
        at itemURL: URL,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws {
        let itemPath = itemURL.standardizedFileURL.path
        try guardAllowedWrite(path: itemPath, readOnly: readOnly, mutatingFolder: true)
        var itemStat = stat()
        guard lstat(itemPath, &itemStat) == 0 else {
            throw FileManagerOperationError.sourceMissing
        }
        let type = itemStat.st_mode & S_IFMT

        // Symlink (including dangling or pointing outside): unlinkat on the
        // parent dirfd removes the link itself and never touches its target.
        if type == S_IFLNK {
            try removeTreeSafely(atPath: itemPath)
            return
        }

        if SQLiteSidecarPolicy.groupRootPath(for: itemPath) != nil {
            throw FileManagerOperationError.sqliteSidecarStandalone
        }
        if SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: itemPath) {
            try deleteSQLiteFamily(mainPath: itemPath)
            return
        }

        if type == S_IFREG {
            try BackupCenter.shared.createVersionSnapshot(
                target: itemURL,
                feature: .file,
                reason: "delete \(itemURL.lastPathComponent)"
            )
        }
        try removeTreeSafely(atPath: itemPath)
    }

    static func transferItem(
        at sourceURL: URL,
        into directoryURL: URL,
        mode: FileTransferMode,
        conflictPolicy: FileConflictPolicy,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> FileTransferResult {
        let requestedDestination = directoryURL
            .appendingPathComponent(sourceURL.lastPathComponent).path
        return try withSQLiteWriteLocks(paths: [sourceURL.path, requestedDestination]) {
            try transferItemUnlocked(
                at: sourceURL,
                into: directoryURL,
                mode: mode,
                conflictPolicy: conflictPolicy,
                fileManager: fileManager,
                readOnly: readOnly
            )
        }
    }

    private static func transferItemUnlocked(
        at sourceURL: URL,
        into directoryURL: URL,
        mode: FileTransferMode,
        conflictPolicy: FileConflictPolicy,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> FileTransferResult {
        let source = sourceURL.standardizedFileURL
        let destinationDirectory = directoryURL.standardizedFileURL
        try guardAllowedWrite(path: destinationDirectory.path, readOnly: readOnly)
        if mode == .move {
            try guardAllowedWrite(path: source.path, readOnly: readOnly, mutatingFolder: true)
        }
        let sourceValues = try values(
            for: source,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        try validateDirectory(destinationDirectory, fileManager: fileManager)
        if !(mode == .move && sourceValues.isSymbolicLink == false && sourceValues.isDirectory != true
              && SQLiteSidecarPolicy.isFamilyMember(path: source.path)) {
            try validateNoSymbolicLinks(in: source, fileManager: fileManager)
        }

        if sourceValues.isDirectory == true {
            let sourcePath = source.path.hasSuffix("/") ? source.path : source.path + "/"
            let destinationPath = destinationDirectory.path.hasSuffix("/")
                ? destinationDirectory.path
                : destinationDirectory.path + "/"
            guard destinationDirectory.path != source.path,
                  !destinationPath.hasPrefix(sourcePath) else {
                throw FileManagerOperationError.recursiveDestination
            }
        }

        let requestedDestination = destinationDirectory.appendingPathComponent(
            source.lastPathComponent,
            isDirectory: sourceValues.isDirectory == true
        )
        if mode == .move,
           source.standardizedFileURL == requestedDestination.standardizedFileURL {
            return FileTransferResult(
                sourceURL: source,
                destinationURL: requestedDestination,
                disposition: .moved
            )
        }
        let destinationExists = fileManager.fileExists(atPath: requestedDestination.path)
        let destination: URL
        let replacing: Bool
        if destinationExists {
            switch conflictPolicy {
            case .fail:
                throw FileManagerOperationError.itemAlreadyExists
            case .replace:
                destination = requestedDestination
                replacing = true
            case .keepBoth:
                destination = uniqueDestinationURL(
                    for: requestedDestination,
                    isDirectory: sourceValues.isDirectory == true,
                    fileManager: fileManager
                )
                replacing = false
            }
        } else {
            destination = requestedDestination
            replacing = false
        }
        try guardAllowedWrite(path: destination.path, readOnly: readOnly)

        if mode == .move, SQLiteSidecarPolicy.isFamilyMember(path: source.path) {
            guard SQLiteSidecarPolicy.groupRootPath(for: source.path) == nil else {
                throw FileManagerOperationError.sqliteSidecarStandalone
            }
            try guardAllowedWrite(path: destination.path, readOnly: readOnly, mutatingFolder: true)
            try moveSQLiteFamily(
                mainPath: source.path,
                destinationMainPath: destination.path,
                replacing: replacing
            )
            return FileTransferResult(
                sourceURL: source,
                destinationURL: destination,
                disposition: .moved
            )
        }

        do {
            switch mode {
            case .copy:
                try copyItemSafely(
                    source,
                    to: destination,
                    replacing: replacing,
                    fileManager: fileManager
                )
            case .move:
                try moveItemSafely(
                    source,
                    to: destination,
                    replacing: replacing,
                    fileManager: fileManager
                )
            }
        } catch let error as GrantFailure {
            // Attribution from the retry layer (second failure after a
            // re-grant) must reach the View untranslated.
            throw error
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            throw mode == .copy
                ? FileManagerOperationError.cannotCopy
                : FileManagerOperationError.cannotMove
        }

        let disposition: FileTransferDisposition
        if replacing {
            disposition = .replaced
        } else if destination != requestedDestination {
            disposition = .renamed
        } else {
            disposition = mode == .copy ? .copied : .moved
        }
        return FileTransferResult(
            sourceURL: source,
            destinationURL: destination,
            disposition: disposition
        )
    }

    static func createZIPArchive(
        containing sourceURLs: [URL],
        named rawName: String,
        in directoryURL: URL,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> FileArchiveResult {
        try guardAllowedWrite(path: directoryURL.path, readOnly: readOnly)
        try validateDirectory(directoryURL, fileManager: fileManager)
        var name = try validatedName(rawName)
        if (name as NSString).pathExtension.lowercased() != "zip" {
            name += ".zip"
        }
        let destination = directoryURL.appendingPathComponent(name)
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw FileManagerOperationError.itemAlreadyExists
        }
        do {
            let result = try ZIPArchiveWriter.write(
                items: sourceURLs,
                to: destination,
                fileManager: fileManager
            )
            return FileArchiveResult(
                archiveURL: destination,
                entryCount: result.entryCount,
                sourceBytes: result.sourceBytes
            )
        } catch let error as ZIPArchiveWriterError {
            switch error {
            case .symbolicLinkUnsupported:
                throw FileManagerOperationError.symbolicLinkUnsupported
            case .emptySelection, .invalidSource, .duplicateEntry, .archiveTooLarge, .writeFailed:
                throw FileManagerOperationError.cannotArchive
            }
        } catch {
            throw FileManagerOperationError.cannotArchive
        }
    }

    static func importFile(
        _ sourceURL: URL,
        into directoryURL: URL,
        replaceExisting: Bool,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> FileImportResult {
        let destinationPath = directoryURL
            .appendingPathComponent(sourceURL.lastPathComponent).path
        return try withSQLiteWriteLocks(paths: [destinationPath]) {
            try importFileUnlocked(
                sourceURL,
                into: directoryURL,
                replaceExisting: replaceExisting,
                fileManager: fileManager,
                readOnly: readOnly
            )
        }
    }

    private static func importFileUnlocked(
        _ sourceURL: URL,
        into directoryURL: URL,
        replaceExisting: Bool,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> FileImportResult {
        try guardAllowedWrite(path: directoryURL.path, readOnly: readOnly)
        let sourceValues = try values(
            for: sourceURL,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard sourceValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard sourceValues.isDirectory != true else {
            throw FileManagerOperationError.sourceIsDirectory
        }
        let destinationURL = try destinationURL(
            named: sourceURL.lastPathComponent,
            in: directoryURL,
            fileManager: fileManager
        )
        try guardAllowedWrite(path: destinationURL.path, readOnly: readOnly)
        if fileManager.fileExists(atPath: destinationURL.path) {
            guard replaceExisting else {
                throw FileManagerOperationError.itemAlreadyExists
            }
            let destinationValues = try values(
                for: destinationURL,
                missingError: .destinationMissing,
                fileManager: fileManager
            )
            guard destinationValues.isSymbolicLink != true else {
                throw FileManagerOperationError.symbolicLinkUnsupported
            }
            guard destinationValues.isDirectory != true else {
                throw FileManagerOperationError.destinationIsDirectory
            }
            do {
                let result = try FileReplacementService.replace(
                    target: destinationURL,
                    with: sourceURL,
                    fileManager: fileManager,
                    readOnly: readOnly
                )
                return FileImportResult(
                    destinationURL: destinationURL,
                    byteCount: result.byteCount,
                    disposition: .replaced
                )
            } catch let error as FileReplacementError {
                switch error {
                case .sourceMissing: throw FileManagerOperationError.sourceMissing
                case .sourceIsDirectory: throw FileManagerOperationError.sourceIsDirectory
                case .sourceTooLarge: throw FileManagerOperationError.sourceTooLarge
                case .symbolicLinkUnsupported: throw FileManagerOperationError.symbolicLinkUnsupported
                case .readOnlyDenied: throw FileManagerOperationError.readOnlyDenied
                case .protectedPath: throw FileManagerOperationError.protectedPath
                default: throw FileManagerOperationError.cannotImport
                }
            } catch {
                throw FileManagerOperationError.cannotImport
            }
        }

        let stagingURL = directoryURL.appendingPathComponent(
            ".3106-import-\(UUID().uuidString)",
            isDirectory: false
        )
        try createExclusiveFile(
            at: stagingURL,
            existingError: .cannotImport,
            failureError: .cannotImport
        )
        defer { try? fileManager.removeItem(at: stagingURL) }

        let copiedByteCount = try copyFile(
            from: sourceURL,
            to: stagingURL
        )
        guard renamex_np(
            stagingURL.path,
            destinationURL.path,
            UInt32(RENAME_EXCL)
        ) == 0 else {
            if errno == EEXIST {
                throw FileManagerOperationError.itemAlreadyExists
            }
            throw FileManagerOperationError.cannotImport
        }
        return FileImportResult(
            destinationURL: destinationURL,
            byteCount: copiedByteCount,
            disposition: .imported
        )
    }

    static func extractZIPArchive(
        _ archiveURL: URL,
        into directoryURL: URL,
        fileManager: FileManager = .default,
        readOnly: Bool = false
    ) throws -> ZIPArchiveExtractionResult {
        try guardAllowedWrite(path: directoryURL.path, readOnly: readOnly)
        do {
            return try ZIPArchiveExtractor.extract(
                archiveURL: archiveURL,
                into: directoryURL,
                fileManager: fileManager
            )
        } catch let error as ZIPArchiveExtractorError {
            switch error {
            case .symbolicLinkUnsupported:
                throw FileManagerOperationError.symbolicLinkUnsupported
            case .invalidArchive:
                throw FileManagerOperationError.unsafeArchive
            case .insufficientSpace:
                throw FileManagerOperationError.insufficientSpace
            case .extractionFailed:
                throw FileManagerOperationError.cannotExtract
            }
        } catch {
            throw FileManagerOperationError.cannotExtract
        }
    }

    private static func validateDirectory(
        _ directoryURL: URL,
        fileManager: FileManager
    ) throws {
        let directoryValues = try values(
            for: directoryURL,
            missingError: .destinationMissing,
            fileManager: fileManager
        )
        guard directoryValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard directoryValues.isDirectory == true else {
            throw FileManagerOperationError.destinationNotDirectory
        }
    }

    private static func validateNoSymbolicLinks(
        in sourceURL: URL,
        fileManager: FileManager
    ) throws {
        let rootValues = try values(
            for: sourceURL,
            missingError: .sourceMissing,
            fileManager: fileManager
        )
        guard rootValues.isSymbolicLink != true else {
            throw FileManagerOperationError.symbolicLinkUnsupported
        }
        guard rootValues.isDirectory == true else { return }
        var enumerationFailed = false
        guard let enumerator = fileManager.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else {
            throw FileManagerOperationError.sourceMissing
        }
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                throw FileManagerOperationError.symbolicLinkUnsupported
            }
        }
        guard !enumerationFailed else {
            throw FileManagerOperationError.sourceMissing
        }
    }

    private static func uniqueDestinationURL(
        for requestedURL: URL,
        isDirectory: Bool,
        fileManager: FileManager
    ) -> URL {
        let directory = requestedURL.deletingLastPathComponent()
        let originalName = requestedURL.lastPathComponent
        let pathExtension = isDirectory ? "" : (originalName as NSString).pathExtension
        let baseName: String
        if pathExtension.isEmpty {
            baseName = originalName
        } else {
            baseName = (originalName as NSString).deletingPathExtension
        }
        var suffix = 2
        while true {
            let candidateName = pathExtension.isEmpty
                ? "\(baseName) \(suffix)"
                : "\(baseName) \(suffix).\(pathExtension)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: isDirectory)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }

    private static func copyItemSafely(
        _ sourceURL: URL,
        to destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        // iOS 27 hardening (spec 02-00-ios27-grant-hardening D-05): a
        // permission denial during a copy usually means a stale or read-only
        // token for the destination directory. Drop the token cache,
        // re-grant the destination's parent, retry once; every other error
        // keeps the existing cannotCopy semantics.
        do {
            try copyItemOnce(
                sourceURL,
                to: destinationURL,
                replacing: replacing,
                fileManager: fileManager
            )
        } catch {
            guard GrantRetry.isPermissionDenied(error),
                  SandboxAccess.backend == .worseQuery else {
                throw error is FileManagerOperationError
                    ? error
                    : FileManagerOperationError.cannotCopy
            }
            SandboxAccess.invalidateWorseQueryCache()
            let grantCode = ContainerStore.grantContainerAccess(
                destinationURL.deletingLastPathComponent().path
            )
            do {
                try copyItemOnce(
                    sourceURL,
                    to: destinationURL,
                    replacing: replacing,
                    fileManager: fileManager
                )
            } catch {
                throw GrantFailure.writeDenied(
                    errno: GrantRetry.errno(of: error),
                    path: destinationURL.deletingLastPathComponent().path,
                    grantCode: grantCode
                )
            }
        }
    }

    private static func copyItemOnce(
        _ sourceURL: URL,
        to destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        let staging = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".3106-copy-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staging) }
        do {
            try fileManager.copyItem(at: sourceURL, to: staging)
            try installStagingItem(
                staging,
                at: destinationURL,
                replacing: replacing,
                fileManager: fileManager
            )
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            // Permission errors must reach the retry layer in copyItemSafely
            // unfolded — FileManager reports EPERM/EACCES as CocoaError
            // 513/257, which the old fold here swallowed into cannotCopy.
            if GrantRetry.isPermissionDenied(error) { throw error }
            throw FileManagerOperationError.cannotCopy
        }
    }

    private static func moveItemSafely(
        _ sourceURL: URL,
        to destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        if !replacing {
            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                return
            } catch {
                do {
                    try copyItemSafely(
                        sourceURL,
                        to: destinationURL,
                        replacing: false,
                        fileManager: fileManager
                    )
                    try removeTreeSafely(atPath: sourceURL.path)
                    return
                } catch let error as GrantFailure {
                    try? removeTreeSafely(atPath: destinationURL.path)
                    throw error
                } catch {
                    try? removeTreeSafely(atPath: destinationURL.path)
                    throw FileManagerOperationError.cannotMove
                }
            }
        }

        // iOS 27 hardening (spec D-05): same permission-denial self-heal as
        // copyItemSafely — the displacement state is fully restored by
        // moveReplacingOnce before it throws, so the retry starts clean.
        do {
            try moveReplacingOnce(
                sourceURL,
                to: destinationURL,
                fileManager: fileManager
            )
        } catch {
            guard GrantRetry.isPermissionDenied(error),
                  SandboxAccess.backend == .worseQuery else {
                throw error is FileManagerOperationError
                    ? error
                    : FileManagerOperationError.cannotMove
            }
            SandboxAccess.invalidateWorseQueryCache()
            let grantCode = ContainerStore.grantContainerAccess(
                destinationURL.deletingLastPathComponent().path
            )
            do {
                try moveReplacingOnce(
                    sourceURL,
                    to: destinationURL,
                    fileManager: fileManager
                )
            } catch {
                throw GrantFailure.writeDenied(
                    errno: GrantRetry.errno(of: error),
                    path: destinationURL.deletingLastPathComponent().path,
                    grantCode: grantCode
                )
            }
        }
    }

    private static func moveReplacingOnce(
        _ sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) throws {
        let backup = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".3106-displaced-\(UUID().uuidString)")
        do {
            try fileManager.moveItem(at: destinationURL, to: backup)
            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                // Installing the requested item is the operation's commit point.
                // A stale backup is safer than reporting a failed move after the
                // source has already changed locations.
                try? fileManager.removeItem(at: backup)
            } catch {
                if !fileManager.fileExists(atPath: destinationURL.path) {
                    try? fileManager.moveItem(at: backup, to: destinationURL)
                }
                // Permission errors must reach the retry layer unfolded.
                if GrantRetry.isPermissionDenied(error) { throw error }
                throw FileManagerOperationError.cannotMove
            }
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            if GrantRetry.isPermissionDenied(error) { throw error }
            throw FileManagerOperationError.cannotMove
        }
    }

    private static func installStagingItem(
        _ stagingURL: URL,
        at destinationURL: URL,
        replacing: Bool,
        fileManager: FileManager
    ) throws {
        guard replacing else {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            return
        }
        let backup = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".3106-displaced-\(UUID().uuidString)")
        try fileManager.moveItem(at: destinationURL, to: backup)
        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            try? fileManager.removeItem(at: backup)
        } catch {
            if !fileManager.fileExists(atPath: destinationURL.path) {
                try? fileManager.moveItem(at: backup, to: destinationURL)
            }
            throw FileManagerOperationError.cannotCopy
        }
    }

    private struct ItemAttributes {
        let isDirectory: Bool?
        let isSymbolicLink: Bool?
        let fileSize: Int?
    }

    /// One lstat(2) supplies type and size together instead of fileExists +
    /// resourceValues (two syscalls plus Obj-C bridging per item).
    private static func values(
        for url: URL,
        missingError: FileManagerOperationError,
        fileManager: FileManager
    ) throws -> ItemAttributes {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw missingError }
        let kind = info.st_mode & S_IFMT
        return ItemAttributes(
            isDirectory: kind == S_IFDIR,
            isSymbolicLink: kind == S_IFLNK,
            fileSize: kind == S_IFREG ? Int(clamping: info.st_size) : nil
        )
    }

    /// Single-pass directory listing for large folders: one readdir stream and
    /// one non-following stat per child, then a single in-memory sort. Does not
    /// change any existing public return type.
    static func listDirectoryEntries(
        at directoryURL: URL,
        fileManager: FileManager = .default
    ) throws -> [FileEntry] {
        try validateDirectory(directoryURL, fileManager: fileManager)
        guard let directory = opendir(directoryURL.path) else {
            throw FileManagerOperationError.sourceMissing
        }
        defer { closedir(directory) }
        let descriptor = dirfd(directory)
        var entries: [FileEntry] = []
        while let rawEntry = readdir(directory) {
            var nameBuffer = rawEntry.pointee.d_name
            let name = withUnsafePointer(to: &nameBuffer) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR || kind == S_IFLNK else { continue }
            let path = (directoryURL.path as NSString).appendingPathComponent(name)
            let seconds = TimeInterval(info.st_mtimespec.tv_sec)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
            entries.append(FileEntry(
                name: name,
                path: path,
                isDirectory: kind == S_IFDIR,
                size: kind == S_IFREG ? Int64(clamping: info.st_size) : 0,
                modifiedAt: Date(timeIntervalSince1970: seconds)
            ))
        }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func copyFile(from sourceURL: URL, to stagingURL: URL) throws -> Int64 {
        do {
            let source = try FileHandle(forReadingFrom: sourceURL)
            let staging = try FileHandle(forWritingTo: stagingURL)
            defer {
                try? source.close()
                try? staging.close()
            }
            var copiedByteCount: Int64 = 0
            while let data = try source.read(upToCount: copyChunkSize), !data.isEmpty {
                let (nextCount, overflow) = copiedByteCount.addingReportingOverflow(Int64(data.count))
                guard !overflow else {
                    throw FileManagerOperationError.sourceTooLarge
                }
                copiedByteCount = nextCount
                try staging.write(contentsOf: data)
            }
            try staging.synchronize()
            return copiedByteCount
        } catch let error as FileManagerOperationError {
            throw error
        } catch {
            throw FileManagerOperationError.cannotImport
        }
    }

    private static func createExclusiveFile(
        at url: URL,
        existingError: FileManagerOperationError,
        failureError: FileManagerOperationError
    ) throws {
        let descriptor = open(
            url.path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            S_IRUSR | S_IWUSR
        )
        guard descriptor >= 0 else {
            if errno == EEXIST { throw existingError }
            throw failureError
        }
        guard close(descriptor) == 0 else {
            try? FileManager.default.removeItem(at: url)
            throw failureError
        }
    }

    // MARK: - Path safety gate & family / nofollow deletion helpers

    /// Unified service-layer write/delete gate. Checks both the raw and the
    /// canonicalized spelling against `FileEditSafetyPolicy.blockedReason`,
    /// protects container structure roots / 3106 backup roots from folder
    /// rename/move/delete, and enforces `readOnly` on every mutating entry.
    /// Acquires non-blocking exclusive flock guards on existing SQLite main
    /// databases associated with the supplied paths and holds them through body.
    private static func withSQLiteWriteLocks<T>(
        paths: [String],
        body: () throws -> T
    ) throws -> T {
        var mainPaths = Set<String>()
        for path in paths {
            let standardized = (path as NSString).standardizingPath
            if let groupMain = SQLiteSidecarPolicy.groupRootPath(for: standardized) {
                mainPaths.insert(groupMain)
            } else if SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: standardized) {
                mainPaths.insert(standardized)
            }
        }
        guard !mainPaths.isEmpty else { return try body() }

        var descriptors: [Int32] = []
        defer {
            for descriptor in descriptors.reversed() {
                _ = flock(descriptor, LOCK_UN)
                close(descriptor)
            }
        }
        for mainPath in mainPaths.sorted() {
            var info = stat()
            guard lstat(mainPath, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else { continue }
            let descriptor = open(mainPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                close(descriptor)
                if code == EWOULDBLOCK || code == EAGAIN {
                    throw FileManagerOperationError.databaseBusy
                }
                continue
            }
            descriptors.append(descriptor)
        }
        return try body()
    }

    static func guardAllowedWrite(
        path: String,
        readOnly: Bool,
        mutatingFolder: Bool = false
    ) throws {
        guard !readOnly else { throw FileManagerOperationError.readOnlyDenied }
        guard !AVXVaultCore.isProtectedContainerMetadataPath(path) else {
            throw FileManagerOperationError.protectedPath
        }
        guard FileEditSafetyPolicy.blockedReason(for: path) == nil else {
            throw FileManagerOperationError.protectedPath
        }
        let canonical = FileEditSafetyPolicy.canonicalizedPath(path)
        if canonical != path {
            guard !AVXVaultCore.isProtectedContainerMetadataPath(canonical) else {
                throw FileManagerOperationError.protectedPath
            }
            guard FileEditSafetyPolicy.blockedReason(for: canonical) == nil else {
                throw FileManagerOperationError.protectedPath
            }
        }
        let backupRoot = BackupCenter.shared.rootURL.standardizedFileURL.path
        let selfBackupDir = ((FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask
        ).first?.path ?? "") as NSString).appendingPathComponent("3106")
        for ownRoot in [backupRoot, selfBackupDir].filter({ !$0.isEmpty }) {
            if path == ownRoot || path.hasPrefix(ownRoot + "/")
                || canonical == ownRoot || canonical.hasPrefix(ownRoot + "/") {
                throw FileManagerOperationError.protectedPath
            }
        }
        if mutatingFolder {
            if FileEditSafetyPolicy.protectedContainerFolderReason(for: path) != nil
                || FileEditSafetyPolicy.protectedContainerFolderReason(for: canonical) != nil {
                throw FileManagerOperationError.protectedPath
            }
        }
    }

    private static func lstatPathExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// Deletes a file, symlink (link itself), or directory tree without ever
    /// following symlinks, using parent-dirfd `unlinkat` and max depth 128.
    static func removeTreeSafely(atPath path: String) throws {
        let standardized = (path as NSString).standardizingPath
        guard standardized.hasPrefix("/"), standardized != "/" else {
            throw FileManagerOperationError.protectedPath
        }
        let parentPath = (standardized as NSString).deletingLastPathComponent
        let baseName = (standardized as NSString).lastPathComponent
        let parent = parentPath.isEmpty ? "/" : parentPath
        var lst = stat()
        guard lstat(standardized, &lst) == 0 else {
            throw FileManagerOperationError.sourceMissing
        }

        func unlinkPass() throws {
            let parentFD = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parentFD >= 0 else { throw FileManagerOperationError.cannotDelete }
            defer { close(parentFD) }
            try unlinkEntryAt(dirfd: parentFD, name: baseName, depth: 0)
        }

        do {
            try unlinkPass()
        } catch {
            guard GrantRetry.isPermissionDenied(error),
                  SandboxAccess.backend == .worseQuery else {
                if let fmErr = error as? FileManagerOperationError { throw fmErr }
                throw FileManagerOperationError.cannotDelete
            }
            SandboxAccess.invalidateWorseQueryCache()
            let grantCode = ContainerStore.grantContainerAccess(parent)
            do {
                try unlinkPass()
            } catch {
                throw GrantFailure.writeDenied(
                    errno: GrantRetry.errno(of: error),
                    path: standardized,
                    grantCode: grantCode
                )
            }
        }
    }

    private static let maxTreeDeleteDepth = 128

    private static func unlinkEntryAt(
        dirfd: Int32,
        name: String,
        depth: Int
    ) throws {
        guard depth < maxTreeDeleteDepth else {
            throw FileManagerOperationError.cannotDelete
        }
        var st = stat()
        guard name.withCString({ fstatat(dirfd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            if errno == ENOENT { return }
            throw FileManagerOperationError.cannotDelete
        }
        let format = st.st_mode & S_IFMT
        if format == S_IFDIR {
            let childFD = name.withCString {
                openat(dirfd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard childFD >= 0 else { throw FileManagerOperationError.cannotDelete }
            var opened = stat()
            guard fstat(childFD, &opened) == 0,
                  (opened.st_mode & S_IFMT) == S_IFDIR,
                  opened.st_dev == st.st_dev,
                  opened.st_ino == st.st_ino else {
                close(childFD)
                throw FileManagerOperationError.cannotDelete
            }
            defer { close(childFD) }
            let iterationFD = dup(childFD)
            guard iterationFD >= 0, let dir = fdopendir(iterationFD) else {
                if iterationFD >= 0 { close(iterationFD) }
                throw FileManagerOperationError.cannotDelete
            }
            defer { closedir(dir) }
            var childNames: [String] = []
            while let entry = readdir(dir) {
                let childName = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if childName != "." && childName != ".." { childNames.append(childName) }
            }
            for childName in childNames {
                try unlinkEntryAt(dirfd: childFD, name: childName, depth: depth + 1)
            }
            guard name.withCString({ unlinkat(dirfd, $0, AT_REMOVEDIR) }) == 0 else {
                throw FileManagerOperationError.cannotDelete
            }
        } else {
            // Regular files and symlinks alike: unlinkat(..., 0) never follows links.
            guard name.withCString({ unlinkat(dirfd, $0, 0) }) == 0 else {
                throw FileManagerOperationError.cannotDelete
            }
        }
    }

    private static func deleteSQLiteFamily(mainPath: String) throws {
        if SQLiteSidecarPolicy.isSQLiteFile(path: mainPath) {
            _ = try? BackupCenter.shared.createVersionSnapshot(
                target: URL(fileURLWithPath: mainPath),
                feature: .file,
                reason: "delete SQLite family \( (mainPath as NSString).lastPathComponent )"
            )
        }
        let members = SQLiteSidecarPolicy.sqliteFamilyMembers(mainPath: mainPath).filter {
            lstatPathExists($0)
        }
        let dir = ((mainPath as NSString).deletingLastPathComponent as NSString)
        let token = UUID().uuidString
        var moved: [(from: String, to: String)] = []
        for (index, member) in members.enumerated() {
            try guardAllowedWrite(path: member, readOnly: false)
            var st = stat()
            guard lstat(member, &st) == 0, (st.st_mode & S_IFMT) != S_IFDIR else {
                throw FileManagerOperationError.cannotDelete
            }
            let quarantine = dir.appendingPathComponent(".3106-db-trash-\(token)-\(index)")
            if !moveEntry(from: member, to: quarantine) {
                for pair in moved.reversed() { _ = moveEntry(from: pair.to, to: pair.from) }
                throw FileManagerOperationError.cannotDelete
            }
            moved.append((from: member, to: quarantine))
        }
        // All members moved off their live names atomically together; unlink now.
        for pair in moved {
            _ = pair.to.withCString { unlink($0) }
        }
    }

    private static func familyRenamePairs(
        mainPath: String,
        newMainPath: String,
        allowExistingDestination: Bool
    ) throws -> [(from: String, to: String)] {
        let existing = SQLiteSidecarPolicy.sqliteFamilyMembers(mainPath: mainPath).filter {
            lstatPathExists($0)
        }
        let pairs = SQLiteSidecarPolicy.mappedFamilyRenames(
            from: mainPath,
            to: newMainPath,
            existingMembers: existing
        )
        for pair in pairs {
            try guardAllowedWrite(path: pair.from, readOnly: false)
            try guardAllowedWrite(path: pair.to, readOnly: false)
            if pair.to != pair.from, lstatPathExists(pair.to) {
                if allowExistingDestination, pair.to == newMainPath { continue }
                throw FileManagerOperationError.itemAlreadyExists
            }
        }
        return pairs
    }

    private static func executeRenamePairs(
        _ pairs: [(from: String, to: String)],
        failureError: FileManagerOperationError
    ) throws {
        var completed: [(from: String, to: String)] = []
        for pair in pairs {
            if moveEntry(from: pair.from, to: pair.to) {
                completed.append(pair)
                continue
            }
            for done in completed.reversed() {
                _ = moveEntry(from: done.to, to: done.from)
            }
            throw failureError
        }
    }

    private static func moveSQLiteFamily(
        mainPath: String,
        destinationMainPath: String,
        replacing: Bool
    ) throws {
        let existingDestMembers = SQLiteSidecarPolicy
            .sqliteFamilyMembers(mainPath: destinationMainPath)
            .filter { lstatPathExists($0) }
        var displaced: [(from: String, to: String)] = []
        let dir = ((destinationMainPath as NSString).deletingLastPathComponent as NSString)
        let token = UUID().uuidString

        if replacing, !existingDestMembers.isEmpty {
            for (index, member) in existingDestMembers.enumerated() {
                let aside = dir.appendingPathComponent(".3106-displaced-db-\(token)-\(index)")
                guard moveEntry(from: member, to: aside) else {
                    for pair in displaced.reversed() { _ = moveEntry(from: pair.to, to: pair.from) }
                    throw FileManagerOperationError.cannotMove
                }
                displaced.append((from: member, to: aside))
            }
        }

        do {
            let pairs = try familyRenamePairs(
                mainPath: mainPath,
                newMainPath: destinationMainPath,
                allowExistingDestination: false
            )
            try executeRenamePairs(pairs, failureError: .cannotMove)
            for pair in displaced { _ = pair.to.withCString { unlink($0) } }
        } catch {
            for pair in displaced.reversed() {
                if !lstatPathExists(pair.from) { _ = moveEntry(from: pair.to, to: pair.from) }
            }
            throw error
        }
    }

    @discardableResult
    private static func moveEntry(from: String, to: String) -> Bool {
        if from.withCString({ oldC in to.withCString { newC in rename(oldC, newC) } }) == 0 {
            return true
        }
        if errno == EXDEV {
            return (try? FileManager.default.moveItem(
                at: URL(fileURLWithPath: from),
                to: URL(fileURLWithPath: to)
            )) != nil
        }
        return false
    }
}
