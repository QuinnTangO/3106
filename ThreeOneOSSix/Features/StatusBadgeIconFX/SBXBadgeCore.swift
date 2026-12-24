import Foundation

struct SBXBadgeItem: Identifiable, Equatable {
    let bundleID: String
    let displayName: String
    var badge: String

    var id: String { bundleID }
}

struct SBXBadgeBackup: Codable, Equatable {
    var createdAt: Date
    var badges: [String: String]
}

/// Pure badge rules and SQL strings for FrontBoard `applicationState.db`.
/// Schema verified against Facet `BadgeStore.swift` SQL statements.
enum SBXBadgeCore {
    static let badgeKey = "SBApplicationBadgeKey"
    static let maxBadgeCharacters = 64

    // Exact schema:
    //   key_tab(id, key)
    //   application_identifier_tab(id, application_identifier)
    //   kvs(application_identifier, key, value) -- `value` holds badge string or integer
    static let selectBadgesSQL = """
        SELECT a.application_identifier, kvs.value
        FROM kvs
        JOIN application_identifier_tab a ON kvs.application_identifier = a.id
        JOIN key_tab k ON kvs.key = k.id
        WHERE k.key = ?
        """

    static let insertIdentifierSQL =
        "INSERT OR IGNORE INTO application_identifier_tab (application_identifier) VALUES (?)"
    static let insertKeySQL =
        "INSERT OR IGNORE INTO key_tab (key) VALUES (?)"
    static let selectIdentifierIDSQL =
        "SELECT id FROM application_identifier_tab WHERE application_identifier = ?"
    static let selectKeyIDSQL =
        "SELECT id FROM key_tab WHERE key = ?"
    static let selectKVSExistsSQL =
        "SELECT 1 FROM kvs WHERE application_identifier = ? AND key = ?"
    static let updateBadgeSQL =
        "UPDATE kvs SET value = ? WHERE application_identifier = ? AND key = ?"
    static let insertBadgeSQL =
        "INSERT INTO kvs (value, application_identifier, key) VALUES (?, ?, ?)"
    static let deleteSingleBadgeSQL = """
        DELETE FROM kvs
        WHERE application_identifier IN (SELECT id FROM application_identifier_tab WHERE application_identifier = ?)
          AND key IN (SELECT id FROM key_tab WHERE key = ?)
        """
    static let deleteAllBadgesSQL =
        "DELETE FROM kvs WHERE key IN (SELECT id FROM key_tab WHERE key = ?)"

    static func validBundleID(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 255, !value.contains("\0") else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
            }
        }
    }

    /// Normalizes user input: trims whitespace/newlines; `"0"` and empty string mean clear.
    static func normalizeBadgeInput(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "0" { return "" }
        return String(trimmed.prefix(maxBadgeCharacters))
    }

    static func badgeInputError(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("\0") { return "sbx.error.badgeInvalidCharacters" }
        if trimmed.count > maxBadgeCharacters { return "sbx.error.badgeTooLong" }
        return nil
    }

    /// Treats `"0"`-like integer strings with zero value as empty for display/backups.
    static func isEmptyBadgeValue(_ value: String?) -> Bool {
        guard let value else { return true }
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        if let n = Int64(t), n == 0 { return true }
        return false
    }

    /// Empty-value overwrite protection: never replace a non-empty saved backup value with an empty one.
    static func shouldReplaceBadgeBackup(oldValue: String?, newValue: String?) -> Bool {
        if isEmptyBadgeValue(newValue) && !isEmptyBadgeValue(oldValue) {
            return false
        }
        return true
    }

    /// Merges a fresh read of badges into an existing non-empty snapshot without losing values
    /// that have already been cleared from the live database by the user or by this app.
    static func mergeBadgeBackups(existing: [String: String], current: [String: String]) -> [String: String] {
        var merged = existing
        for (bundleID, newValue) in current where validBundleID(bundleID) {
            let old = existing[bundleID]
            if shouldReplaceBadgeBackup(oldValue: old, newValue: newValue) {
                if isEmptyBadgeValue(newValue) {
                    merged[bundleID] = ""
                } else {
                    merged[bundleID] = newValue
                }
            }
        }
        merged = merged.filter { !isEmptyBadgeValue($0.value) }
        return merged
    }

    /// Decodes TEXT badge values which may be a plain string, integer text, or a JSON string literal.
    static func decodeBadgeText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""),
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded == "0" ? "" : decoded
        }
        if let n = Int64(trimmed), n == 0 { return "" }
        return raw
    }

    static func decodeBadgeBLOB(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            if let n = plist as? NSNumber { return n.int64Value == 0 ? "" : n.stringValue }
            if let s = plist as? String { return s }
        }
        if let s = String(data: data, encoding: .utf8) { return decodeBadgeText(s) }
        return ""
    }

    static func sanitizedBadgeMap(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (bundleID, value) in raw where validBundleID(bundleID) {
            let v = decodeBadgeText(value)
            if !isEmptyBadgeValue(v) { out[bundleID] = v }
        }
        return out
    }
}
