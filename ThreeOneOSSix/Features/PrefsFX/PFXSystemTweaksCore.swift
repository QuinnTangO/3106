import Foundation

/// System tweaks written to `.GlobalPreferences.plist` ONLY.
/// Strictly disjoint from `PFXLiquidGlassCore` owned keys.
/// Keys/values cross-checked against Facet `SBCatalog` (`Core/SpringBoard.swift`).
enum PFXSystemTweaksCore {
    static let timeFormatKey = "AppleICUTimeFormatStrings"
    static let timeFormatValue: [String: String] = ["1": "HH:mm:ss", "2": "HH:mm:ss"]

    static let groups: [String] = ["developer", "statusbar", "springboard"]

    static func groupTitleKey(_ group: String) -> String {
        switch group {
        case "developer": return "pfx.sys.group.developer"
        case "statusbar": return "pfx.sys.group.statusbar"
        default: return "pfx.sys.group.springboard"
        }
    }

    static let specs: [PFXPreferenceSpec] = [
        PFXPreferenceSpec(
            key: "MetalForceHudEnabled",
            activeValue: true,
            group: "developer",
            titleKey: "pfx.sys.metal_hud.title",
            subtitleKey: "pfx.sys.metal_hud.sub",
            systemImage: "speedometer"
        ),
        PFXPreferenceSpec(
            key: "AppleICUTimeFormatStrings",
            activeValue: timeFormatValue,
            group: "statusbar",
            titleKey: "pfx.sys.time_seconds.title",
            subtitleKey: "pfx.sys.time_seconds.sub",
            systemImage: "clock.badge.checkmark"
        ),
        PFXPreferenceSpec(
            key: "AccessoryDeveloperEnabled",
            activeValue: true,
            group: "developer",
            titleKey: "pfx.sys.accessory_dev.title",
            subtitleKey: "pfx.sys.accessory_dev.sub",
            systemImage: "cable.connector.horizontal"
        ),
        PFXPreferenceSpec(
            key: "UIStatusBarShowBuildVersion",
            activeValue: true,
            group: "statusbar",
            titleKey: "pfx.sys.build_version.title",
            subtitleKey: "pfx.sys.build_version.sub",
            systemImage: "number.square"
        ),
        PFXPreferenceSpec(
            key: "SBDisableClockIconSecondsHand",
            activeValue: true,
            group: "statusbar",
            titleKey: "pfx.sys.clock_seconds.title",
            subtitleKey: "pfx.sys.clock_seconds.sub",
            systemImage: "clock.arrow.circlepath"
        ),
        PFXPreferenceSpec(
            key: "SBDisableIconFlyInAnimation",
            activeValue: true,
            group: "springboard",
            titleKey: "pfx.sys.icon_flyin.title",
            subtitleKey: "pfx.sys.icon_flyin.sub",
            systemImage: "square.grid.3x3.topleft.filled"
        ),
        PFXPreferenceSpec(
            key: "SBDisableParallax",
            activeValue: true,
            group: "springboard",
            titleKey: "pfx.sys.parallax.title",
            subtitleKey: "pfx.sys.parallax.sub",
            systemImage: "rectangle.3.group"
        ),
        PFXPreferenceSpec(
            key: "SBNeverBreadcrumb",
            activeValue: true,
            group: "springboard",
            titleKey: "pfx.sys.breadcrumb.title",
            subtitleKey: "pfx.sys.breadcrumb.sub",
            systemImage: "arrow.uturn.left"
        ),
        PFXPreferenceSpec(
            key: "SBHideLowPowerAlerts",
            activeValue: true,
            group: "springboard",
            titleKey: "pfx.sys.low_power.title",
            subtitleKey: "pfx.sys.low_power.sub",
            systemImage: "battery.25"
        ),
        PFXPreferenceSpec(
            key: "SBDontLockAfterCrash",
            activeValue: true,
            group: "springboard",
            titleKey: "pfx.sys.no_lock_crash.title",
            subtitleKey: "pfx.sys.no_lock_crash.sub",
            systemImage: "lock.open"
        ),
        PFXPreferenceSpec(
            key: "SBShowRSSI",
            activeValue: true,
            group: "statusbar",
            titleKey: "pfx.sys.rssi.title",
            subtitleKey: "pfx.sys.rssi.sub",
            systemImage: "antenna.radiowaves.left.and.right"
        )
    ]

    static var allOwnedKeys: Set<String> {
        specs.reduce(into: Set<String>()) { $0.formUnion($1.allOwnedKeys()) }
    }

    static var mainKeys: Set<String> {
        Set(specs.map { $0.key })
    }

    static func pendingChanges(
        toggleDraft: [String: Bool],
        doubleDraft: [String: Double] = [:],
        baseline: [String: Any]
    ) -> [String: Any?] {
        PFXPreferenceCore.buildPendingChanges(
            specs: specs,
            toggleDraft: toggleDraft,
            doubleDraft: doubleDraft,
            baseline: baseline
        )
    }
}
