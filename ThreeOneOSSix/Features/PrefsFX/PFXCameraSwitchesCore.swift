import Foundation

/// Native Camera preference switches — writes `com.apple.camera.plist` ONLY
/// (never Managed Preferences). Keys & companions verified in Facet
/// `Core/SpringBoard.swift` (group "Camera" and hardware/OS-gated "Camera Features").
enum PFXCameraSwitchesCore {
    static let groups: [String] = ["cameraBase", "cameraFeatures"]

    static func groupTitleKey(_ group: String) -> String {
        group == "cameraBase" ? "pfx.cam.group.base" : "pfx.cam.group.features"
    }

    static let specs: [PFXPreferenceSpec] = [
        PFXPreferenceSpec(
            key: "CAMUserPreferenceEnableHistogram",
            activeValue: true,
            companionKeys: ["CAMFeatureDevelopmentEnableHistogram": true],
            group: "cameraBase",
            titleKey: "pfx.cam.histogram.title",
            subtitleKey: "pfx.cam.histogram.sub",
            systemImage: "chart.bar.fill"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceEnableZoomPIP",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.zoom_pip.title",
            subtitleKey: "pfx.cam.zoom_pip.sub",
            systemImage: "plus.magnifyingglass"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceEnableCaptureIndicators",
            activeValue: true,
            companionKeys: ["CAMFeatureDevelopmentCaptureIndicatorsSupported": true],
            group: "cameraBase",
            titleKey: "pfx.cam.capture_indicators.title",
            subtitleKey: "pfx.cam.capture_indicators.sub",
            systemImage: "camera.metering.matrix"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceAlwaysShowExposureDurationIndicator",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.shutter.title",
            subtitleKey: "pfx.cam.shutter.sub",
            systemImage: "timer"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceAlwaysShowWhiteBalanceIndicator",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.wb.title",
            subtitleKey: "pfx.cam.wb.sub",
            systemImage: "thermometer.sun"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceAlwaysShowLensApertureIndicator",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.aperture.title",
            subtitleKey: "pfx.cam.aperture.sub",
            systemImage: "camera.aperture"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceAlwaysShowLensPositionIndicator",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.lens_pos.title",
            subtitleKey: "pfx.cam.lens_pos.sub",
            systemImage: "location.circle"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceAlwaysShowFrontPIPIndicator",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.front_pip.title",
            subtitleKey: "pfx.cam.front_pip.sub",
            systemImage: "camera.viewfinder"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceDisableBurstFromTimer",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.disable_timer_burst.title",
            subtitleKey: "pfx.cam.disable_timer_burst.sub",
            systemImage: "timer.square"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferencePreserveAllSettings",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.preserve_all.title",
            subtitleKey: "pfx.cam.preserve_all.sub",
            systemImage: "pin.fill"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceStarburstMitigation",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.starburst.title",
            subtitleKey: "pfx.cam.starburst.sub",
            systemImage: "rays"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceProvenanceCaptureEnabled",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.c2pa.title",
            subtitleKey: "pfx.cam.c2pa.sub",
            systemImage: "checkmark.seal"
        ),
        PFXPreferenceSpec(
            key: "CAMUserPreferenceSolCamShowOrientationOverlay",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.orientation.title",
            subtitleKey: "pfx.cam.orientation.sub",
            systemImage: "rotate.3d"
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentDisableAudio",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.disable_audio.title",
            subtitleKey: "pfx.cam.disable_audio.sub",
            systemImage: "speaker.slash.fill"
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentUsePhoneAltLayout",
            activeValue: true,
            group: "cameraBase",
            titleKey: "pfx.cam.alt_layout.title",
            subtitleKey: "pfx.cam.alt_layout.sub",
            systemImage: "rectangle.2.swap"
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentFrontRearSimultaneousVideo",
            activeValue: true,
            companionKeys: [
                "CAMUserPreferenceEnableFrontRearSimultaneousVideo": true,
                "CAMUserPreferencePreserveFrontRearSimultaneousVideoEnabled": true
            ],
            group: "cameraBase",
            titleKey: "pfx.cam.dual_video.title",
            subtitleKey: "pfx.cam.dual_video.sub",
            systemImage: "video.badge.plus"
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentAllowSuperWideTeleNightMode",
            activeValue: true,
            group: "cameraFeatures",
            titleKey: "pfx.cam.night_tele.title",
            subtitleKey: "pfx.cam.night_tele.sub",
            systemImage: "moon.fill",
            maxIPhoneMajor: 12
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentAllowCinematicAudio",
            activeValue: true,
            group: "cameraFeatures",
            titleKey: "pfx.cam.cinematic_audio.title",
            subtitleKey: "pfx.cam.cinematic_audio.sub",
            systemImage: "waveform",
            maxIPhoneMajor: 16
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentAllowTrueVideo",
            activeValue: true,
            group: "cameraFeatures",
            titleKey: "pfx.cam.true_video.title",
            subtitleKey: "pfx.cam.true_video.sub",
            systemImage: "video.fill",
            maxIPhoneMajor: 16
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentAllowSmartFraming",
            activeValue: true,
            group: "cameraFeatures",
            titleKey: "pfx.cam.smart_framing.title",
            subtitleKey: "pfx.cam.smart_framing.sub",
            systemImage: "viewfinder",
            minOSMajor: 26,
            maxIPhoneMajor: 17
        ),
        PFXPreferenceSpec(
            key: "CAMFeatureDevelopmentAllowAutoSmartFraming",
            activeValue: true,
            group: "cameraFeatures",
            titleKey: "pfx.cam.auto_framing.title",
            subtitleKey: "pfx.cam.auto_framing.sub",
            systemImage: "viewfinder.circle",
            minOSMajor: 26,
            maxIPhoneMajor: 17
        )
    ]

    static var allOwnedKeys: Set<String> {
        specs.reduce(into: Set<String>()) { $0.formUnion($1.allOwnedKeys()) }
    }

    static var mainKeys: Set<String> {
        Set(specs.map { $0.key })
    }

    /// Facet `DeviceFilter.matches` semantics: `minOSMajor` gates iOS major;
    /// `maxIPhoneMajor` hides keys on hardware newer than the given iPhone major
    /// (iPhone17,* is iPhone 16; nil hardware identifier on an iPhone is not filtered).
    static func isSwitchAvailable(
        minOSMajor: Int? = nil,
        maxIPhoneMajor: Int? = nil,
        osMajor: Int,
        iPhoneMajor: Int?
    ) -> Bool {
        if let minOS = minOSMajor, osMajor < minOS { return false }
        if let maxHW = maxIPhoneMajor, let hw = iPhoneMajor, hw > maxHW { return false }
        return true
    }

    static func isSwitchAvailable(_ spec: PFXPreferenceSpec, osMajor: Int, iPhoneMajor: Int?) -> Bool {
        isSwitchAvailable(
            minOSMajor: spec.minOSMajor,
            maxIPhoneMajor: spec.maxIPhoneMajor,
            osMajor: osMajor,
            iPhoneMajor: iPhoneMajor
        )
    }

    static func availableSpecs(osMajor: Int, iPhoneMajor: Int?) -> [PFXPreferenceSpec] {
        specs.filter { spec in
            isSwitchAvailable(spec, osMajor: osMajor, iPhoneMajor: iPhoneMajor)
        }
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
