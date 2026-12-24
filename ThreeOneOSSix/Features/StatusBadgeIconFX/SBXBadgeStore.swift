import Foundation
import SQLite3
import Darwin

enum SBXBadgeStoreError: LocalizedError {
    case databaseMissing
    case databaseSymlink
    case databaseNotRegular
    case openFailed
    case prepareFailed
    case stepFailed
    case transactionFailed
    case invalidBundleID
    case invalidBadgeValue
    case backupFailed
    case noBackup

    var errorDescription: String? {
        switch self {
        case .databaseMissing: return "sbx.error.badgeDBMissing"
        case .databaseSymlink: return "sbx.error.badgeDBSymlink"
        case .databaseNotRegular: return "sbx.error.badgeDBNotRegular"
        case .openFailed: return "sbx.error.badgeOpenFailed"
        case .prepareFailed: return "sbx.error.badgeSQLPrepare"
        case .stepFailed: return "sbx.error.badgeSQLStep"
        case .transactionFailed: return "sbx.error.badgeTransaction"
        case .invalidBundleID: return "sbx.error.badgeInvalidBundle"
        case .invalidBadgeValue: return "sbx.error.badgeInvalidValue"
        case .backupFailed: return "sbx.error.badgeBackupFailed"
        case .noBackup: return "sbx.error.badgeNoBackup"
        }
    }
}

/// FrontBoard `applicationState.db` badge reader/writer using parameterized row-level SQL.
final class SBXBadgeStore {
    static let shared = SBXBadgeStore()

    let frontBoardDirectory = "/private/var/mobile/Library/FrontBoard"
    let databaseFileName = "applicationState.db"

    private let fm = FileManager.default
    private let transientDestructor: sqlite3_destructor_type = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    var databasePath: String { frontBoardDirectory + "/" + databaseFileName }

    private init() {}

