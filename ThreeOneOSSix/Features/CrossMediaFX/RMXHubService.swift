import Foundation
import Darwin

enum RMXRuleFormat: String, Codable, CaseIterable, Identifiable {
    case surgeModule = "surge"
    case stashOverride = "stoverride"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .surgeModule: return "sgmodule"
        case .stashOverride: return "stoverride"
        }
    }
}

struct RMXProxyGroup: Identifiable, Equatable {
    var id: String { containerPath }
    let groupID: String
    let displayName: String
    let containerPath: String
    let isKnownProxy: Bool
}

struct RMXInjectedRule: Codable, Identifiable, Equatable {
    let id: UUID
    let groupID: String
    let clientName: String
    let containerPath: String
    let relativeDirectory: String
    let fileName: String
    let formatRaw: String
    let installedAt: Date
    let byteCount: Int64

    var fullPath: String {
        (containerPath as NSString).appendingPathComponent(
            (relativeDirectory as NSString).appendingPathComponent(fileName)
        )
    }
}

struct RMXBookmarkEntry: Codable, Equatable {
    let title: String
    let url: String
}

struct RMXBookmarkExportResult {
    let htmlURL: URL
    let jsonURL: URL
    let count: Int
    let sourceDatabasePath: String
}

enum RMXHubError: LocalizedError {
    case appGroupScanFailed(String?)
    case noTargetGroup
    case invalidTargetPath
    case safetyBlocked
    case ruleContentEmpty
    case databaseCopyFailed(String?)
    case databaseOpenFailed(String?)
    case bookmarksDatabaseNotFound(String?)
    case bookmarksSchemaUnsupported
    case quarantineMoveFailed

    var messageKey: String {
        switch self {
        case .appGroupScanFailed: return "rmx.error.hub_group_scan"
        case .noTargetGroup: return "rmx.error.hub_no_group"
        case .invalidTargetPath: return "rmx.error.hub_invalid_path"
        case .safetyBlocked: return "rmx.error.tone_safety_block"
        case .ruleContentEmpty: return "rmx.error.hub_rule_empty"
        case .databaseCopyFailed: return "rmx.error.db_copy"
        case .databaseOpenFailed: return "rmx.error.db_open_copy"
        case .bookmarksDatabaseNotFound: return "rmx.error.hub_bookmarks_not_found"
        case .bookmarksSchemaUnsupported: return "rmx.error.hub_bookmarks_schema"
        case .quarantineMoveFailed: return "rmx.error.hub_move_failed"
        }
    }

    var detailText: String? {
        switch self {
        case .appGroupScanFailed(let d), .databaseCopyFailed(let d), .databaseOpenFailed(let d),
             .bookmarksDatabaseNotFound(let d):
            return d
        default:
            return nil
        }
    }

    var errorDescription: String? { messageKey }
}

