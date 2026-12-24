import SwiftUI

/// Region / Siri AI page (YumEdit parity): shows the current region
/// snapshot, native-model Siri AI enablement for verified machines, and the
/// experimental mode for older devices behind the full-screen risk
/// confirmation. All writes go through GestaltRegionService, which refuses
/// unknown machines and missing region fields before touching the cache.
struct GestaltRegionView: View {
    @Environment(\.appLanguage) private var language
    @State private var snapshot: GestaltRegionService.RegionSnapshot?
    @State private var isBusy = false
    @State private var showNativeConfirmation = false
    @State private var showIdentityRescueConfirmation = false
    @State private var showRegionSwitchConfirmation = false
    @State private var pendingRegion: RegionTarget?
    @State private var selectedRegionCode: String = "LL"
    @State private var activeAlert: RegionAlert?
    @State private var hasLoaded = false
    private var currentNativeModel: GestaltSiriModel? {
        guard let machine = snapshot?.machine else { return nil }
        return GestaltRegionService.siriNativeModels.first { $0.id == machine }
    }

    private var currentIPadModel: GestaltSiriModel? {
        guard let machine = snapshot?.machine else { return nil }
        return GestaltRegionService.siriIPadModels.first { $0.id == machine }
    }

    var body: some View {
        List {
            BackendNoticeBanner(unavailableKey: "backend.notice.region")
            snapshotSection
            switchRegionSection
            regionCodeOnlySection
            nativeSection
            experimentalSection
        }
        .navigationTitle(language.text("gestalt.region.title"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { reload() }
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            reload()
        }
        .sheet(isPresented: $showNativeConfirmation) {
            RiskConfirmationView(
                titleKey: "gestalt.region.native_confirm_title",
                riskKey: "risk.gestalt.regionNative",
                confirmActionKey: "common.confirm"
            ) {
                applyNative()
            }
        }
        .alert(
            language.text("gestalt.identity.restore_physical"),
            isPresented: $showIdentityRescueConfirmation
        ) {
            Button(language.text("gestalt.identity.restore_physical")) {
                applyPhysicalIdentityRescue()
            }
            Button(language.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("gestalt.identity.restore_physical_detail"))
        }
        .sheet(isPresented: $showRegionSwitchConfirmation) {
            RiskConfirmationView(
                titleKey: "gestalt.region.switch_confirm_title",
                riskKey: "risk.gestalt.regionSwitch",
                confirmActionKey: "gestalt.region.switch_apply",
                // Declared before the trailing closure: the initializer lists
                // `onCancel` ahead of `onConfirm`, so multiple trailing
                // closures would bind in the wrong order.
                onCancel: { pendingRegion = nil }
            ) {
                applySelectedRegion()
            }
        }
        .alert(item: $activeAlert, content: alertContent)
    }

    /// Only offered when the snapshot loaded — without it there is no
    /// current-region value to seed the picker with, and an unseeded picker
    /// would show a region the device does not actually have.
    @ViewBuilder
    private var switchRegionSection: some View {
        if let snapshot {
            Section {
                Picker(language.text("gestalt.region.switch_header"), selection: $selectedRegionCode) {
                    ForEach(RegionTargets.all) { target in
                        Text(target.displayName).tag(target.code)
                    }
                    // The device may sit on a region outside this list; keep it
                    // selectable so the picker never lies about the current value.
                    if RegionTargets.target(forRegionText: snapshot.region) == nil {
                        Text(language.text("gestalt.region.switch_unknown"))
                            .tag(RegionTargets.target(forRegionText: snapshot.region)?.code ?? snapshot.region)
                    }
                }
                .disabled(isBusy)
                Button {
                    guard let target = selectedTarget else { return }
                    pendingRegion = target
                    showRegionSwitchConfirmation = true
                } label: {
                    Label(language.text("gestalt.region.switch_apply"), systemImage: "globe.asia.australia")
                }
                // Applying the region the device already has changes nothing
                // but still rewrites the cache and forces a restart. A region
                // outside the list has no target to write, so it is disabled
                // too rather than failing after the confirmation.
                .disabled(isBusy || selectedTarget == nil || selectedTarget?.code == currentRegionCode)
            } header: {
                Label(language.text("gestalt.region.switch_header"), systemImage: "globe")
            } footer: {
                Text(language.text("gestalt.region.switch_footer"))
            }
            .onAppear {
                // Seed once; afterwards the user's own selection must not be
                // reset by a reload.
                if shouldSeedSelection,
                   let target = RegionTargets.target(forRegionText: snapshot.region) {
                    selectedRegionCode = target.code
                }
            }
        }
    }

    // MARK: - Sections

    /// Country-code-only switch (Erosion `Region Code LL Only`): toggling this
    /// row is the ONLY trigger for `applyRegionCodeOnly`. The binding getter is
    /// read-only (`snapshot.country` / `RegionCode`), so merely viewing or
    /// refreshing the page never writes the MG cache.
    private var regionCodeOnlySection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { snapshot?.country == "LL" },
                set: { newValue in applyRegionCodeOnly(newValue) }
            )) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(language.text("kpz.region_code_only.title"))
                        .font(.body)
                    Text(language.text("kpz.region_code_only.subtitle"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(isBusy || snapshot == nil)
            .padding(.vertical, 4)
        }
    }


    private var snapshotSection: some View {
        Section {
            if let snapshot {
                LabeledContent(language.text("gestalt.region.machine")) {
                    Text(snapshot.machine)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent(language.text("gestalt.region.country")) {
                    Text(snapshot.country).font(.caption.monospaced())
                }
                LabeledContent(language.text("gestalt.region.sales")) {
                    Text(snapshot.region).font(.caption.monospaced())
                }
                LabeledContent(language.text("gestalt.region.sysconfig")) {
                    Text(snapshot.regionFromSysconfig ?? language.text("gestalt.region.value_missing"))
                        .font(.caption.monospaced())
                }
                LabeledContent(language.text("gestalt.region.noncache")) {
                    Text(snapshot.nonCacheRegionInfo ?? language.text("gestalt.region.value_missing"))
                        .font(.caption.monospaced())
                }
                LabeledContent(language.text("gestalt.region.mode")) {
                    Text(regionModeText(snapshot.unlockMode))
                        .font(.caption)
                }
                LabeledContent(language.text("gestalt.region.regulatory")) {
                    Text(snapshot.regulatory).font(.caption.monospaced())
                }
                if snapshot.hasStaleNonCacheValue {
                    Label {
                        Text(language.text(
                            "gestalt.region.stale_warning",
                            snapshot.nonCacheRegionInfo ?? "",
                            snapshot.region
                        ))
                        .font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } else {
                Text(language.text("gestalt.region.error.missing_fields"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Label(language.text("gestalt.region.snapshot_header"), systemImage: "globe")
        } footer: {
            Text(language.text("gestalt.region.snapshot_footer"))
        }
    }

    private func regionModeText(_ mode: GestaltRegionService.RegionSnapshot.UnlockMode) -> String {
        switch mode {
        case .fullUS: return language.text("gestalt.region.mode.full_us")
        case .codeOnly: return language.text("gestalt.region.mode.code_only")
        case .other: return language.text("gestalt.region.mode.other")
        }
    }

    private var nativeSection: some View {
        Section {
            if let native = currentNativeModel {
                VStack(alignment: .leading, spacing: 4) {
                    Text(language.text("gestalt.region.native_model", native.name))
                        .font(.subheadline.weight(.medium))
                    Text(language.text("gestalt.region.native_detail"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    showNativeConfirmation = true
                } label: {
                    Label(language.text("gestalt.region.native_apply"), systemImage: "sparkles")
                }
                .disabled(isBusy)
            } else if currentIPadModel != nil {
                Text(language.text("gestalt.region.ipad_native_note"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text(language.text("gestalt.region.native_unavailable"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Label(language.text("gestalt.region.native_header"), systemImage: "brain.head.profile")
        }
    }

    private var experimentalSection: some View {
        // Full-machine experimental spoofing is permanently retired (voice
        // resource / Face ID / identity corruption). Replace the old toggle +
        // doomed red button with a concise notice and the safe physical rescue.
        Section {
            Text(language.text("gestalt.region.experimental_disabled_notice"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                showIdentityRescueConfirmation = true
            } label: {
                Label(language.text("gestalt.identity.restore_physical"), systemImage: "checkmark.shield")
            }
            .disabled(isBusy)
        } header: {
            Label(language.text("gestalt.region.experimental_header"), systemImage: "shield.lefthalf.filled")
        }
    }

    // MARK: - Actions

    private func applyRegionCodeOnly(_ enable: Bool) {
        guard !isBusy else { return }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try GestaltRegionService.applyRegionCodeOnly(enable: enable)
                DispatchQueue.main.async {
                    isBusy = false
                    activeAlert = .message(language.text("kpz.region_code_only.applied"))
                    reload()
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    activeAlert = .message(language.errorText(error))
                }
            }
        }
    }

    private func reload() {
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = try? GestaltRegionService.snapshot()
            DispatchQueue.main.async {
                snapshot = loaded
                isBusy = false
            }
        }
    }

    /// Seeds the picker from the live snapshot without clobbering a selection
    /// the user already made. `selectedRegionCode` starts as `"LL"`, so the
    /// seed only fires while the picker still holds that default and the
    /// device reports a different, known region.
    private var shouldSeedSelection: Bool {
        guard let snapshot,
              selectedRegionCode == "LL",
              let current = RegionTargets.target(forRegionText: snapshot.region) else { return false }
        return current.code != "LL"
    }

    /// Region text as stored on the device, e.g. `CH/A`.
    private var currentRegionCode: String? {
        guard let snapshot else { return nil }
        return RegionTargets.target(forRegionText: snapshot.region)?.code
    }

    /// The picker's selection resolved back to a target. Nil when the device
    /// sits on a region outside `RegionTargets.all`.
    private var selectedTarget: RegionTarget? {
        RegionTargets.all.first { $0.code == selectedRegionCode }
    }

    /// Applies the pending region through the risk-confirmed path.
    private func applySelectedRegion() {
        guard let target = pendingRegion else { return }
        pendingRegion = nil
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try GestaltRegionService.applyRegion(target: target)
                let loaded = try? GestaltRegionService.snapshot()
                DispatchQueue.main.async {
                    snapshot = loaded
                    isBusy = false
                    SoundEffects.play(.success)
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    activeAlert = .message(language.errorText(error))
                }
            }
        }
    }

    private func applyNative() {
        guard let native = currentNativeModel else { return }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try GestaltRegionService.applySiriAINative(nativeModel: native)
                let loaded = try? GestaltRegionService.snapshot()
                DispatchQueue.main.async {
                    snapshot = loaded
                    isBusy = false
                    SoundEffects.play(.success)
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    activeAlert = .message(language.errorText(error))
                }
            }
        }
    }

    private func applyPhysicalIdentityRescue() {
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try MobileGestaltService.restorePhysicalHardwareIdentity()
                let loaded = try? GestaltRegionService.snapshot()
                DispatchQueue.main.async {
                    snapshot = loaded
                    isBusy = false
                    SoundEffects.play(.success)
                    activeAlert = .message(language.text("gestalt.identity.restored"))
                }
            } catch {
                DispatchQueue.main.async {
                    isBusy = false
                    SoundEffects.play(.failure)
                    activeAlert = .message(language.errorText(error))
                }
            }
        }
    }

    private func alertContent(for alert: RegionAlert) -> Alert {
        Alert(
            title: Text(language.text("gestalt.region.title")),
            message: Text(alert.message),
            dismissButton: .default(Text(language.text("common.ok")))
        )
    }
}

enum RegionAlert: Identifiable {
    case message(String)

    var message: String {
        if case .message(let value) = self { return value }
        return ""
    }

    var id: String { "region-\(message)" }
}