    private var featureDirURL: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("3106/FeatureBackups/Badge", isDirectory: true)
    }

    var backupFileURL: URL { featureDirURL.appendingPathComponent("badge-value-backup.json") }

    var hasBackup: Bool { fm.fileExists(atPath: backupFileURL.path) }

    func loadSavedBackup() -> SBXBadgeBackup? {
        guard let data = try? Data(contentsOf: backupFileURL) else { return nil }
        return try? JSONDecoder().decode(SBXBadgeBackup.self, from: data)
    }

    // MARK: SQLite open & helpers

    private func openDatabase(readWrite: Bool) throws -> OpaquePointer {
        var st = stat()
        guard lstat(databasePath, &st) == 0 else { throw SBXBadgeStoreError.databaseMissing }
        guard (st.st_mode & S_IFMT) != S_IFLNK else { throw SBXBadgeStoreError.databaseSymlink }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw SBXBadgeStoreError.databaseNotRegular }

        var db: OpaquePointer?
        // Never pass SQLITE_OPEN_CREATE: we must never create an empty DB at this path.
        let flags = readWrite ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        let rc = sqlite3_open_v2(databasePath, &db, flags, nil)
        guard rc == SQLITE_OK, let handle = db else {
            if let db { sqlite3_close(db) }
            throw SBXBadgeStoreError.openFailed
        }
        sqlite3_busy_timeout(handle, 5000)
        return handle
    }

    private func execSQL(_ db: OpaquePointer, _ sql: String) throws {
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw SBXBadgeStoreError.transactionFailed
        }
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ text: String) throws {
        guard sqlite3_bind_text(stmt, index, text, -1, transientDestructor) == SQLITE_OK else {
            throw SBXBadgeStoreError.stepFailed
        }
    }

    private func bindInt64(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64) throws {
        guard sqlite3_bind_int64(stmt, index, value) == SQLITE_OK else {
            throw SBXBadgeStoreError.stepFailed
        }
    }

    private func scalarInt64(_ db: OpaquePointer, _ sql: String, textParam: String) throws -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SBXBadgeStoreError.prepareFailed
        }
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt, 1, textParam)
        let step = sqlite3_step(stmt)
        if step == SQLITE_ROW { return sqlite3_column_int64(stmt, 0) }
        if step == SQLITE_DONE { return nil }
        throw SBXBadgeStoreError.stepFailed
    }

    private func columnBadgeString(_ stmt: OpaquePointer, _ col: Int32) -> String {
        switch sqlite3_column_type(stmt, col) {
        case SQLITE_INTEGER:
            let value = sqlite3_column_int64(stmt, col)
            return value == 0 ? "" : String(value)
        case SQLITE_FLOAT:
            let value = Int64(sqlite3_column_double(stmt, col))
            return value == 0 ? "" : String(value)
        case SQLITE_TEXT:
            guard let cstr = sqlite3_column_text(stmt, col) else { return "" }
            return SBXBadgeCore.decodeBadgeText(String(cString: cstr))
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(stmt, col) else { return "" }
            let length = Int(sqlite3_column_bytes(stmt, col))
            return SBXBadgeCore.decodeBadgeBLOB(Data(bytes: bytes, count: length))
        default:
            return ""
        }
    }

    /// Returns (non-empty badges by bundle ID, all known application identifiers in DB).
    private func readRawBadges(from db: OpaquePointer) throws -> ([String: String], Set<String>) {
        var badges: [String: String] = [:]
        var known = Set<String>()
        let key = SBXBadgeCore.badgeKey

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, SBXBadgeCore.selectBadgesSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SBXBadgeStoreError.prepareFailed
        }
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt, 1, key)
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw SBXBadgeStoreError.stepFailed }
            guard let cstr = sqlite3_column_text(stmt, 0) else { continue }
            let bundleID = String(cString: cstr)
            known.insert(bundleID)
            let value = columnBadgeString(stmt, 1)
            if !value.isEmpty { badges[bundleID] = value }
        }

        var idStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT application_identifier FROM application_identifier_tab", -1, &idStmt, nil) == SQLITE_OK, let idStmt else {
            throw SBXBadgeStoreError.prepareFailed
        }
        defer { sqlite3_finalize(idStmt) }
        while sqlite3_step(idStmt) == SQLITE_ROW {
            if let cstr = sqlite3_column_text(idStmt, 0) {
                known.insert(String(cString: cstr))
            }
        }
        return (badges, known)
    }

    private func writeValueToDB(_ db: OpaquePointer, value: String, for bundleID: String) throws {
        let key = SBXBadgeCore.badgeKey
        if value.isEmpty {
            var delStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, SBXBadgeCore.deleteSingleBadgeSQL, -1, &delStmt, nil) == SQLITE_OK, let delStmt else {
                throw SBXBadgeStoreError.prepareFailed
            }
            defer { sqlite3_finalize(delStmt) }
            try bindText(delStmt, 1, bundleID)
            try bindText(delStmt, 2, key)
            guard sqlite3_step(delStmt) == SQLITE_DONE else { throw SBXBadgeStoreError.stepFailed }
            return
        }

        try execSQLWithOneText(db, SBXBadgeCore.insertIdentifierSQL, value: bundleID)
        try execSQLWithOneText(db, SBXBadgeCore.insertKeySQL, value: key)
        guard let appID = try scalarInt64(db, SBXBadgeCore.selectIdentifierIDSQL, textParam: bundleID),
              let keyID = try scalarInt64(db, SBXBadgeCore.selectKeyIDSQL, textParam: key) else {
            throw SBXBadgeStoreError.stepFailed
        }

        let exists: Bool = try {
            var checkStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, SBXBadgeCore.selectKVSExistsSQL, -1, &checkStmt, nil) == SQLITE_OK, let checkStmt else {
                throw SBXBadgeStoreError.prepareFailed
            }
            defer { sqlite3_finalize(checkStmt) }
            try bindInt64(checkStmt, 1, appID)
            try bindInt64(checkStmt, 2, keyID)
            return sqlite3_step(checkStmt) == SQLITE_ROW
        }()

        if exists {
            var upStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, SBXBadgeCore.updateBadgeSQL, -1, &upStmt, nil) == SQLITE_OK, let upStmt else {
                throw SBXBadgeStoreError.prepareFailed
            }
            defer { sqlite3_finalize(upStmt) }
            if let number = Int64(value) {
                try bindInt64(upStmt, 1, number)
            } else {
                try bindText(upStmt, 1, value)
            }
            try bindInt64(upStmt, 2, appID)
            try bindInt64(upStmt, 3, keyID)
            guard sqlite3_step(upStmt) == SQLITE_DONE else { throw SBXBadgeStoreError.stepFailed }
        } else {
            var inStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, SBXBadgeCore.insertBadgeSQL, -1, &inStmt, nil) == SQLITE_OK, let inStmt else {
                throw SBXBadgeStoreError.prepareFailed
            }
            defer { sqlite3_finalize(inStmt) }
            if let number = Int64(value) {
                try bindInt64(inStmt, 1, number)
            } else {
                try bindText(inStmt, 1, value)
            }
            try bindInt64(inStmt, 2, appID)
            try bindInt64(inStmt, 3, keyID)
            guard sqlite3_step(inStmt) == SQLITE_DONE else { throw SBXBadgeStoreError.stepFailed }
        }
    }

    private func execSQLWithOneText(_ db: OpaquePointer, _ sql: String, value: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SBXBadgeStoreError.prepareFailed
        }
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt, 1, value)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SBXBadgeStoreError.stepFailed }
    }

    // MARK: Public operations

    func loadBadges() throws -> (badges: [SBXBadgeItem], dbBundleIDs: Set<String>) {
        try SandboxAccess.withGrant(directory: frontBoardDirectory, writable: true) {
            let db = try openDatabase(readWrite: false)
            defer { sqlite3_close(db) }
            let (raw, known) = try readRawBadges(from: db)
            var items: [SBXBadgeItem] = []
            for (bundleID, value) in raw where !value.isEmpty {
                let info = appInfoForBundleID(bundleID) as? [String: Any]
                let name = (info?["name"] as? String).flatMap { $0.isEmpty || $0 == bundleID ? nil : $0 }
                    ?? (bundleID.split(separator: ".").last.map(String.init) ?? bundleID)
                items.append(SBXBadgeItem(bundleID: bundleID, displayName: name, badge: value))
            }
            items.sort {
                let lhs = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
                return lhs == .orderedSame ? $0.bundleID < $1.bundleID : lhs == .orderedAscending
            }
            return (items, known)
        }
    }

    @discardableResult
    func backupCurrentBadges() throws -> SBXBadgeBackup {
        try SandboxAccess.withGrant(directory: frontBoardDirectory, writable: true) {
            let db = try openDatabase(readWrite: false)
            defer { sqlite3_close(db) }
            let (currentRaw, _) = try readRawBadges(from: db)
            let existing = loadSavedBackup()?.badges ?? [:]
            let merged = SBXBadgeCore.mergeBadgeBackups(existing: existing, current: currentRaw)
            let snapshot = SBXBadgeBackup(createdAt: Date(), badges: merged)
            do {
                try fm.createDirectory(at: featureDirURL, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(snapshot).write(to: backupFileURL, options: .atomic)
            } catch {
                throw SBXBadgeStoreError.backupFailed
            }
            return snapshot
        }
    }

    func setBadge(input: String, for bundleID: String) throws {
        guard SBXBadgeCore.validBundleID(bundleID) else { throw SBXBadgeStoreError.invalidBundleID }
        guard SBXBadgeCore.badgeInputError(input) == nil else { throw SBXBadgeStoreError.invalidBadgeValue }
        let value = SBXBadgeCore.normalizeBadgeInput(input)
        _ = try backupCurrentBadges()
        try SandboxAccess.withGrant(directory: frontBoardDirectory, writable: true) {
            try runInTransaction { db in
                try writeValueToDB(db, value: value, for: bundleID)
            }
        }
    }

    func clearBadge(for bundleID: String) throws {
        try setBadge(input: "", for: bundleID)
    }

    func clearAllBadges() throws {
        _ = try backupCurrentBadges()
        try SandboxAccess.withGrant(directory: frontBoardDirectory, writable: true) {
            try runInTransaction { db in
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, SBXBadgeCore.deleteAllBadgesSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw SBXBadgeStoreError.prepareFailed
                }
                defer { sqlite3_finalize(stmt) }
                try bindText(stmt, 1, SBXBadgeCore.badgeKey)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw SBXBadgeStoreError.stepFailed }
            }
        }
    }

    /// Writes backed-up values back row-by-row (never overwrites the whole DB file).
    func restoreBackupValues() throws -> Int {
        guard let backup = loadSavedBackup() else { throw SBXBadgeStoreError.noBackup }
        let entries = backup.badges.sorted { $0.key < $1.key }
        try SandboxAccess.withGrant(directory: frontBoardDirectory, writable: true) {
            try runInTransaction { db in
                for (bundleID, value) in entries {
                    guard SBXBadgeCore.validBundleID(bundleID) else { continue }
                    try writeValueToDB(db, value: value, for: bundleID)
                }
            }
        }
        return entries.count
    }

    private func runInTransaction(_ body: (OpaquePointer) throws -> Void) throws {
        let db = try openDatabase(readWrite: true)
        defer { sqlite3_close(db) }
        try execSQL(db, "BEGIN IMMEDIATE TRANSACTION;")
        do {
            try body(db)
            try execSQL(db, "COMMIT;")
        } catch {
            try? execSQL(db, "ROLLBACK;")
            throw error
        }
    }
}
