import Darwin
import Foundation
import SQLite3

struct DGZPowerThermalEvent: Equatable, Identifiable {
    var id: TimeInterval { timestamp }
    let timestamp: TimeInterval
    let levelCode: Int

    var summaryKey: String {
        switch levelCode {
        case ..<1: return "dgz.power.thermal.nominal"
        case 1...10: return "dgz.power.thermal.fair"
        case 11...20: return "dgz.power.thermal.moderate"
        case 21...30: return "dgz.power.thermal.heavy"
        default: return "dgz.power.thermal.critical"
        }
    }
}

struct DGZPowerLoadResult {
    let samples: [DGZPowerSample]
    let thermalEvents: [DGZPowerThermalEvent]
    let tableUsed: String?
    let accessible: Bool
    let unavailable: Bool
    let xpcInterrupted: Bool
    let messageKey: String
    let messageArgs: [String]
}

enum DGZPowerService {
    /// Upstream Erosion PowerTelemetryView path (SystemGroup, not /var/mobile/Library).
    static let powerlogDir = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.powerlog/Library/BatteryLife"
    static let powerlogDBPath = powerlogDir + "/CurrentPowerlog.PLSQL"

    static func loadTelemetry(limit: Int = 4000) async -> DGZPowerLoadResult {
        await Task.detached(priority: .userInitiated) {
            Self.readSnapshot(limit: limit)
        }.value
    }

    static func readSnapshot(limit: Int) -> DGZPowerLoadResult {
        do {
            return try SandboxAccess.withGrant(directory: powerlogDir, writable: false) {
                var st = stat()
                guard lstat(powerlogDBPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                    return DGZPowerLoadResult(
                        samples: [], thermalEvents: [], tableUsed: nil,
                        accessible: false, unavailable: true, xpcInterrupted: false,
                        messageKey: "dgz.power.db_missing", messageArgs: []
                    )
                }
                do {
                    let (samples, thermals, table) = try queryClonedDatabase(limit: limit)
                    let key = samples.isEmpty ? "dgz.power.empty_rows" : "dgz.power.ok_rows"
                    let args = samples.isEmpty ? [] : ["\(samples.count)"]
                    return DGZPowerLoadResult(
                        samples: samples, thermalEvents: thermals, tableUsed: table,
                        accessible: true, unavailable: false, xpcInterrupted: false,
                        messageKey: key, messageArgs: args
                    )
                } catch {
                    return DGZPowerLoadResult(
                        samples: [], thermalEvents: [], tableUsed: nil,
                        accessible: false, unavailable: false, xpcInterrupted: false,
                        messageKey: "dgz.power.open_failed", messageArgs: [error.localizedDescription]
                    )
                }
            }
        } catch {
            if DGZAIService.isXPCInterrupted(error) {
                return DGZPowerLoadResult(
                    samples: [], thermalEvents: [], tableUsed: nil,
                    accessible: false, unavailable: false, xpcInterrupted: true,
                    messageKey: "sandbox.error.xpc_interrupted_4097", messageArgs: []
                )
            }
            // hotd0g backend only grants Containers/Media/Library, not SystemGroup — expected.
            return DGZPowerLoadResult(
                samples: [], thermalEvents: [], tableUsed: nil,
                accessible: false, unavailable: true, xpcInterrupted: false,
                messageKey: "dgz.common.channel_unavailable", messageArgs: []
            )
        }
    }

