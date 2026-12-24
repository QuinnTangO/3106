import Foundation

/// Preference domains managed by the PFX package. Raw values name the App-sandbox
/// snapshot folders (`Application Support/3106/FeatureBackups/prefs-<rawValue>`).
enum PFXPreferenceDomain: String, CaseIterable {
    case globalPreferences = "globalPreferences"
    case camera = "camera"
    case sharingd = "sharingd"
    case nanoRegistry = "nanoRegistry"

    static let preferencesDirectory = "/private/var/mobile/Library/Preferences"

    /// CFPreferences domain identifier (without `.plist`).
    var domainString: String {
        switch self {
        case .globalPreferences: return ".GlobalPreferences"
        case .camera: return "com.apple.camera"
        case .sharingd: return "com.apple.sharingd"
        case .nanoRegistry: return "com.apple.NanoRegistry"
        }
    }

    var plistFileName: String { domainString + ".plist" }

    var plistPath: String { Self.preferencesDirectory + "/" + plistFileName }

    var snapshotDirectoryName: String { "prefs-" + rawValue }

    var usesAnyApplicationFlushDomain: Bool { self == .globalPreferences }

    /// Darwin notifications posted after a successful write, matching Facet's
    /// `PlistDomain.darwinNotifications`. SpringBoard/camera/global/nano keys do
    /// not have a verified lightweight notification in Facet; the UI explains
    /// respring / Camera relaunch / device restart instead of killing processes.
    var darwinNotifications: [String] {
        switch self {
        case .sharingd:
            return ["com.apple.Sharing.prefsChanged"]
        case .globalPreferences, .camera, .nanoRegistry:
            return []
        }
    }
}

/// Declarative switch/value specification. `activeValue` is the plist value that
/// activates the switch (usually `Bool true`, `false` for opt-out flags such as
/// `SolariumAllowHDR`, or a String / String-Dictionary / Double).
struct PFXPreferenceSpec: Identifiable {
    let key: String
    let activeValue: Any
    let companionKeys: [String: Any]
    let group: String
    let titleKey: String
    let subtitleKey: String
    let systemImage: String
    let minOSMajor: Int?
    let maxIPhoneMajor: Int?
    /// When true, the switch represents "custom value override is present"
    /// (Facet's opacity toggles) and `activeValue` is the default Double value.
    let usesCustomDouble: Bool

    var id: String { key }

    init(
        key: String,
        activeValue: Any,
        companionKeys: [String: Any] = [:],
        group: String = "default",
        titleKey: String,
        subtitleKey: String,
        systemImage: String = "slider.horizontal.3",
        minOSMajor: Int? = nil,
        maxIPhoneMajor: Int? = nil,
        usesCustomDouble: Bool = false
    ) {
        self.key = key
        self.activeValue = activeValue
        self.companionKeys = companionKeys
        self.group = group
        self.titleKey = titleKey
        self.subtitleKey = subtitleKey
        self.systemImage = systemImage
        self.minOSMajor = minOSMajor
        self.maxIPhoneMajor = maxIPhoneMajor
        self.usesCustomDouble = usesCustomDouble
    }

    func allOwnedKeys() -> Set<String> {
        Set(companionKeys.keys).union([key])
    }

    var sortedOwnedKeys: [String] { Array(allOwnedKeys()).sorted() }

    func isActive(in dict: [String: Any]) -> Bool {
        PFXPreferenceCore.valuesEqual(dict[key], activeValue)
    }

    func companionsMatch(in dict: [String: Any]) -> Bool {
        companionKeys.allSatisfy { entry in
            PFXPreferenceCore.valuesEqual(dict[entry.key], entry.value)
        }
    }

    /// UI on/off state for a switch: custom-double specs are "on" while their
    /// key exists in the plist (matching Facet), standard specs compare activeValue.
    func isToggleOn(in dict: [String: Any]) -> Bool {
        if usesCustomDouble { return dict[key] != nil }
        return isActive(in: dict)
    }