/// Dynamically resolves libsqlite3 via dlopen (same strategy as SQLiteViewerView.swift
/// so no project.pbxproj linker flags are needed). Never opens an original database:
/// `withClonedDatabase` copies DB + -wal + -shm into a fresh sandbox temp folder and
/// opens ONLY that copy with sqlite3_open_v2(SQLITE_OPEN_READWRITE) so SQLite can
/// replay WAL without ever creating -shm/-wal next to the source database.
enum RMXSQLiteCopyReader {
    private typealias OpenV2Fn = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<OpaquePointer?>?, Int32, UnsafePointer<CChar>?) -> Int32
    private typealias CloseFn = @convention(c) (OpaquePointer?) -> Int32
    private typealias PrepareFn = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<OpaquePointer?>?, UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32
    private typealias StepFn = @convention(c) (OpaquePointer?) -> Int32
    private typealias FinalizeFn = @convention(c) (OpaquePointer?) -> Int32
    private typealias ColumnTextFn = @convention(c) (OpaquePointer?, Int32) -> UnsafePointer<UInt8>?
    private typealias ColumnBytesFn = @convention(c) (OpaquePointer?, Int32) -> Int32
    private typealias ColumnDoubleFn = @convention(c) (OpaquePointer?, Int32) -> Double
    private typealias ErrMsgFn = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?

    private struct Symbols {
        let openV2: OpenV2Fn
        let close: CloseFn
        let prepare: PrepareFn
        let step: StepFn
        let finalize: FinalizeFn
        let columnText: ColumnTextFn
        let columnBytes: ColumnBytesFn
        let columnDouble: ColumnDoubleFn
        let errmsg: ErrMsgFn
    }

    private static let ok: Int32 = 0
    private static let row: Int32 = 100
    private static let done: Int32 = 101
    private static let openReadWrite: Int32 = 0x0000_0002

    private static let symbols: Symbols? = {
        let handle = dlopen("/usr/lib/libsqlite3.dylib", RTLD_NOW) ?? dlopen("libsqlite3.dylib", RTLD_NOW)
        guard let handle else { return nil }

        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }

        guard let openV2: OpenV2Fn = load("sqlite3_open_v2", as: OpenV2Fn.self),
              let close: CloseFn = load("sqlite3_close", as: CloseFn.self),
              let prepare: PrepareFn = load("sqlite3_prepare_v2", as: PrepareFn.self),
              let step: StepFn = load("sqlite3_step", as: StepFn.self),
              let finalize: FinalizeFn = load("sqlite3_finalize", as: FinalizeFn.self),
              let columnText: ColumnTextFn = load("sqlite3_column_text", as: ColumnTextFn.self),
              let columnBytes: ColumnBytesFn = load("sqlite3_column_bytes", as: ColumnBytesFn.self),
              let columnDouble: ColumnDoubleFn = load("sqlite3_column_double", as: ColumnDoubleFn.self),
              let errmsg: ErrMsgFn = load("sqlite3_errmsg", as: ErrMsgFn.self) else {
            dlclose(handle)
            return nil
        }
        return Symbols(openV2: openV2, close: close, prepare: prepare, step: step,
                       finalize: finalize, columnText: columnText, columnBytes: columnBytes,
                       columnDouble: columnDouble, errmsg: errmsg)
    }()

    enum CopyError: Error {
        case libraryUnavailable
        case copyFailed(String)
        case openFailed(String)
        case prepareFailed(String)
    }

    /// Caller must hold a read grant on `sourceURL.deletingLastPathComponent()` for copying.
    static func withClonedDatabase<T>(at sourceURL: URL, body: (OpaquePointer) throws -> T) throws -> T {
        guard let api = symbols else { throw CopyError.libraryUnavailable }
        let fm = FileManager.default
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RMXSQLiteCopy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let dbName = sourceURL.lastPathComponent.isEmpty ? "copy.db" : sourceURL.lastPathComponent
        let copyURL = tempDir.appendingPathComponent(dbName)
        do {
            try fm.copyItem(at: sourceURL, to: copyURL)
        } catch {
            throw CopyError.copyFailed(error.localizedDescription)
        }

        // Copy sidecars only if they exist. Their names track the clone filename.
        for suffix in ["-wal", "-shm"] {
            let srcSidecar = sourceURL.path + suffix
            if fm.fileExists(atPath: srcSidecar) {
                try? fm.copyItem(atPath: srcSidecar, toPath: copyURL.path + suffix)
            }
        }

        var handle: OpaquePointer?
        let rc = api.openV2(copyURL.path, &handle, openReadWrite, nil)
        guard rc == ok, let db = handle else {
            var message = "sqlite3_open_v2 rc=\(rc)"
            if let handle {
                if let errPtr = api.errmsg(handle) {
                    message = String(cString: errPtr)
                }
                _ = api.close(handle)
            }
            throw CopyError.openFailed(message)
        }
        defer { _ = api.close(db) }

        return try body(db)
    }

    static func quotedIdentifier(_ raw: String) -> String {
        "\"\(raw.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    static func textColumn(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let api = symbols else { return nil }
        guard let ptr = api.columnText(stmt, index) else { return nil }
        let byteCount = Int(api.columnBytes(stmt, index))
        if byteCount > 0 {
            let data = Data(bytes: ptr, count: byteCount)
            if let text = String(data: data, encoding: .utf8) { return text }
        }
        return String(cString: ptr)
    }

    static func doubleColumn(_ stmt: OpaquePointer, _ index: Int32) -> Double {
        guard let api = symbols else { return 0 }
        return api.columnDouble(stmt, index)
    }

    static func queryStrings(_ sql: String, db: OpaquePointer, columnIndex: Int32 = 0) throws -> [String] {
        guard let api = symbols else { throw CopyError.libraryUnavailable }
        var stmt: OpaquePointer?
        let rc = sql.withCString { cSQL in
            api.prepare(db, cSQL, -1, &stmt, nil)
        }
        guard rc == ok, let handle = stmt else {
            throw CopyError.prepareFailed("prepare rc=\(rc)")
        }
        defer { _ = api.finalize(handle) }

        var out: [String] = []
        while true {
            let stepRC = api.step(handle)
            if stepRC == row {
                if let value = textColumn(handle, columnIndex) {
                    out.append(value)
                }
            } else if stepRC == done {
                break
            } else {
                break
            }
        }
        return out
    }

    static func tableNames(in db: OpaquePointer) -> [String] {
        (try? queryStrings("SELECT name FROM sqlite_master WHERE type = 'table'", db: db)) ?? []
    }

    static func columnNames(in table: String, db: OpaquePointer) -> [String] {
        guard let api = symbols else { return [] }
        let sql = "PRAGMA table_info(\(quotedIdentifier(table)))"
        var stmt: OpaquePointer?
        guard sql.withCString({ api.prepare(db, $0, -1, &stmt, nil) }) == ok, let handle = stmt else {
            return []
        }
        defer { _ = api.finalize(handle) }

        var cols: [String] = []
        while api.step(handle) == row {
            if let name = textColumn(handle, 1), !name.isEmpty {
                cols.append(name)
            }
        }
        return cols
    }
}

