// SPDX-License-Identifier: GPL-3.0-only
// Shared backup-index persistence, grant fallback and restore helpers for CFX modules.

import Foundation

enum CFXStoreSupport {
    static func moduleDirectory(_ module: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("3106/FeatureBackups/\(module)", isDirectory: true)
    }

    static func loadIndex<T: Decodable>(_ type: T.Type, module: String, fileName: String = "index.json") -> T? {
        let url = moduleDirectory(module).appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func saveIndex<T: Encodable>(_ value: T, module: String, fileName: String = "index.json") throws {
        let dir = moduleDirectory(module)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        try data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
    }

    static func withGrantFallback<T>(
        directories: [String],
        writable: Bool,
        _ body: () throws -> T
    ) throws -> T {
        try runGrant(directories: directories, offset: 0, writable: writable, body: body)
    }

    private static func runGrant<T>(
        directories: [String],
        offset: Int,
        writable: Bool,
        body: () throws -> T
    ) throws -> T {
        guard offset < directories.count else {
            throw CocoaError(.fileReadNoPermission)
        }
        var grantError: Error?
        var bodyResult: Result<T, Error>?
        do {
            bodyResult = try SandboxAccess.withGrant(directory: directories[offset], writable: writable) {
                do { return .success(try body()) }
                catch { return .failure(error) }
            }
        } catch {
            grantError = error
        }
        // Never retry a body that already ran (avoids repeating partial writes);
        // fall back to the next grant directory only when the grant itself failed.
        if let bodyResult {
            return try bodyResult.get()
        }
        if offset + 1 < directories.count {
            return try runGrant(directories: directories, offset: offset + 1, writable: writable, body: body)
        }
        throw grantError ?? CocoaError(.fileReadNoPermission)
    }

    /// Restores backups recorded by BackupRecord.id via BackupCenter.shared.records + restore(record).
    /// Must be called while the caller holds a write sandbox grant for the target directories.
    /// When a newer version snapshot exists alongside an untouched `.original` record for the same
    /// target path, prefer `.original` so one-tap restore returns the factory bytes directly.
    @discardableResult
    static func restoreBackupIDs(_ ids: [UUID]) -> (restored: Int, failures: [String]) {
        let all = BackupCenter.shared.records(feature: nil)
        var chosenByPath: [String: BackupRecord] = [:]
        var orderedPaths: [String] = []
        for id in ids {
            guard let record = all.first(where: { $0.id == id }) else { continue }
            let path = record.targetPath
            if chosenByPath[path] == nil { orderedPaths.append(path) }
            let preferred = all.first(where: { $0.targetPath == path && $0.kind == .original }) ?? record
            if let existing = chosenByPath[path] {
                if existing.kind != .original || preferred.kind == .original {
                    chosenByPath[path] = preferred
                }
            } else {
                chosenByPath[path] = preferred
            }
        }
        var restored = 0
        var failures: [String] = []
        for path in orderedPaths.sorted() {
            guard let record = chosenByPath[path] else { continue }
            do {
                try BackupCenter.shared.restore(record)
                restored += 1
            } catch {
                failures.append("\((path as NSString).lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (restored, failures)
    }

    /// Moves any accidentally/externally created files into the App sandbox quarantine area.
    /// Never hard-deletes user data.
    static func quarantine(path: String, module: String) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return true }
        let qDir = moduleDirectory(module).appendingPathComponent("Quarantine", isDirectory: true)
        do {
            try fm.createDirectory(at: qDir, withIntermediateDirectories: true)
            let dest = qDir.appendingPathComponent("\(UUID().uuidString)-\((path as NSString).lastPathComponent)")
            try fm.moveItem(atPath: path, toPath: dest.path)
            return true
        } catch {
            return false
        }
    }
}