    func isAvailable(osMajor: Int, iPhoneMajor: Int?) -> Bool {
        if let minOS = minOSMajor, osMajor < minOS { return false }
        if let maxHW = maxIPhoneMajor, let hw = iPhoneMajor, hw > maxHW { return false }
        return true
    }

    /// Desired `[key: Any?]` patch for a draft toggle state. Turning on writes
    /// `activeValue` (or `customDouble` rounded to 2 decimals) plus companions.
    /// Turning off removes all owned keys (`nil`) so a switch never stays stuck
    /// at a previously written value; exact pre-edit values are restored via
    /// the page's owned-key snapshot (`restoreOwned`).
    func changes(isOn: Bool, customDouble: Double? = nil, baseline: [String: Any]) -> [String: Any?] {
        var result: [String: Any?] = [:]
        if isOn {
            let mainValue: Any
            if usesCustomDouble, let customDouble {
                mainValue = (customDouble * 100).rounded() / 100
            } else {
                mainValue = activeValue
            }
            result.updateValue(mainValue, forKey: key)
            for (companionKey, value) in companionKeys {
                result.updateValue(value, forKey: companionKey)
            }
        } else {
            for ownedKey in sortedOwnedKeys {
                result.updateValue(nil, forKey: ownedKey)
            }
        }
        return result
    }
}

/// Owned-keys snapshot. `presentInSnapshot` distinguishes keys that existed in
/// the baseline (with value in `snapshotValues`) from keys absent at baseline
/// (which must be removed on restore).
struct PFXPreferenceSnapshot {
    let domain: PFXPreferenceDomain
    let snapshotID: UUID
    let createdAt: Date
    let snapshotValues: [String: Any?]
    let presentInSnapshot: Set<String>

    var ownedKeys: Set<String> {
        Set(snapshotValues.keys).union(presentInSnapshot)
    }

    func restoring(current: [String: Any]) -> [String: Any] {
        PFXPreferenceCore.restoringOwnedKeys(
            current: current,
            snapshotValues: snapshotValues,
            presentInSnapshot: presentInSnapshot
        )
    }
}

enum PFXPreferenceCore {
    static let snapshotFormat = "pfx.snapshot.v1"

    static func unwrappedOptional(_ value: Any?) -> Any? {
        guard let value else { return nil }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        guard let child = mirror.children.first else { return nil }
        return unwrappedOptional(child.value)
    }

    /// Merges a patch into `dict`: non-nil values overwrite (preserving their
    /// original plist types), nil values remove the key. Never touches keys
    /// outside `changes`.
    static func applyingChanges(_ dict: [String: Any], changes: [String: Any?]) -> [String: Any] {
        var merged = dict
        for (key, rawBox) in changes {
            if let value = unwrappedOptional(rawBox) {
                merged[key] = value
            } else {
                merged.removeValue(forKey: key)
            }
        }
        return merged
    }

    /// Restores ONLY keys recorded in the snapshot: originally present keys get
    /// their original value back, originally absent keys are removed. Keys not
    /// in `snapshotValues` / `presentInSnapshot` are never modified.
    static func restoringOwnedKeys(
        current: [String: Any],
        snapshotValues: [String: Any?],
        presentInSnapshot: Set<String>
    ) -> [String: Any] {
        var result = current
        let allTracked = Set(snapshotValues.keys).union(presentInSnapshot)
        for key in allTracked {
            let originalBox = snapshotValues[key].flatMap { $0 }
            if presentInSnapshot.contains(key), let original = unwrappedOptional(originalBox) {
                result[key] = original
            } else {
                result.removeValue(forKey: key)
            }
        }
        return result
    }

