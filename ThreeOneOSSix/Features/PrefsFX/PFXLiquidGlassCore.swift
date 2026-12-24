import Foundation

/// Liquid Glass (Solarium) catalog — writes `.GlobalPreferences.plist` ONLY.
/// 19 switch/value specs (21 owned keys once companion keys are included).
/// Keys cross-checked against Facet `LiquidGlassCatalog` / `LiquidGlassModel`
/// and Erosion-CN `GlobalPreferencesView` / `GPKey`.
enum PFXLiquidGlassCore {
    static let specularOpacityKey = "UISolariumFloatingContentViewSpecularHighlightOpacity"
    static let borderOpacityKey = "UISolariumFloatingContentViewUnfocusedBorderOpacity"
    static let defaultSpecularOpacity: Double = 0.10
    static let defaultBorderOpacity: Double = 0.05

    static let groups: [String] = ["specular", "surface", "swiftui", "opacity", "refraction"]

    static func groupTitleKey(_ group: String) -> String {
        switch group {
        case "specular": return "pfx.lg.group.specular"
        case "surface": return "pfx.lg.group.surface"
        case "swiftui": return "pfx.lg.group.swiftui"
        case "opacity": return "pfx.lg.group.opacity"
        default: return "pfx.lg.group.refraction"
        }
    }

