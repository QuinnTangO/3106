import Foundation

/// Pure value type describing the exact CacheExtra writes planned by the
/// region-country-code-only switch. Only `regionCode` is ever written; the
/// plan never writes booleans or `"1"` into `regionCode` (it is a `String`
/// country code such as `"LL"`), and never removes keys.
struct KPZRegionCodeWritePlan: Equatable {
    let values: [String: String]

    var isEmpty: Bool { values.isEmpty }

    var changedKeys: [String] { values.keys.sorted() }

    /// Applies only the planned keys onto a copy of `cacheExtra`, leaving every
    /// unrelated key (`regionInfo`, sysconfig region info, `modelNumber`, etc.)
    /// byte-identical.
    func applying(to cacheExtra: [String: Any]) -> [String: Any] {
        var copy = cacheExtra
        for (key, value) in values {
            copy[key] = value
        }
        return copy
    }
}

/// Pure Foundation logic for Erosion-CN's "Region Code LL Only" switch
/// (`MGRegionUnlockMode.regionCodeOnly` / `mgRegionRestrictionsBinding` in
/// `GestaltStore.swift`, fixed in `ca53c13` for polluted region toggles).
///
/// Upstream truth (verified from source, not guessed):
/// - Target key is `RegionCode` = `h63QSdBCiT/z0WU6rdQv6Q` (`GestaltKeys.regionCode`).
/// - Stored value is a String (`"LL"` when enabled), NOT a Bool and NOT `"1"`.
/// - Toggle state is `CacheExtra[RegionCode] as? String == "LL"`.
/// - Enabling writes ONLY `RegionCode = "LL"`. It never touches `regionInfo`
///   (`zHeENZu…`), sysconfig region info (`yK+xavym…`) or `modelNumber`
///   (`97JDvERp…`).
/// - Disabling restores the non-LL baseline code when known, otherwise `"CH"`.
///   If an old baseline snapshot was itself polluted with `"LL"`, restoring it
///   would keep the switch stuck ON — the exact `ca53c13` polluted-toggle bug.
enum KPZRegionCodeCore {
    static let regionCodeKey = "h63QSdBCiT/z0WU6rdQv6Q"
    static let enabledCode = "LL"
    static let fallbackRestoreCode = "CH"

    /// Current switch state derived by reading `RegionCode` only (never writes).
    static func currentBool(inCacheExtra cacheExtra: [String: Any]) -> Bool? {
        guard let code = cacheExtra[regionCodeKey] as? String else { return nil }
        return code == enabledCode
    }

    /// String value to store for `RegionCode`. On disable, a polluted baseline
    /// of `"LL"` (or empty value) falls back to `fallbackRestoreCode` instead of
    /// bouncing the toggle back ON.
    static func targetCountryCode(enable: Bool, baselineCountryCode: String? = nil) -> String {
        if enable { return enabledCode }
        if let baseline = baselineCountryCode,
           !baseline.isEmpty,
           baseline != enabledCode {
            return baseline
        }
        return fallbackRestoreCode
    }

    /// Pure plan for the `RegionCode`-only switch.
    /// - `canApplyPolicy` must be computed by the caller from
    ///   `GestaltBootSafetyPolicy.decideValueWrite` / `classify` (policy deny ->
    ///   empty plan, zero writes).
    /// - Only writes when `regionCode` already exists in `cacheExtra` as a
    ///   String (07-00 "existing keys only" rule: never invent missing keys).
    static func makeWritePlan(
        enable: Bool,
        cacheExtra: [String: Any],
        baselineCountryCode: String? = nil,
        canApplyPolicy: Bool
    ) -> KPZRegionCodeWritePlan {
        guard canApplyPolicy,
              cacheExtra[regionCodeKey] is String else {
            return KPZRegionCodeWritePlan(values: [:])
        }
        let target = targetCountryCode(enable: enable, baselineCountryCode: baselineCountryCode)
        return KPZRegionCodeWritePlan(values: [regionCodeKey: target])
    }

    /// Generic boolean-snapshot helper: returns the value to write, or `nil`
    /// when no write may be generated (policy denied or key absent).
    static func resolveBoolToggleValue(
        canApplyPolicy: Bool,
        keyExists: Bool,
        currentValue: Bool,
        targetValue: Bool
    ) -> Bool? {
        guard canApplyPolicy, keyExists else { return nil }
        _ = currentValue
        return targetValue
    }
}