    /// Type-aware equality for preference values. NSNumber(0)/Bool false bridge
    /// pitfalls are handled by comparing boolValue for Bool expectations and
    /// doubleValue for numeric expectations; dictionaries use NSDictionary isEqual.
    static func valuesEqual(_ lhs: Any?, _ rhs: Any) -> Bool {
        guard let left = unwrappedOptional(lhs), let right = unwrappedOptional(rhs) else {
            return false
        }
        if let expectedBool = right as? Bool {
            guard let num = left as? NSNumber else { return false }
            return num.boolValue == expectedBool
        }
        if let expectedDouble = right as? Double {
            guard let num = left as? NSNumber else { return false }
            return abs(num.doubleValue - expectedDouble) < 0.000001
        }
        if let expectedInt = right as? Int {
            guard let num = left as? NSNumber else { return false }
            return num.int64Value == Int64(expectedInt)
        }
        if let expectedString = right as? String {
            return (left as? String) == expectedString
        }
        if let expectedDict = right as? [String: Any] {
            guard let leftDict = left as? [String: Any] else { return false }
            return NSDictionary(dictionary: leftDict).isEqual(NSDictionary(dictionary: expectedDict))
        }
        if let expectedArray = right as? [Any] {
            guard let leftArray = left as? [Any] else { return false }
            return (leftArray as NSArray).isEqual(to: expectedArray)
        }
        return (left as? NSObject)?.isEqual(right as Any) ?? false
    }

    static func iPhoneMajor(fromMachineString machine: String) -> Int? {
        guard machine.hasPrefix("iPhone") else { return nil }
        let digits = machine.dropFirst("iPhone".count).prefix { $0.isNumber }
        return Int(digits)
    }

    /// Builds (or extends) an owned snapshot. Keys already tracked in `existing`
    /// keep their first-seen original value so multiple applies in a row still
    /// restore to the true initial baseline.
    static func makeSnapshot(
        domain: PFXPreferenceDomain,
        ownedKeys: Set<String>,
        current: [String: Any],
        existing: PFXPreferenceSnapshot? = nil,
        id: UUID = UUID(),
        date: Date = Date()
    ) -> PFXPreferenceSnapshot {
        var values: [String: Any?] = [:]
        var present = Set<String>()
        var snapshotID = id
        var createdAt = date
        var alreadyTracked = Set<String>()

        if let existing, existing.domain == domain {
            for key in existing.ownedKeys {
                let innerValue: Any? = existing.snapshotValues[key].flatMap { $0 }
                values.updateValue(innerValue, forKey: key)
            }
            present = existing.presentInSnapshot
            alreadyTracked = existing.ownedKeys
            snapshotID = existing.snapshotID
            createdAt = existing.createdAt
        }

        for key in ownedKeys where !alreadyTracked.contains(key) {
            if let value = current[key] {
                values.updateValue(value, forKey: key)
                present.insert(key)
            } else {
                values.updateValue(nil, forKey: key)
            }
        }

        return PFXPreferenceSnapshot(
            domain: domain,
            snapshotID: snapshotID,
            createdAt: createdAt,
            snapshotValues: values,
            presentInSnapshot: present
        )
    }

