import Foundation

/// SQLite keeps uncommitted pages in `<db>-wal` and the shared-memory index in
/// `<db>-shm`. Restoring only the main file leaves the stale `-wal` behind, and
/// SQLite replays that WAL on the next open — the restored database silently
/// reverts to whatever the WAL still holds. Any restore path that overwrites a
/// SQLite file must neutralize both sidecars.
enum SQLiteSidecarPolicy {
    /// SQLite's magic header, including the trailing NUL, is exactly 16 bytes.
    static let header = Data("SQLite format 3\0".utf8)

    /// Legacy two-sidecar list kept for existing restore call sites and tests.
    static let suffixes = ["-wal", "-shm"]
    /// Full rollback-journal family: hot rollback journals also make a main DB inconsistent.
    static let familySuffixes = ["-wal", "-shm", "-journal"]

    private static let databaseExtensions: Set<String> = ["db", "sqlite", "sqlite3"]

    /// Pure: lets the header rule be tested without touching the filesystem.
    static func hasSQLiteHeader(_ prefix: Data) -> Bool {
        prefix.count >= header.count && prefix.prefix(header.count) == header
    }

    static func isSQLiteFile(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: header.count) else { return false }
        return hasSQLiteHeader(prefix)
    }

    static func sidecars(for path: String) -> [String] {
        suffixes.map { path + $0 }
    }

    // MARK: - Family grouping (pure)

    /// True for a main database filename (`*.db`, `*.sqlite`, `*.sqlite3`),
    /// case-insensitive. Sidecar names end in `-wal` etc. so their pathExtension
    /// is `db-wal` and never matches.
    static func isSQLiteDatabaseFile(path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return databaseExtensions.contains(ext)
    }

    /// If `path` ends in `-wal`, `-shm`, or `-journal`, returns the main database
    /// path (strip suffix). Returns `nil` for a main database or unrelated path.
    static func groupRootPath(for path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let lower = path.lowercased()
        for suffix in familySuffixes where lower.hasSuffix(suffix.lowercased()) {
            let root = String(path.dropLast(suffix.count))
            guard !root.isEmpty else { return nil }
            return root
        }
        return nil
    }

    /// Canonical main database path for any family member or main path.
    static func mainDatabasePath(for path: String) -> String {
        groupRootPath(for: path) ?? path
    }

    /// The four candidate family paths: main, main-wal, main-shm, main-journal.
    /// Passing a sidecar path normalizes to its main database first so a caller
    /// can never build an orphan set like `<db>-wal-wal`.
    static func sqliteFamilyMembers(mainPath: String) -> [String] {
        let main = mainDatabasePath(for: mainPath)
        return [main] + familySuffixes.map { main + $0 }
    }

    /// True when a path belongs to a SQLite database family and must not be
    /// treated as an unrelated standalone file for rename/move/delete.
    static func isFamilyMember(path: String) -> Bool {
        isSQLiteDatabaseFile(path: path) || groupRootPath(for: path) != nil
    }

    /// Non-nil when a selection touches sidecar files WITHOUT their main
    /// database — renaming or deleting a lone `-wal` strands the main DB.
    static func standaloneSidecarReason(for paths: [String]) -> String? {
        let present = Set(paths)
        let orphanSidecars = paths.filter { path in
            guard let root = groupRootPath(for: path) else { return false }
            return !present.contains(root)
        }
        guard !orphanSidecars.isEmpty else { return nil }
        return orphanSidecars.first.map {
            "SQLite sidecar must be operated together with its main database: \($0)"
        }
    }

    /// Given a main-path rename/move (`from oldMain -> newMain`) and the set of
    /// family paths that actually exist on disk right now, returns the ordered
    /// `(from, to)` rename pairs (main first, then present sidecars). Pure.
    static func mappedFamilyRenames(
        from oldMain: String,
        to newMain: String,
        existingMembers: [String]
    ) -> [(from: String, to: String)] {
        let main = mainDatabasePath(for: oldMain)
        let existing = Set(existingMembers)
        let all = sqliteFamilyMembers(mainPath: main)
        let newRoot = mainDatabasePath(for: newMain)
        return all.compactMap { oldMember in
            guard existing.contains(oldMember) else { return nil }
            let suffix = String(oldMember.dropFirst(main.count))
            return (from: oldMember, to: newRoot + suffix)
        }
    }
}