enum RMXHubService {
    static let sharedAppGroupRoot = "/private/var/mobile/Containers/Shared/AppGroup"
    static let standardSafariBookmarksDir = "/private/var/mobile/Library/Safari"

    private static var baseDataDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport.appendingPathComponent("RMXHubData", isDirectory: true)
    }

    private static var indexURL: URL {
        baseDataDirectory.appendingPathComponent("injected-index.json")
    }

    private static var quarantineDirectory: URL {
        baseDataDirectory.appendingPathComponent("Quarantine", isDirectory: true)
    }

    static var exportDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return docs.appendingPathComponent("RMXExports", isDirectory: true)
    }

    private static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
    }

    static func isXPCInterrupted(_ error: Error? = nil) -> Bool {
        if Hotd0gAccess.isXPCInterruptedActive() { return true }
        guard let error else { return false }
        if let failure = error as? GrantFailure,
           case .denied(let code, _, _) = failure,
           code == Hotd0gAccess.xpcInterruptedCode {
            return true
        }
        if let key = (error as? LocalizedError)?.errorDescription,
           key == "sandbox.error.xpc_interrupted_4097" {
            return true
        }
        return (error as NSError).code == -4097
    }

    // MARK: - App Group discovery

    static func scanAppGroups() throws -> (groups: [RMXProxyGroup], totalAppGroupCount: Int) {
        let fm = FileManager.default
        do {
            return try SandboxAccess.withGrant(directory: Self.sharedAppGroupRoot, writable: false) {
                let names = try fm.contentsOfDirectory(atPath: Self.sharedAppGroupRoot)
                var result: [RMXProxyGroup] = []
                for name in names where !name.hasPrefix(".") {
                    let full = (Self.sharedAppGroupRoot as NSString).appendingPathComponent(name)
                    var st = stat()
                    guard lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }

                    let groupID = ContainerIdentityResolver.xattrIdentifier(containerPath: full)
                        ?? ContainerStore.readContainerMetadata(containerPath: full)?.bundleID
                        ?? ""
                    guard groupID.hasPrefix("group.") else { continue }
                    let knownName = RMXHubCore.knownProxyGroupMap[groupID]
                    let isKnown = knownName != nil
                    result.append(RMXProxyGroup(
                        groupID: groupID,
                        displayName: knownName ?? groupID,
                        containerPath: full,
                        isKnownProxy: isKnown
                    ))
                }
                let sorted = result.sorted { lhs, rhs in
                    if lhs.isKnownProxy != rhs.isKnownProxy { return lhs.isKnownProxy && !rhs.isKnownProxy }
                    if lhs.displayName != rhs.displayName { return lhs.displayName < rhs.displayName }
                    return lhs.groupID < rhs.groupID
                }
                return (sorted, result.count)
            }
        } catch {
            if isXPCInterrupted(error) { throw error }
            throw RMXHubError.appGroupScanFailed(error.localizedDescription)
        }
    }

    // MARK: - Rule injection & quarantine removal

    private static func loadIndex() -> [RMXInjectedRule] {
        guard let data = try? Data(contentsOf: indexURL),
              let records = try? JSONDecoder().decode([RMXInjectedRule].self, from: data) else {
            return []
        }
        return records.filter { isRecordPathSafe($0) }
    }

    private static func saveIndex(_ records: [RMXInjectedRule]) throws {
        try ensureDirectory(baseDataDirectory)
        let data = try JSONEncoder().encode(records)
        try data.write(to: indexURL, options: .atomic)
    }

    private static func isRecordPathSafe(_ record: RMXInjectedRule) -> Bool {
        let dirParts = record.relativeDirectory.split(separator: "/").map(String.init)
        guard !record.relativeDirectory.hasPrefix("/"), !dirParts.contains("..") else { return false }
        let file = record.fileName
        guard !file.isEmpty, !file.hasPrefix("."), file == (file as NSString).lastPathComponent else { return false }
        guard !file.contains("/"), !file.contains("\\") else { return false }
        let targetPath = (record.fullPath as NSString).standardizingPath
        let rootPath = (record.containerPath as NSString).standardizingPath
        return targetPath.hasPrefix(rootPath + "/")
    }

    /// Upstream Surge candidate subpaths (AppGroupHubView.injectModuleIntoSurge):
    /// Documents/Profiles/Modules, Profiles/Modules, Modules, Documents (fallback Documents).
    /// Stash checks common Override directories first and falls back to Documents.
    private static func selectTargetDirectory(containerPath: String, format: RMXRuleFormat) -> (relative: String, url: URL) {
        let fm = FileManager.default
        let candidates: [String]
        switch format {
        case .surgeModule:
            candidates = ["Documents/Profiles/Modules", "Profiles/Modules", "Modules", "Documents"]
        case .stashOverride:
            candidates = ["Override", "Documents/Override", "Profiles/Override", "Profiles", "Documents"]
        }
        for sub in candidates {
            let full = (containerPath as NSString).appendingPathComponent(sub)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                return (sub, URL(fileURLWithPath: full, isDirectory: true))
            }
        }
        let fallback = "Documents"
        return (fallback, URL(fileURLWithPath: (containerPath as NSString).appendingPathComponent(fallback), isDirectory: true))
    }

    static func listInjectedRules() -> [RMXInjectedRule] {
        loadIndex().sorted { $0.installedAt > $1.installedAt }
    }

    static func injectRule(
        content: String,
        fileBaseName: String,
        format: RMXRuleFormat,
        group: RMXProxyGroup
    ) throws -> RMXInjectedRule {
        guard let data = content.data(using: .utf8), !data.isEmpty else {
            throw RMXHubError.ruleContentEmpty
        }
        let base = RMXHubCore.sanitizeModuleName(fileBaseName.isEmpty ? RMXHubCore.defaultModuleName : fileBaseName, maxLength: 50)
        let fileName = "\(base).\(format.fileExtension)"

        let record: RMXInjectedRule = try SandboxAccess.withGrant(directory: group.containerPath, writable: true) {
            let target = selectTargetDirectory(containerPath: group.containerPath, format: format)
            try FileManager.default.createDirectory(at: target.url, withIntermediateDirectories: true)
            let targetURL = target.url.appendingPathComponent(fileName, isDirectory: false)
            let recordCandidate = RMXInjectedRule(
                id: UUID(),
                groupID: group.groupID,
                clientName: group.displayName,
                containerPath: group.containerPath,
                relativeDirectory: target.relative,
                fileName: fileName,
                formatRaw: format.rawValue,
                installedAt: Date(),
                byteCount: Int64(data.count)
            )
            guard isRecordPathSafe(recordCandidate) else { throw RMXHubError.invalidTargetPath }
            guard FileEditSafetyPolicy.blockedReason(for: targetURL.path) == nil else {
                throw RMXHubError.safetyBlocked
            }

            _ = try VerifiedFileWriter.write(
                data,
                to: targetURL,
                feature: .file,
                reason: "3106 AppGroup routing rule injection",
                atomicReplace: false
            )
            _ = chmod(targetURL.path, 0o644)
            let writtenSize = (try? FileManager.default.attributesOfItem(atPath: targetURL.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard writtenSize == Int64(data.count) else { throw RMXHubError.ruleContentEmpty }

            return RMXInjectedRule(
                id: recordCandidate.id,
                groupID: group.groupID,
                clientName: group.displayName,
                containerPath: group.containerPath,
                relativeDirectory: target.relative,
                fileName: fileName,
                formatRaw: format.rawValue,
                installedAt: recordCandidate.installedAt,
                byteCount: writtenSize
            )
        }

        var index = loadIndex().filter { $0.fullPath != record.fullPath }
        index.append(record)
        try saveIndex(index)
        return record
    }

    static func removeInjectedRules(ids: [UUID]) throws -> Int {
        let idSet = Set(ids)
        let current = loadIndex()
        let selected = current.filter { idSet.contains($0.id) }
        guard !selected.isEmpty else { return 0 }

        let fm = FileManager.default
        var removedIDs: Set<UUID> = []
        var firstError: Error?

        let grouped = Dictionary(grouping: selected, by: { $0.containerPath })
        for (containerPath, records) in grouped {
            do {
                try SandboxAccess.withGrant(directory: containerPath, writable: true) {
                    try ensureDirectory(quarantineDirectory)
                    for record in records {
                        guard isRecordPathSafe(record) else { continue }
                        let srcURL = URL(fileURLWithPath: record.fullPath)
                        if fm.fileExists(atPath: srcURL.path) {
                            let dstURL = quarantineDirectory.appendingPathComponent("\(record.id.uuidString)-\(record.fileName)")
                            do {
                                try fm.moveItem(at: srcURL, to: dstURL)
                            } catch {
                                do {
                                    try fm.copyItem(at: srcURL, to: dstURL)
                                    let srcSize = (try? fm.attributesOfItem(atPath: srcURL.path)[.size] as? NSNumber)?.int64Value ?? -1
                                    let dstSize = (try? fm.attributesOfItem(atPath: dstURL.path)[.size] as? NSNumber)?.int64Value ?? -2
                                    guard srcSize >= 0, srcSize == dstSize else {
                                        try? fm.removeItem(at: dstURL)
                                        throw RMXHubError.quarantineMoveFailed
                                    }
                                    try fm.removeItem(at: srcURL)
                                } catch {
                                    throw RMXHubError.quarantineMoveFailed
                                }
                            }
                        }
                        removedIDs.insert(record.id)
                    }
                }
            } catch {
                if isXPCInterrupted(error) { throw error }
                if firstError == nil { firstError = error }
            }
        }

        let remaining = current.filter { !removedIDs.contains($0.id) }
        try? saveIndex(remaining)

        if removedIDs.isEmpty, let firstError {
            throw firstError
        }
        return removedIDs.count
    }

    // MARK: - Local export & Safari bookmarks (read-only source, sandbox copy query)

    static func exportRuleFileToShare(content: String, format: RMXRuleFormat, moduleName: String) throws -> URL {
        guard !content.isEmpty else { throw RMXHubError.ruleContentEmpty }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("RMXRuleExports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = RMXHubCore.sanitizeModuleName(moduleName, maxLength: 50)
        let outURL = folder.appendingPathComponent("\(base).\(format.fileExtension)")
        guard let data = content.data(using: .utf8) else { throw RMXHubError.ruleContentEmpty }
        try data.write(to: outURL, options: .atomic)
        return outURL
    }

    /// Locates Safari Bookmarks.db by trying, in order:
    /// 1. Standard `/private/var/mobile/Library/Safari/Bookmarks.db`
    /// 2. MobileSafari App data container `Library/Safari/Bookmarks.db`
    /// 3. Safari AppGroup `Library/Safari/Bookmarks.db` (upstream AppGroupHubView path)
    /// Each candidate directory is entered with a READ-ONLY `SandboxAccess.withGrant`;
    /// DB + WAL + SHM are copied into a sandbox temp folder and only that clone is opened.
    static func exportSafariBookmarks() throws -> RMXBookmarkExportResult {
        var candidateDirs: [String] = [Self.standardSafariBookmarksDir]

        if let safariContainer = ContainerStore.resolveAppContainerPath(bundleID: "com.apple.mobilesafari"), !safariContainer.isEmpty {
            candidateDirs.append((safariContainer as NSString).appendingPathComponent("Library/Safari"))
        } else if let discovered = discoverSafariDataContainer() {
            candidateDirs.append((discovered as NSString).appendingPathComponent("Library/Safari"))
        }

        candidateDirs.append(contentsOf: discoverSafariGroupSafariSubdirs())

        var seen = Set<String>()
        candidateDirs = candidateDirs.filter { seen.insert($0).inserted }

        let fm = FileManager.default
        var lastError: Error?

        for dir in candidateDirs {
            do {
                let result: RMXBookmarkExportResult? = try SandboxAccess.withGrant(directory: dir, writable: false) {
                    let dbPath = (dir as NSString).appendingPathComponent("Bookmarks.db")
                    guard fm.fileExists(atPath: dbPath) else { return nil }
                    return try exportBookmarksFromCopy(dbPath: dbPath, sourceDirectory: dir)
                }
                if let result { return result }
            } catch {
                if isXPCInterrupted(error) { throw error }
                if case RMXHubError.bookmarksSchemaUnsupported = error { throw error }
                lastError = error
            }
        }
        throw RMXHubError.bookmarksDatabaseNotFound(lastError?.localizedDescription)
    }

    private static func discoverSafariDataContainer() -> String? {
        let root = "/private/var/mobile/Containers/Data/Application"
        return try? SandboxAccess.withGrant(directory: root, writable: false) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            for name in names where !name.hasPrefix(".") {
                let full = (root as NSString).appendingPathComponent(name)
                if ContainerStore.readContainerMetadata(containerPath: full)?.bundleID == "com.apple.mobilesafari" {
                    return full
                }
            }
            return nil
        } ?? nil
    }

    private static func discoverSafariGroupSafariSubdirs() -> [String] {
        let result: [String]? = try? SandboxAccess.withGrant(directory: Self.sharedAppGroupRoot, writable: false) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.sharedAppGroupRoot)) ?? []
            let targets: Set<String> = ["group.com.apple.safari", "group.com.apple.mobilesafari"]
            var paths: [String] = []
            for name in names where !name.hasPrefix(".") {
                let full = (Self.sharedAppGroupRoot as NSString).appendingPathComponent(name)
                guard let gid = ContainerIdentityResolver.xattrIdentifier(containerPath: full),
                      targets.contains(gid.lowercased()) else { continue }
                paths.append((full as NSString).appendingPathComponent("Library/Safari"))
            }
            return paths
        }
        return result ?? []
    }

    /// Must be called inside `withGrant(directory: sourceDirectory, writable: false)`.
    private static func exportBookmarksFromCopy(dbPath: String, sourceDirectory: String) throws -> RMXBookmarkExportResult {
        let entries: [RMXBookmarkEntry] = try RMXSQLiteCopyReader.withClonedDatabase(at: URL(fileURLWithPath: dbPath)) { db in
            let tables = RMXSQLiteCopyReader.tableNames(in: db)
            var chosenTable: String?
            var chosenURLCol: String?
            var chosenTitleCol: String?

            let orderedTables = tables.sorted { lhs, rhs in
                let lPref = lhs.lowercased() == "bookmarks"
                let rPref = rhs.lowercased() == "bookmarks"
                if lPref != rPref { return lPref && !rPref }
                return lhs < rhs
            }

            for table in orderedTables {
                let cols = RMXSQLiteCopyReader.columnNames(in: table, db: db)
                guard let urlCol = cols.first(where: { $0.lowercased() == "url" }) else { continue }
                if let titleCol = cols.first(where: { $0.lowercased() == "title" }) {
                    chosenTable = table
                    chosenURLCol = urlCol
                    chosenTitleCol = titleCol
                    break
                }
                if chosenTable == nil {
                    chosenTable = table
                    chosenURLCol = urlCol
                    chosenTitleCol = nil
                }
            }

            guard let table = chosenTable, let urlCol = chosenURLCol else {
                throw RMXHubError.bookmarksSchemaUnsupported
            }
            let selectCols = chosenTitleCol.map { "\(RMXSQLiteCopyReader.quotedIdentifier($0)), " } ?? "'' as title, "
            let sql = "SELECT \(selectCols)\(RMXSQLiteCopyReader.quotedIdentifier(urlCol)) FROM \(RMXSQLiteCopyReader.quotedIdentifier(table)) WHERE \(RMXSQLiteCopyReader.quotedIdentifier(urlCol)) IS NOT NULL LIMIT 100000"

            let rows = try RMXSQLiteCopyReader.queryBookmarkRows(sql: sql, db: db)
            var unique = Set<String>()
            var items: [RMXBookmarkEntry] = []
            for row in rows {
                let url = row.url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty, unique.insert(url).inserted else { continue }
                let title = row.title.trimmingCharacters(in: .whitespacesAndNewlines)
                items.append(RMXBookmarkEntry(title: title.isEmpty ? url : title, url: url))
            }
            return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }

        let exportDir = Self.exportDirectory
        try ensureDirectory(exportDir)
        let stamp = Int(Date().timeIntervalSince1970)
        let shortID = String(UUID().uuidString.prefix(8))
        let base = "SafariBookmarks-\(stamp)-\(shortID)"
        let htmlURL = exportDir.appendingPathComponent("\(base).html")
        let jsonURL = exportDir.appendingPathComponent("\(base).json")

        let html = RMXHubCore.buildBookmarksHTML(items: entries.map { (title: $0.title, url: $0.url) })
        guard let htmlData = html.data(using: .utf8) else {
            throw RMXHubError.ruleContentEmpty
        }
        try htmlData.write(to: htmlURL, options: .atomic)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(entries)
        try jsonData.write(to: jsonURL, options: .atomic)

        return RMXBookmarkExportResult(
            htmlURL: htmlURL,
            jsonURL: jsonURL,
            count: entries.count,
            sourceDatabasePath: (sourceDirectory as NSString).appendingPathComponent("Bookmarks.db")
        )
    }
}

extension RMXSQLiteCopyReader {
    static func queryRows<T>(_ sql: String, db: OpaquePointer, map: (OpaquePointer) -> T?) throws -> [T] {
        guard let api = symbols else { throw CopyError.libraryUnavailable }
        var stmt: OpaquePointer?
        let rc = sql.withCString { cSQL in
            api.prepare(db, cSQL, -1, &stmt, nil)
        }
        guard rc == ok, let handle = stmt else {
            throw CopyError.prepareFailed("prepare rc=\(rc)")
        }
        defer { _ = api.finalize(handle) }

        var out: [T] = []
        while true {
            let stepRC = api.step(handle)
            if stepRC == row {
                if let value = map(handle) { out.append(value) }
            } else if stepRC == done {
                break
            } else {
                throw CopyError.prepareFailed("step rc=\(stepRC)")
            }
        }
        return out
    }

    static func queryBookmarkRows(sql: String, db: OpaquePointer) throws -> [(title: String, url: String)] {
        try queryRows(sql, db: db) { stmt in
            let title = textColumn(stmt, 0) ?? ""
            let url = textColumn(stmt, 1) ?? ""
            guard !url.isEmpty else { return nil }
            return (title: title, url: url)
        }
    }

}
