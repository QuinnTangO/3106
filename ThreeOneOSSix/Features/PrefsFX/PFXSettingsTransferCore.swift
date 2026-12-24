import Foundation

/// Swift's `Result` constrains Failure: Error and String is not an Error; this
/// two-case enum preserves the exact `.success(values)` / `.failure(String code)`
/// shape without adding a risky global `String: Error` conformance.
enum PFXTransferValidation {
    case success([String: Any])
    case failure(String)
}

/// Versioned JSON export/import restricted to the union of preference keys managed
/// by the PFX package. Never imports or exports arbitrary system preference keys.
enum PFXSettingsTransferCore {
    static let formatIdentifier = "3106.prefs.v1"
    static let maxByteCount = 2 * 1024 * 1024
    static let maxStringLength = 64
    static let maxDictEntries = 32
    static let maxDictKeyLength = 32

    static let errorTooLarge = "pfx.transfer.err.too_large"
    static let errorInvalidJSON = "pfx.transfer.err.invalid_json"
    static let errorBadFormat = "pfx.transfer.err.bad_format"
    static let errorInvalidValue = "pfx.transfer.err.invalid_value"

    static var domainMap: [String: PFXPreferenceDomain] {
        var map: [String: PFXPreferenceDomain] = [:]
        func register(keys: Set<String>, domain: PFXPreferenceDomain) {
            for key in keys { map[key] = domain }
        }
        register(keys: PFXLiquidGlassCore.allOwnedKeys, domain: .globalPreferences)
        register(keys: PFXSystemTweaksCore.allOwnedKeys, domain: .globalPreferences)
        register(keys: PFXCameraSwitchesCore.allOwnedKeys, domain: .camera)
        register(keys: PFXRadioCore.airDropOwnedKeys, domain: .sharingd)
        register(keys: PFXRadioCore.watchOwnedKeys, domain: .nanoRegistry)
        return map
    }

    static var allowedKeys: Set<String> {
        Set(domainMap.keys)
    }

    static var globalOwnedKeys: Set<String> {
        PFXLiquidGlassCore.allOwnedKeys.union(PFXSystemTweaksCore.allOwnedKeys)
    }

    static var cameraOwnedKeys: Set<String> {
        PFXCameraSwitchesCore.allOwnedKeys
    }

    /// Only these domains ever receive imported values (no extra CF domains).
    static func ownedKeys(for domain: PFXPreferenceDomain) -> Set<String> {
        switch domain {
        case .globalPreferences: return globalOwnedKeys
        case .camera: return cameraOwnedKeys
        case .sharingd: return PFXRadioCore.airDropOwnedKeys
        case .nanoRegistry: return PFXRadioCore.watchOwnedKeys
        }
    }

    static func isBoolean(_ value: Any) -> Bool {
        guard let num = value as? NSNumber else { return false }
        return CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    private static func isControlScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 32 || scalar.value == 127
    }

    private static func isSafeDictKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.count <= maxDictKeyLength else { return false }
        let allowedScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return key.unicodeScalars.allSatisfy { scalar in
            allowedScalars.contains(scalar)
        }
    }

    /// Whitelisted value types: Bool, Int, Double (finite), String (<=64 chars),
    /// or a flat string dictionary (<=32 entries, safe ASCII keys, values <=64
    /// chars without control characters). Arrays, null, nested dictionaries,
    /// NSNull and non-finite numbers are all rejected.
    static func isAllowedValue(_ value: Any) -> Bool {
        let unwrapped = PFXPreferenceCore.unwrappedOptional(value) ?? value
        if isBoolean(unwrapped) {
            return true
        }
        if let stringValue = unwrapped as? String {
            return stringValue.count <= maxStringLength
                && stringValue.unicodeScalars.allSatisfy({ !isControlScalar($0) })
        }
        if let number = unwrapped as? NSNumber {
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite else { return false }
            let isIntegerType = String(cString: number.objCType) != "d"
                && String(cString: number.objCType) != "f"
            if isIntegerType {
                return doubleValue >= Double(Int.min) && doubleValue <= Double(Int.max)
            }
            return true
        }
        if let dict = unwrapped as? [String: Any] {
            guard !dict.isEmpty, dict.count <= maxDictEntries else { return false }
            for (key, rawEntry) in dict {
                guard isSafeDictKey(key),
                      let stringEntry = PFXPreferenceCore.unwrappedOptional(rawEntry) as? String,
                      stringEntry.count <= maxStringLength,
                      stringEntry.unicodeScalars.allSatisfy({ !isControlScalar($0) }) else {
                    return false
                }
            }
            return true
        }
        return false
    }

    static func validateAndFilter(
        jsonData: Data,
        allowedKeys: Set<String>
    ) -> PFXTransferValidation {
        guard jsonData.count > 0, jsonData.count <= maxByteCount else {
            return .failure(errorTooLarge)
        }
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: jsonData, options: [])
        } catch {
            return .failure(errorInvalidJSON)
        }
        guard let root = rawObject as? [String: Any] else {
            return .failure(errorInvalidJSON)
        }
        guard let format = root["format"] as? String, format == formatIdentifier else {
            return .failure(errorBadFormat)
        }
        guard let valuesDict = root["values"] as? [String: Any] else {
            return .failure(errorInvalidJSON)
        }

        var filtered: [String: Any] = [:]
        for (key, rawValue) in valuesDict {
            guard allowedKeys.contains(key) else { continue }
            let unwrapped = PFXPreferenceCore.unwrappedOptional(rawValue)
            guard let value = unwrapped, isAllowedValue(value) else {
                return .failure(errorInvalidValue)
            }
            filtered[key] = value
        }
        return .success(filtered)
    }

    static func makeExportData(
        values: [String: Any],
        allowedKeys: Set<String>,
        date: Date = Date()
    ) throws -> Data {
        var safeValues: [String: Any] = [:]
        for (key, value) in values where allowedKeys.contains(key) {
            if let unwrapped = PFXPreferenceCore.unwrappedOptional(value), isAllowedValue(unwrapped) {
                safeValues[key] = unwrapped
            }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let root: [String: Any] = [
            "format": formatIdentifier,
            "exportedAt": formatter.string(from: date),
            "values": safeValues
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    static func exportFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "3106-Prefs-\(formatter.string(from: date)).json"
    }

    /// Groups validated imported key/value pairs by their owning domain using
    /// `updateValue` so value types (Bool/Int/Double/String/Dict) are preserved.
    static func groupByDomain(
        _ values: [String: Any],
        map: [String: PFXPreferenceDomain]? = nil
    ) -> [PFXPreferenceDomain: [String: Any?]] {
        let domainLookup = map ?? domainMap
        var grouped: [PFXPreferenceDomain: [String: Any?]] = [:]
        for (key, value) in values {
            guard let domain = domainLookup[key] else { continue }
            var bucket = grouped[domain] ?? [:]
            bucket.updateValue(value, forKey: key)
            grouped[domain] = bucket
        }
        return grouped
    }

    static func countByDomain(_ values: [String: Any]) -> [PFXPreferenceDomain: Int] {
        var counts: [PFXPreferenceDomain: Int] = [:]
        for key in values.keys {
            guard let domain = domainMap[key] else { continue }
            counts[domain, default: 0] += 1
        }
        return counts
    }
}
