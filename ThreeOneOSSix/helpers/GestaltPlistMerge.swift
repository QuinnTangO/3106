import Foundation
import CoreFoundation

/// GestaltX #138: a field import is a patch, not a replacement document.
/// The device's current root is authoritative for layout keys; only explicit
/// CacheExtra keys from the import may be overwritten, and no key is removed.
/// Every candidate key is filtered through the boot-safety field policy:
/// identity / dangerous / new / non-boolean-capability writes are skipped and
/// reported in `blocked` (and `skipped`), never written blindly.
enum GestaltMergeError: Error, Equatable {
    case missingCacheExtra
    case layoutMismatch
    case unsupportedValueType(key: String)
}

enum GestaltPlistMerge {
    struct Result {
        var root: [String: Any]
        var overwritten: [String]
        var skipped: [String]
        var preserved: Int
        var blocked: [String] = []
    }

    static func mergingFieldImport(
        current: [String: Any],
        imported: [String: Any],
        machine: String = "",
        osMajor: Int = 0
    ) throws -> Result {
        guard let currentExtra = current["CacheExtra"] as? [String: Any],
              let importedExtra = imported["CacheExtra"] as? [String: Any] else {
            throw GestaltMergeError.missingCacheExtra
        }
        if let importedUUID = imported["CacheUUID"] as? String,
           let currentUUID = current["CacheUUID"] as? String,
           !IdentityComparator.caseInsensitiveEqual(importedUUID, currentUUID) {
            throw GestaltMergeError.layoutMismatch
        }
        // Imported root layout keys (CacheVersion / CacheData / private keys)
        // are intentionally DISCARDED by the patch merge — current root owns
        // them — so differing layout metadata is harmless here. CacheUUID is
        // still required to match above. (Import UI additionally validates
        // imported CacheVersion/CacheData length before calling merge.)
        var merged = current
        var extra = currentExtra
        var overwritten: [String] = []
        var skipped: [String] = []
        var blocked: [String] = []

        for (key, value) in importedExtra {
            guard let existing = extra[key] else {
                skipped.append(key)
                continue
            }
            guard isSupported(value) else {
                throw GestaltMergeError.unsupportedValueType(key: key)
            }

            let decision: GestaltBootDecision
            if let existingNumber = existing as? NSNumber,
               isBoolean(existingNumber),
               let incomingNumber = value as? NSNumber,
               isBoolean(incomingNumber) {
                decision = GestaltBootSafetyPolicy.decideFieldEdit(
                    key: key,
                    exists: true,
                    currentValue: existingNumber.boolValue,
                    requested: incomingNumber.boolValue,
                    valueIsBoolean: true,
                    machine: machine,
                    osMajor: osMajor
                )
            } else {
                decision = GestaltBootSafetyPolicy.decideFieldEdit(
                    key: key,
                    exists: true,
                    currentValue: (existing as? NSNumber)?.boolValue,
                    requested: false,
                    valueIsBoolean: false,
                    machine: machine,
                    osMajor: osMajor
                )
            }

            guard case .allow = decision,
                  valueTypesCompatible(existing, value) else {
                blocked.append(key)
                skipped.append(key)
                continue
            }

            extra[key] = value
            overwritten.append(key)
        }

        merged["CacheExtra"] = extra
        return Result(
            root: merged,
            overwritten: overwritten.sorted(),
            skipped: Array(Set(skipped)).sorted(),
            preserved: current.count - 1 + currentExtra.count - overwritten.count,
            blocked: blocked.sorted()
        )
    }

    /// Preserves CF type families: Boolean vs numeric vs String/Data/Date/
    /// Array/Dictionary must not change shape underneath MobileGestalt.
    static func valueTypesCompatible(_ existing: Any, _ incoming: Any) -> Bool {
        if let e = existing as? NSNumber {
            guard let i = incoming as? NSNumber else { return false }
            return isBoolean(e) == isBoolean(i)
        }
        if existing is String { return incoming is String && !(incoming is NSNumber) }
        if existing is Date { return incoming is Date }
        if existing is Data { return incoming is Data }
        if existing is [Any] { return incoming is [Any] }
        if existing is [String: Any] { return incoming is [String: Any] }
        return false
    }

    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func valuesEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (let l?, let r?):
            if let ln = l as? NSNumber, let rn = r as? NSNumber {
                guard isBoolean(ln) == isBoolean(rn) else { return false }
            }
            return (l as? NSObject)?.isEqual(r) ?? false
        default: return false
        }
    }

    private static func isSupported(_ value: Any) -> Bool {
        value is String || value is NSNumber || value is Date || value is Data
            || value is [Any] || value is [String: Any]
    }
}
