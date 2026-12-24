import SwiftUI

/// System tweaks entry — 11 specs in `.GlobalPreferences.plist`, strictly
/// disjoint from `PFXLiquidGlassCore` owned keys.
struct PFXSystemTweaksView: View {
    @Environment(\.appLanguage) private var language

    init() {}

    var body: some View {
        PFXSpecSwitchesList(
            domain: .globalPreferences,
            specs: PFXSystemTweaksCore.specs,
            groups: PFXSystemTweaksCore.groups,
            groupTitleKeys: [
                "developer": "pfx.sys.group.developer",
                "statusbar": "pfx.sys.group.statusbar",
                "springboard": "pfx.sys.group.springboard"
            ],
            ownedKeys: PFXSystemTweaksCore.allOwnedKeys,
            effectNoticeKey: "pfx.sys.effect_notice",
            riskNoticeKey: "pfx.sys.risk_notice",
            restoreSuccessKey: "pfx.restore_done_respring",
            livePreview: nil
        )
        .navigationTitle(language.text("pfx.sys.title"))
    }
}
