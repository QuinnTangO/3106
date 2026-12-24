import SwiftUI

/// Liquid Glass customization entry — 19 Solarium/SB specs in `.GlobalPreferences.plist`.
struct PFXLiquidGlassView: View {
    @Environment(\.appLanguage) private var language

    init() {}

    var body: some View {
        PFXSpecSwitchesList(
            domain: .globalPreferences,
            specs: PFXLiquidGlassCore.specs,
            groups: PFXLiquidGlassCore.groups,
            groupTitleKeys: [
                "specular": "pfx.lg.group.specular",
                "surface": "pfx.lg.group.surface",
                "swiftui": "pfx.lg.group.swiftui",
                "opacity": "pfx.lg.group.opacity",
                "refraction": "pfx.lg.group.refraction"
            ],
            ownedKeys: PFXLiquidGlassCore.allOwnedKeys,
            effectNoticeKey: "pfx.lg.effect_notice",
            riskNoticeKey: "pfx.lg.risk_notice",
            restoreSuccessKey: "pfx.restore_done_respring",
            livePreview: { toggles, doubles in
                AnyView(PFXLiquidGlassPreviewCard(toggleDraft: toggles, doubleDraft: doubles))
            }
        )
        .navigationTitle(language.text("pfx.lg.title"))
    }
}

struct PFXLiquidGlassPreviewCard: View {
    @Environment(\.appLanguage) private var language

    let toggleDraft: [String: Bool]
    let doubleDraft: [String: Double]

    init(toggleDraft: [String: Bool], doubleDraft: [String: Double]) {
        self.toggleDraft = toggleDraft
        self.doubleDraft = doubleDraft
    }

    private func flag(_ key: String) -> Bool { toggleDraft[key] ?? false }

    private var forceFallback: Bool {
        flag("UISolariumForceFallback") || flag("com.apple.SwiftUI.DisableSolarium")
    }

    private var rimOpacity: Double {
        if flag("SBDisableSpecularEverywhere") { return 0.05 }
        if flag(PFXLiquidGlassCore.specularOpacityKey) {
            let value = doubleDraft[PFXLiquidGlassCore.specularOpacityKey] ?? PFXLiquidGlassCore.defaultSpecularOpacity
            return min(1.0, max(0.0, value * 3.5))
        }
        return 0.38
    }

    private var borderOpacity: Double {
        if flag(PFXLiquidGlassCore.borderOpacityKey) {
            return doubleDraft[PFXLiquidGlassCore.borderOpacityKey] ?? PFXLiquidGlassCore.defaultBorderOpacity
        }
        return 0.16
    }

    private var hdrGlowOpacity: Double {
        // Switch ON = write SolariumAllowHDR = false = toned-down HDR highlight.
        flag("SolariumAllowHDR") ? 0.04 : 0.20
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(language.text("pfx.lg.preview_title"), systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }

            if #available(iOS 26.0, *) {
                glassPreviewModern
            } else {
                glassPreviewLegacy
                FXNoticeCard(
                    text: language.text("pfx.lg.preview_fallback_note"),
                    systemImage: "info.circle.fill",
                    tint: .blue
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.28), Color.purple.opacity(0.24), Color.blue.opacity(0.22)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    @available(iOS 26.0, *)
    private var glassPreviewModern: some View {
        let glassStyle: Glass = forceFallback ? Glass.identity : Glass.regular
        return VStack(spacing: 16) {
            GlassEffectContainer(spacing: 14) {
                HStack(spacing: 14) {
                    Text("Aa")
                        .font(.title2.weight(.bold))
                        .frame(width: 64, height: 44)
                        .glassEffect(glassStyle, in: Capsule())

                    if forceFallback {
                        Button("Glass") {}
                            .buttonStyle(.bordered)
                    } else {
                        Button("Glass") {}
                            .buttonStyle(.glass)
                    }

                    Image(systemName: forceFallback ? "square.fill" : "drop.fill")
                        .font(.title3)
                        .frame(width: 48, height: 44)
                        .glassEffect(glassStyle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(language.text("pfx.lg.preview_sample"))
                    .font(.headline)
                Text("Solarium · \(String(format: "%.2f", doubleDraft[PFXLiquidGlassCore.specularOpacityKey] ?? PFXLiquidGlassCore.defaultSpecularOpacity))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(forceFallback ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .glassEffect(glassStyle, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(rimOpacity), lineWidth: 1.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(borderOpacity), lineWidth: 3)
                    .blur(radius: 4)
            )
            .shadow(color: Color.white.opacity(hdrGlowOpacity), radius: 14, x: 0, y: 4)
        }
    }

    private var glassPreviewLegacy: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Text("Aa")
                    .font(.title2.weight(.bold))
                    .frame(width: 64, height: 44)
                    .background(.ultraThinMaterial, in: Capsule())
                Label("Glass", systemImage: "drop.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.thinMaterial, in: Capsule())
                Spacer()
            }
            Text(language.text("pfx.lg.preview_sample"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}