    /// JSON snapshot encoding via PropertyListSerialization (preserves Bool vs
    /// numeric NSNumber types on Darwin round-trip).
    static func encodeSnapshot(_ snapshot: PFXPreferenceSnapshot) throws -> Data {
        var presentDict: [String: Any] = [:]
        for key in snapshot.presentInSnapshot {
            let innerValue = snapshot.snapshotValues[key].flatMap { $0 }
            if let value = unwrappedOptional(innerValue) {
                presentDict[key] = value
            }
        }
        let absentKeys = snapshot.ownedKeys.subtracting(snapshot.presentInSnapshot).sorted()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let payload: [String: Any] = [
            "format": snapshotFormat,
            "domain": snapshot.domain.rawValue,
            "snapshotID": snapshot.snapshotID.uuidString,
            "createdAt": formatter.string(from: snapshot.createdAt),
            "present": presentDict,
            "absent": absentKeys
        ]
        guard JSONSerialization.isValidJSONObject(payload) else {
            throw PFXPreferenceCoreError.invalidSnapshot
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    static func decodeSnapshot(from data: Data) throws -> PFXPreferenceSnapshot {
        let raw = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dict = raw as? [String: Any],
              dict["format"] as? String == snapshotFormat,
              let domainRaw = dict["domain"] as? String,
              let domain = PFXPreferenceDomain(rawValue: domainRaw),
              let idString = dict["snapshotID"] as? String,
              let uuid = UUID(uuidString: idString),
              let present = dict["present"] as? [String: Any] else {
            throw PFXPreferenceCoreError.invalidSnapshot
        }
        var values: [String: Any?] = [:]
        for (key, value) in present {
            values.updateValue(value, forKey: key)
        }
        for key in dict["absent"] as? [String] ?? [] where present[key] == nil {
            values.updateValue(nil, forKey: key)
        }
        var createdAt = Date(timeIntervalSince1970: 0)
        if let dateString = dict["createdAt"] as? String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            createdAt = formatter.date(from: dateString) ?? createdAt
        }
        return PFXPreferenceSnapshot(
            domain: domain,
            snapshotID: uuid,
            createdAt: createdAt,
            snapshotValues: values,
            presentInSnapshot: Set(present.keys)
        )
    }

    /// Verifies all keys in `ownedKeys` are representable plist values in `dict`
    /// after applying `changes` (guards against accidental non-plist types).
    static func isValidPlistDictionary(_ dict: [String: Any]) -> Bool {
        PropertyListSerialization.propertyList(dict, isValidFor: .binary)
    }

    /// True when applying `changes` to `baseline` would change at least one key's
    /// presence or value (avoids redundant writes / enables Apply only when dirty).
    static func hasEffectiveChanges(_ changes: [String: Any?], relativeTo baseline: [String: Any]) -> Bool {
        for (key, rawBox) in changes {
            let desired = unwrappedOptional(rawBox)
            if let desired {
                if !valuesEqual(baseline[key], desired) { return true }
            } else if baseline[key] != nil {
                return true
            }
        }
        return false
    }

    static func buildToggleDraft(specs: [PFXPreferenceSpec], from baseline: [String: Any]) -> [String: Bool] {
        var draft: [String: Bool] = [:]
        for spec in specs { draft[spec.key] = spec.isToggleOn(in: baseline) }
        return draft
    }

    static func buildDoubleDraft(specs: [PFXPreferenceSpec], from baseline: [String: Any]) -> [String: Double] {
        var draft: [String: Double] = [:]
        for spec in specs where spec.usesCustomDouble {
            draft[spec.key] = (baseline[spec.key] as? NSNumber)?.doubleValue ?? (spec.activeValue as? Double ?? 0)
        }
        return draft
    }

    /// Computes the sparse merge patch between a draft and the latest disk
    /// baseline. Only changed specs contribute keys, and untouched keys from
    /// other pages (e.g. LiquidGlass vs SystemTweaks sharing `.GlobalPreferences`)
    /// are never included in the returned patch.
    static func buildPendingChanges(
        specs: [PFXPreferenceSpec],
        toggleDraft: [String: Bool],
        doubleDraft: [String: Double] = [:],
        baseline: [String: Any]
    ) -> [String: Any?] {
        var merged: [String: Any?] = [:]
        for spec in specs {
            let currentOn = spec.isToggleOn(in: baseline)
            let desiredOn = toggleDraft[spec.key] ?? currentOn
            let fallbackDouble = (spec.activeValue as? Double) ?? 0
            let defaultDiskDouble = (baseline[spec.key] as? NSNumber)?.doubleValue ?? fallbackDouble
            let desiredDouble = doubleDraft[spec.key] ?? defaultDiskDouble

            var changed = desiredOn != currentOn
            if spec.usesCustomDouble && desiredOn && currentOn {
                let roundedDesired = (desiredDouble * 100).rounded() / 100
                changed = changed || abs(roundedDesired - defaultDiskDouble) > 0.0005
            }
            guard changed else { continue }

            let patch = spec.changes(
                isOn: desiredOn,
                customDouble: spec.usesCustomDouble ? desiredDouble : nil,
                baseline: baseline
            )
            for (k, valueBox) in patch {
                merged.updateValue(valueBox, forKey: k)
            }
        }
        return merged
    }
}

enum PFXPreferenceCoreError: LocalizedError {
    case invalidSnapshot

    var errorDescription: String? {
        switch self {
        case .invalidSnapshot:
            return "pfx.error.snapshot_invalid"
        }
    }
}