    private static func queryClonedDatabase(limit: Int) throws -> ([DGZPowerSample], [DGZPowerThermalEvent], String?) {
        let fm = FileManager.default
        let snapDir = fm.temporaryDirectory.appendingPathComponent("dgz_pl_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: snapDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: snapDir) }

        let dstMain = snapDir.appendingPathComponent("CurrentPowerlog.PLSQL").path
        // Never open the original DB in SQLite — only our private sandbox copy.
        try fm.copyItem(atPath: powerlogDBPath, toPath: dstMain)
        try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: dstMain)
        for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: powerlogDBPath + suffix) {
            let src = powerlogDBPath + suffix
            let dst = dstMain + suffix
            if (try? fm.copyItem(atPath: src, toPath: dst)) != nil {
                _ = try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: dst)
            }
        }

        var db: OpaquePointer?
        var rc = sqlite3_open_v2(dstMain, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        if rc == SQLITE_OK, let testDB = db {
            var probeStmt: OpaquePointer?
            let probeRC = sqlite3_prepare_v2(testDB, "SELECT name FROM sqlite_master LIMIT 1;", -1, &probeStmt, nil)
            if let probeStmt { sqlite3_finalize(probeStmt) }
            if probeRC != SQLITE_OK {
                sqlite3_close_v2(testDB)
                db = nil
                try? fm.removeItem(atPath: dstMain + "-shm")
                rc = sqlite3_open_v2(dstMain, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil)
            }
        } else {
            if let existing = db { sqlite3_close_v2(existing) }
            db = nil
            try? fm.removeItem(atPath: dstMain + "-shm")
            rc = sqlite3_open_v2(dstMain, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil)
        }

        guard rc == SQLITE_OK, let validDB = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let db { sqlite3_close_v2(db) }
            throw NSError(domain: "DGZPowerSnapshot", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        sqlite3_busy_timeout(validDB, 1500)
        defer { sqlite3_close_v2(validDB) }

        let tables = allTables(in: validDB)
        let candidates = [
            "PLBatteryAgent_EventBackward_Battery",
            "PLBatteryAgent_EventForward_Battery",
            "PLBatteryAgent_EventBackward_BatteryUI",
            "PLBatteryAgent_EventPoint_Battery",
        ]
        let tableName = candidates.first(where: { tables.contains($0) })
            ?? tables.first(where: { $0.contains("PLBatteryAgent") && $0.hasSuffix("_Battery") })

        var samples: [DGZPowerSample] = []
        if let tableName {
            samples = queryBattery(db: validDB, table: tableName, limit: limit)
        }
        let thermals = queryThermalEvents(db: validDB, tables: tables)
        return (DGZPowerCore.normalizedSamples(samples), thermals, tableName)
    }

    private static func allTables(in db: OpaquePointer) -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table';", -1, &stmt, nil) == SQLITE_OK,
              let validStmt = stmt else { return [] }
        defer { sqlite3_finalize(validStmt) }
        var out: [String] = []
        while sqlite3_step(validStmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(validStmt, 0) { out.append(String(cString: c)) }
        }
        return out
    }

    private static func columnNames(in table: String, db: OpaquePointer) -> Set<String> {
        let safe = table.replacingOccurrences(of: "\"", with: "")
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\"\(safe)\");", -1, &stmt, nil) == SQLITE_OK,
              let validStmt = stmt else { return [] }
        defer { sqlite3_finalize(validStmt) }
        var cols = Set<String>()
        while sqlite3_step(validStmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(validStmt, 1) { cols.insert(String(cString: c)) }
        }
        return cols
    }

    private static func queryBattery(db: OpaquePointer, table: String, limit: Int) -> [DGZPowerSample] {
        let safeTable = table.replacingOccurrences(of: "\"", with: "")
        let cols = columnNames(in: table, db: db)
        guard cols.contains("timestamp") else { return [] }

        func pick(_ names: [String]) -> String {
            for n in names where cols.contains(n) { return "\"\(n)\"" }
            return "NULL"
        }

        let safeLimit = min(max(limit, 1), 20_000)
        let sql = "SELECT timestamp, \(pick(["Level", "CurrentCapacity", "BatteryLevel"])), \(pick(["Voltage"])), \(pick(["Temperature"])) FROM \"\(safeTable)\" ORDER BY timestamp DESC LIMIT \(safeLimit);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let validStmt = stmt else { return [] }
        defer { sqlite3_finalize(validStmt) }

        func colDouble(_ idx: Int32) -> Double? {
            guard sqlite3_column_type(validStmt, idx) != SQLITE_NULL else { return nil }
            return sqlite3_column_double(validStmt, idx)
        }

        var out: [DGZPowerSample] = []
        while sqlite3_step(validStmt) == SQLITE_ROW {
            guard let ts = colDouble(0), let level = colDouble(1) else { continue }
            let rawTemp = colDouble(3).map { abs($0) > 120.0 ? $0 / 100.0 : $0 }
            out.append(DGZPowerSample(
                timestamp: ts,
                level: level,
                voltage: colDouble(2),
                temperature: rawTemp
            ))
        }
        return out
    }

    private static func queryThermalEvents(db: OpaquePointer, tables: [String]) -> [DGZPowerThermalEvent] {
        let candidates = [
            "PLThermalAgent_EventPoint_ThermalStatus",
            "PLXPCAgent_EventPoint_ThermalLevel",
            "PLThermalMonitorAgent_EventPoint_ThermalLevel",
        ]
        guard let tableName = candidates.first(where: { tables.contains($0) })
            ?? tables.first(where: { $0.localizedCaseInsensitiveContains("Thermal") && $0.contains("Event") })
        else { return [] }
        let safeTable = tableName.replacingOccurrences(of: "\"", with: "")
        let cols = columnNames(in: tableName, db: db)
        guard cols.contains("timestamp"),
              let levelCol = ["ThermalLevel", "thermalLevel", "Level", "State"].first(where: { cols.contains($0) })
        else { return [] }

        let sql = "SELECT timestamp, \"\(levelCol)\" FROM \"\(safeTable)\" ORDER BY timestamp DESC LIMIT 12;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let validStmt = stmt else { return [] }
        defer { sqlite3_finalize(validStmt) }

        var out: [DGZPowerThermalEvent] = []
        while sqlite3_step(validStmt) == SQLITE_ROW {
            if sqlite3_column_type(validStmt, 0) == SQLITE_NULL || sqlite3_column_type(validStmt, 1) == SQLITE_NULL { continue }
            out.append(DGZPowerThermalEvent(
                timestamp: DGZPowerCore.normalizedTimestamp(sqlite3_column_double(validStmt, 0)),
                levelCode: Int(sqlite3_column_int(validStmt, 1))
            ))
        }
        return out
    }
}
