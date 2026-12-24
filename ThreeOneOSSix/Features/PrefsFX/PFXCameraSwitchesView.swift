import SwiftUI

/// Native Camera switches entry — writes `com.apple.camera.plist` (never MG).
struct PFXCameraSwitchesView: View {
    @Environment(\.appLanguage) private var language

    init() {}

    var body: some View {
        let available = PFXCameraSwitchesCore.availableSpecs(
            osMajor: PFXDeviceInfo.osMajor,
            iPhoneMajor: PFXDeviceInfo.iPhoneMajor
        )
        PFXSpecSwitchesList(
            domain: .camera,
            specs: available,
            groups: PFXCameraSwitchesCore.groups,
            groupTitleKeys: [
                "cameraBase": "pfx.cam.group.base",
                "cameraFeatures": "pfx.cam.group.features"
            ],
            ownedKeys: PFXCameraSwitchesCore.allOwnedKeys,
            effectNoticeKey: "pfx.cam.effect_notice",
            riskNoticeKey: "pfx.cam.risk_notice",
            restoreSuccessKey: "pfx.cam.restore_done",
            livePreview: nil
        )
        .navigationTitle(language.text("pfx.cam.title"))
    }
}
