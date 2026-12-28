import SwiftUI

/// Red inline banner shown on top of features that require the worse_query
/// backend's SystemGroup reach (MobileGestalt cache, ConfigurationProfiles,
/// …). On iOS 26.0–26.6.1 the bad_query backend covers app/daemon/group
/// containers only, so these pages would otherwise present enabled buttons
/// that all fail at write time — the banner names the reason up front,
/// per the operator's requirement (red text inside the feature menu).
struct BackendNoticeBanner: View {
    @Environment(\.appLanguage) private var language
    /// Feature-specific unavailability copy key; the generic default explains
    /// the backend split. Shown only when the backend cannot serve the page.
    var unavailableKey: String = "backend.notice.system_group"

    var body: some View {
        if SandboxAccess.systemGroupFeaturesUnavailable {
            VStack(alignment: .leading, spacing: 6) {
                Label(language.text("backend.notice.title"), systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                Text(language.text(unavailableKey))
                    .font(.footnote)
                    .foregroundStyle(.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.red.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.8)
            )
            .accessibilityElement(children: .combine)
        }
    }
}

/// Reusable inline notice card matching `BackendNoticeBanner` visual language
/// (same rounded tinted card used by reference projects' inline alert rows).
struct RouteStatusNoticeCard: View {
    let title: String
    let text: String
    let color: Color
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.footnote)
                .foregroundStyle(color.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(color.opacity(0.35), lineWidth: 0.8)
        )
        .accessibilityElement(children: .combine)
    }
}

enum RouteNoticeBuilder {
    /// Base route-split notice for the current backend:
    /// - > iOS 27.3 beta 1: worse_query is patched by Apple, hotd0g is primary.
    /// - ≤ iOS 27.3 beta 1: worse_query (legacy) first, hotd0g fallback.
    /// - When automatic fallback already fired this session: say so.
    static func routeModeCard(language: AppLanguage) -> RouteStatusNoticeCard? {
        switch SandboxAccess.backend {
        case .hotd0g:
            return RouteStatusNoticeCard(
                title: language.text("route.notice.title"),
                text: language.text("route.notice.hotd0g_primary"),
                color: .orange,
                systemImage: "arrow.triangle.2.circlepath.circle.fill"
            )
        case .worseQuery:
            if SandboxAccess.automaticFallbackNotice != nil {
                return RouteStatusNoticeCard(
                    title: language.text("route.notice.title"),
                    text: language.text("route.notice.fallback_active"),
                    color: .orange,
                    systemImage: "arrow.triangle.2.circlepath.circle.fill"
                )
            }
            return RouteStatusNoticeCard(
                title: language.text("route.notice.title"),
                text: language.text("route.notice.worse_first"),
                color: .blue,
                systemImage: "info.circle.fill"
            )
        case .kernel, .badQuery, .unsupported:
            return nil
        }
    }

    /// Specific actionable prompt for VoiceShortcuts XPC 4097 interruptions.
    static func hotD0gFailureCard(language: AppLanguage) -> RouteStatusNoticeCard? {
        guard Hotd0gAccess.isVoiceShortcutsInterruptedLive else { return nil }
        let advice = Hotd0gAccess.signatureAdvice()
        return RouteStatusNoticeCard(
            title: language.text("route.hotd0g.4097.title"),
            text: language.text(advice.key, arguments: advice.args),
            color: .red,
            systemImage: "exclamationmark.triangle.fill"
        )
    }

    static func shortRouteModeText(language: AppLanguage) -> String {
        switch SandboxAccess.backend {
        case .worseQuery:
            return language.text("route.mode.worse_short")
        case .hotd0g:
            return language.text("route.mode.hotd0g_short")
        case .kernel, .badQuery, .unsupported:
            return SandboxAccess.backend.displayName
        }
    }
}
