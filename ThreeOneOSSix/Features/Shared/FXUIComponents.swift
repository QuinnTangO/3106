import SwiftUI

/// Shared row label with a 10pt icon-to-text gap (matches project UI guideline
/// of 9-10pt spacing rather than cramped icons).
struct FXRowLabel: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String = "square.grid.2x2"
    var tint: Color = .accentColor

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Capsule badge switch (not a conventional sliding round-dot toggle). The
/// trailing capsule flips between a checkmark capsule and an outline capsule
/// with an accent-tinted fill animation, honouring Reduce Motion.
struct FXCapsuleToggle: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    let isOn: Bool
    var tint: Color = .accentColor
    let onChange: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            if let systemImage {
                FXRowLabel(title: title, subtitle: subtitle, systemImage: systemImage, tint: tint)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 12)
            Button {
                onChange(!isOn)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isOn ? "checkmark" : "circle")
                        .font(.system(size: 11, weight: .bold))
                    Text(isOn ? "ON" : "OFF")
                        .font(.caption2.weight(.heavy))
                }
                .foregroundStyle(isOn ? Color.white : Color.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isOn ? tint : Color.secondary.opacity(0.16))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isOn ? tint.opacity(0.0) : Color.secondary.opacity(0.3), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isOn ? "ON" : "OFF")
        }
        .contentShape(Rectangle())
        .onTapGesture { onChange(!isOn) }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isOn)
    }
}

/// Pending-Apply bar shown via `.safeAreaInset(edge: .bottom)` while a draft
/// differs from applied state.
struct FXPendingApplyBar: View {
    let pendingCount: Int
    let applyTitle: String
    let discardTitle: String
    let onApply: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(pendingCount)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.primary)
                Text(discardTitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .onTapGesture { onDiscard() }
            }
            Button(discardTitle) { onDiscard() }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered)
            Spacer(minLength: 4)
            Button(applyTitle) { onApply() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct FXNoticeCard: View {
    let text: String
    var systemImage: String = "info.circle"
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