    static let specs: [PFXPreferenceSpec] = [
        PFXPreferenceSpec(
            key: "SBDisableDockSpecular",
            activeValue: true,
            group: "specular",
            titleKey: "pfx.lg.dock_specular.title",
            subtitleKey: "pfx.lg.dock_specular.sub",
            systemImage: "dock.rectangle"
        ),
        PFXPreferenceSpec(
            key: "SBDisableFolderSpecular",
            activeValue: true,
            group: "specular",
            titleKey: "pfx.lg.folder_specular.title",
            subtitleKey: "pfx.lg.folder_specular.sub",
            systemImage: "folder.fill"
        ),
        PFXPreferenceSpec(
            key: "SBDisableWidgetSpecular",
            activeValue: true,
            group: "specular",
            titleKey: "pfx.lg.widget_specular.title",
            subtitleKey: "pfx.lg.widget_specular.sub",
            systemImage: "square.stack.3d.up.fill"
        ),
        PFXPreferenceSpec(
            key: "SBDisableSpecularEverywhere",
            activeValue: true,
            companionKeys: ["SBDisableSpecularEverywhereUsingLSSAssertion": true],
            group: "specular",
            titleKey: "pfx.lg.specular_everywhere.title",
            subtitleKey: "pfx.lg.specular_everywhere.sub",
            systemImage: "sparkles"
        ),
        PFXPreferenceSpec(
            key: "SBExcludeAllClearGlassShadows",
            activeValue: true,
            group: "specular",
            titleKey: "pfx.lg.clear_shadows.title",
            subtitleKey: "pfx.lg.clear_shadows.sub",
            systemImage: "circle.lefthalf.filled"
        ),
        PFXPreferenceSpec(
            key: "SBDisableGlassDock",
            activeValue: true,
            group: "surface",
            titleKey: "pfx.lg.glass_dock.title",
            subtitleKey: "pfx.lg.glass_dock.sub",
            systemImage: "dock.rectangle"
        ),
        PFXPreferenceSpec(
            key: "SBUseFlatIconsEverywhere",
            activeValue: true,
            group: "surface",
            titleKey: "pfx.lg.flat_icons.title",
            subtitleKey: "pfx.lg.flat_icons.sub",
            systemImage: "app.fill"
        ),
        PFXPreferenceSpec(
            key: "SBDisallowGlassLockScreen",
            activeValue: true,
            group: "surface",
            titleKey: "pfx.lg.lockscreen_glass.title",
            subtitleKey: "pfx.lg.lockscreen_glass.sub",
            systemImage: "lock.fill"
        ),
        PFXPreferenceSpec(
            key: "UISolariumForceFallback",
            activeValue: true,
            companionKeys: ["SolariumForceFallback": true],
            group: "surface",
            titleKey: "pfx.lg.fallback_material.title",
            subtitleKey: "pfx.lg.fallback_material.sub",
            systemImage: "rectangle.fill"
        ),
        PFXPreferenceSpec(
            key: "com.apple.SwiftUI.DisableSolarium",
            activeValue: true,
            group: "swiftui",
            titleKey: "pfx.lg.swiftui_disable.title",
            subtitleKey: "pfx.lg.swiftui_disable.sub",
            systemImage: "swift"
        ),
        PFXPreferenceSpec(
            key: "com.apple.SwiftUI.IgnoreSolariumLinkedOnCheck",
            activeValue: true,
            group: "swiftui",
            titleKey: "pfx.lg.swiftui_linked.title",
            subtitleKey: "pfx.lg.swiftui_linked.sub",
            systemImage: "link"
        ),
        PFXPreferenceSpec(
            key: "com.apple.SwiftUI.IgnoreSolariumOptOut",
            activeValue: true,
            group: "swiftui",
            titleKey: "pfx.lg.swiftui_optout.title",
            subtitleKey: "pfx.lg.swiftui_optout.sub",
            systemImage: "hand.raised.fill"
        ),
        PFXPreferenceSpec(
            key: "com.apple.SwiftUI.IgnoreSolariumHardwareCheck",
            activeValue: true,
            group: "swiftui",
            titleKey: "pfx.lg.swiftui_hw.title",
            subtitleKey: "pfx.lg.swiftui_hw.sub",
            systemImage: "cpu"
        ),
        PFXPreferenceSpec(
            key: "UISolariumFloatingContentViewSpecularHighlightOpacity",
            activeValue: defaultSpecularOpacity,
            group: "opacity",
            titleKey: "pfx.lg.specular_opacity.title",
            subtitleKey: "pfx.lg.specular_opacity.sub",
            systemImage: "sun.max.fill",
            usesCustomDouble: true
        ),
        PFXPreferenceSpec(
            key: "UISolariumFloatingContentViewUnfocusedBorderOpacity",
            activeValue: defaultBorderOpacity,
            group: "opacity",
            titleKey: "pfx.lg.border_opacity.title",
            subtitleKey: "pfx.lg.border_opacity.sub",
            systemImage: "circle.dashed"
        ),
        PFXPreferenceSpec(
            key: "SolariumDisableOuterRefraction",
            activeValue: true,
            group: "refraction",
            titleKey: "pfx.lg.outer_refraction.title",
            subtitleKey: "pfx.lg.outer_refraction.sub",
            systemImage: "drop.fill"
        ),
        PFXPreferenceSpec(
            key: "SolariumAllowHDR",
            activeValue: false,
            group: "refraction",
            titleKey: "pfx.lg.disable_hdr.title",
            subtitleKey: "pfx.lg.disable_hdr.sub",
            systemImage: "sun.and.horizon.fill"
        ),
        PFXPreferenceSpec(
            key: "SBDisallowGlassTime",
            activeValue: true,
            group: "refraction",
            titleKey: "pfx.lg.glass_time.title",
            subtitleKey: "pfx.lg.glass_time.sub",
            systemImage: "clock.fill"
        ),
        PFXPreferenceSpec(
            key: "SBDisallowGlassButtons",
            activeValue: true,
            group: "refraction",
            titleKey: "pfx.lg.glass_buttons.title",
            subtitleKey: "pfx.lg.glass_buttons.sub",
            systemImage: "capsule.fill"
        )
    ]

    static var allOwnedKeys: Set<String> {
        specs.reduce(into: Set<String>()) { $0.formUnion($1.allOwnedKeys()) }
    }

    static var mainKeys: Set<String> {
        Set(specs.map { $0.key })
    }

    static func sliderStep(for key: String) -> Double {
        key == specularOpacityKey ? 0.02 : 0.01
    }

    static func sliderDefault(for key: String) -> Double {
        key == specularOpacityKey ? defaultSpecularOpacity : defaultBorderOpacity
    }

    static func sliderValue(for spec: PFXPreferenceSpec, in dict: [String: Any]) -> Double {
        (dict[spec.key] as? NSNumber)?.doubleValue ?? sliderDefault(for: spec.key)
    }

    static func toggleState(spec: PFXPreferenceSpec, in dict: [String: Any]) -> Bool {
        spec.isToggleOn(in: dict)
    }

    static func pendingChanges(
        toggleDraft: [String: Bool],
        doubleDraft: [String: Double],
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
