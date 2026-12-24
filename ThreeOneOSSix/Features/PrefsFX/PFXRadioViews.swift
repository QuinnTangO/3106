import SwiftUI

/// AirDrop permanent "Everyone" entry — writes `com.apple.sharingd.plist`.
struct PFXAirDropSettingsView: View {
    @Environment(\.appLanguage) private var language

    @State private var diskDict: [String: Any] = [:]
    @State private var fileExisted = true
    @State private var unlimitedDraft = false
    @State private var setEveryoneDraft = false
    @State private var hasSnapshot = false
    @State private var isBusy = false
    @State private var statusText: String? = nil
    @State private var statusIsError = false
    @State private var showRestoreConfirm = false
    @State private var didLoad = false

    init() {}

    private var baselineUnlimited: Bool {
        PFXRadioCore.isAirDropPermanentEveryone(in: diskDict)
    }

    private var baselineEveryoneSelected: Bool {
        PFXRadioCore.isAirDropEveryoneModeSelected(in: diskDict)
    }

    private var desiredPatch: [String: Any?] {
        PFXRadioCore.airDropChanges(
            unlimitedEveryone: unlimitedDraft,
            setEveryoneNow: setEveryoneDraft,
            baseline: diskDict
        )
    }

    private var pendingCount: Int {
        guard PFXPreferenceCore.hasEffectiveChanges(desiredPatch, relativeTo: diskDict) else { return 0 }
        var count = 0
        for (key, box) in desiredPatch {
            let desired = PFXPreferenceCore.unwrappedOptional(box)
            if let desired {
                if !PFXPreferenceCore.valuesEqual(diskDict[key], desired) { count += 1 }
            } else if diskDict[key] != nil {
                count += 1
            }
        }
        return count
    }

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: baselineUnlimited
                        ? language.text("pfx.airdrop.status_active")
                        : language.text("pfx.airdrop.status_inactive"),
                    systemImage: baselineUnlimited ? "checkmark.seal.fill" : "person.crop.circle.badge.questionmark",
                    tint: baselineUnlimited ? .green : .secondary
                )
                FXNoticeCard(
                    text: language.text("pfx.airdrop.mode_current") + " " + currentModeText,
                    systemImage: "dot.radiowaves.left.and.right",
                    tint: .blue
                )
                if !fileExisted {
                    FXNoticeCard(
                        text: language.text("pfx.file_missing_notice"),
                        systemImage: "doc.badge.plus",
                        tint: .orange
                    )
                }
                if let statusText {
                    PFXNoticeBanner(text: statusText, isError: statusIsError, onDismiss: { self.statusText = nil })
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            Section {
                FXCapsuleToggle(
                    title: language.text("pfx.airdrop.unlimited.title"),
                    subtitle: language.text("pfx.airdrop.unlimited.sub"),
                    systemImage: "infinity",
                    isOn: unlimitedDraft,
                    tint: .green,
                    onChange: { newVal in
                        unlimitedDraft = newVal
                        if newVal { setEveryoneDraft = true }
                    }
                )
                .padding(.vertical, 6)

                FXCapsuleToggle(
                    title: language.text("pfx.airdrop.set_mode.title"),
                    subtitle: language.text("pfx.airdrop.set_mode.sub"),
                    systemImage: "person.3.fill",
                    isOn: setEveryoneDraft,
                    tint: .blue,
                    onChange: { newVal in
                        setEveryoneDraft = newVal
                    }
                )
                .padding(.vertical, 6)
            }

            Section {
                Button {
                    showRestoreConfirm = true
                } label: {
                    Label(language.text("pfx.restore_page_snapshot"), systemImage: "arrow.uturn.backward.circle.fill")
                }
                .disabled(isBusy || !hasSnapshot)
            } footer: {
                Text(language.text("pfx.airdrop.footer"))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("pfx.airdrop.title"))
        .safeAreaInset(edge: .bottom) {
            if pendingCount > 0 {
                FXPendingApplyBar(
                    pendingCount: pendingCount,
                    applyTitle: language.text("pfx.apply_changes"),
                    discardTitle: language.text("pfx.discard_changes"),
                    onApply: applyDraft,
                    onDiscard: discardDraft
                )
            }
        }
        .overlay {
            if isBusy {
                ProgressView()
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            reloadFromDisk()
        }
        .alert(language.text("pfx.restore_confirm_title"), isPresented: $showRestoreConfirm) {
            Button(role: .cancel) {} label: { Text(language.text("common.cancel")) }
            Button(role: .destructive) { performRestore() } label: { Text(language.text("pfx.restore_action")) }
        } message: {
            Text(language.text("pfx.restore_confirm_message"))
        }
    }

    private var currentModeText: String {
        if let mode = diskDict[PFXRadioCore.airDropDiscoverableKey] as? String, !mode.isEmpty {
            return mode
        }
        return language.text("pfx.airdrop.mode_default")
    }

    private func runAsync<T>(
        _ work: @escaping () throws -> T,
        onSuccess: @escaping (T) -> Void
    ) {
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try work() }
            DispatchQueue.main.async {
                isBusy = false
                switch outcome {
                case .success(let value): onSuccess(value)
                case .failure(let error):
                    statusIsError = true
                    statusText = language.errorText(error)
                }
            }
        }
    }

    private func applyDiskState(dict: [String: Any], existed: Bool, snap: Bool) {
        diskDict = dict
        fileExisted = existed
        hasSnapshot = snap
        unlimitedDraft = PFXRadioCore.isAirDropPermanentEveryone(in: dict)
        setEveryoneDraft = PFXRadioCore.isAirDropEveryoneModeSelected(in: dict)
    }

    private func reloadFromDisk() {
        runAsync(
            {
                let dict = try PFXPreferenceStore.readDomainDictionary(.sharingd)
                let existed = (try? PFXPreferenceStore.domainFileExists(.sharingd)) ?? true
                let snap = PFXPreferenceStore.hasSnapshot(for: .sharingd)
                return (dict, existed, snap)
            },
            onSuccess: { tuple in
                applyDiskState(dict: tuple.0, existed: tuple.1, snap: tuple.2)
            }
        )
    }

    private func applyDraft() {
        let patch = desiredPatch
        runAsync(
            {
                _ = try PFXPreferenceStore.applyChanges(
                    .sharingd,
                    changes: patch,
                    snapshotOwnedKeys: PFXRadioCore.airDropOwnedKeys
                )
                let dict = try PFXPreferenceStore.readDomainDictionary(.sharingd)
                let existed = (try? PFXPreferenceStore.domainFileExists(.sharingd)) ?? true
                return (dict, existed, true)
            },
            onSuccess: { tuple in
                applyDiskState(dict: tuple.0, existed: tuple.1, snap: tuple.2)
                statusIsError = false
                statusText = language.text("pfx.airdrop.apply_done")
            }
        )
    }

    private func discardDraft() {
        unlimitedDraft = baselineUnlimited
        setEveryoneDraft = baselineEveryoneSelected
        statusText = nil
    }

    private func performRestore() {
        runAsync(
            {
                _ = try PFXPreferenceStore.restoreOwned(domain: .sharingd)
                let dict = try PFXPreferenceStore.readDomainDictionary(.sharingd)
                let existed = (try? PFXPreferenceStore.domainFileExists(.sharingd)) ?? true
                return (dict, existed)
            },
            onSuccess: { tuple in
                applyDiskState(dict: tuple.0, existed: tuple.1, snap: false)
                statusIsError = false
                statusText = language.text("pfx.airdrop.restore_done")
            }
        )
    }
}

/// Apple Watch cross-version pairing entry — writes `com.apple.NanoRegistry.plist`.
struct PFXWatchPairingView: View {
    @Environment(\.appLanguage) private var language

    @State private var diskDict: [String: Any] = [:]
    @State private var fileExisted = true
    @State private var targetMaxVersion: Int = PFXRadioCore.defaultWatchTargetMaxVersion
    @State private var allowLegacyWatches = true
    @State private var hasSnapshot = false
    @State private var isBusy = false
    @State private var statusText: String? = nil
    @State private var statusIsError = false
    @State private var confirmKind: WatchConfirmAction?
    @State private var didLoad = false

    private enum WatchConfirmAction: Identifiable {
        case unlock
        case restore

        var id: Int {
            switch self {
            case .unlock: return 1
            case .restore: return 2
            }
        }
    }

    init() {}

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: currentStatusLine,
                    systemImage: "applewatch",
                    tint: .blue
                )
                if !fileExisted {
                    FXNoticeCard(
                        text: language.text("pfx.watch.file_missing_notice"),
                        systemImage: "doc.badge.plus",
                        tint: .orange
                    )
                }
                FXNoticeCard(
                    text: language.text("pfx.watch.reboot_notice"),
                    systemImage: "arrow.triangle.2.circlepath",
                    tint: .orange
                )
                if let statusText {
                    PFXNoticeBanner(text: statusText, isError: statusIsError, onDismiss: { self.statusText = nil })
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            Section {
                Stepper(value: $targetMaxVersion, in: 28...99) {
                    HStack {
                        Text(language.text("pfx.watch.max_version"))
                        Spacer()
                        Text("\(targetMaxVersion)")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                FXCapsuleToggle(
                    title: language.text("pfx.watch.legacy_toggle.title"),
                    subtitle: language.text("pfx.watch.legacy_toggle.sub"),
                    systemImage: "arrow.left.and.right",
                    isOn: allowLegacyWatches,
                    tint: .accentColor,
                    onChange: { newVal in allowLegacyWatches = newVal }
                )
                .padding(.vertical, 6)
            } header: {
                Text(language.text("pfx.watch.options_header"))
            }

            Section {
                Button {
                    confirmKind = .unlock
                } label: {
                    Label(language.text("pfx.watch.unlock_action"), systemImage: "lock.open.fill")
                        .font(.body.weight(.semibold))
                }
                .disabled(isBusy)

                Button {
                    confirmKind = .restore
                } label: {
                    Label(language.text("pfx.watch.restore_action"), systemImage: "arrow.uturn.backward")
                }
                .disabled(isBusy)
            } footer: {
                Text(language.text("pfx.watch.footer"))
            }

            Section {
                Text(language.text("pfx.watch.key_types_note"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("pfx.watch.title"))
        .overlay {
            if isBusy {
                ProgressView()
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            reloadFromDisk()
        }
        .alert(
            language.text(confirmKind == .unlock ? "pfx.watch.unlock_confirm_title" : "pfx.watch.restore_confirm_title"),
            isPresented: Binding(
                get: { confirmKind != nil },
                set: { if !$0 { confirmKind = nil } }
            )
        ) {
            Button(role: .cancel) {} label: { Text(language.text("common.cancel")) }
            Button(role: confirmKind == .restore ? .destructive : nil) {
                if confirmKind == .unlock { performUnlock() } else { performRestore() }
            } label: {
                Text(language.text("common.ok"))
            }
        } message: {
            Text(language.text(confirmKind == .unlock ? "pfx.watch.unlock_confirm_message" : "pfx.watch.restore_confirm_message"))
        }
    }

    private var currentStatusLine: String {
        let maxText = PFXRadioCore.currentWatchMaxVersion(in: diskDict).map { "\($0)" }
            ?? language.text("pfx.watch.system_default")
        let minText = PFXRadioCore.currentWatchMinVersion(in: diskDict).map { "\($0)" }
            ?? language.text("pfx.watch.system_default")
        return language.text("pfx.watch.current_max") + " " + maxText + "  ·  " + language.text("pfx.watch.current_min") + " " + minText
    }

    private func runAsync<T>(
        _ work: @escaping () throws -> T,
        onSuccess: @escaping (T) -> Void
    ) {
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try work() }
            DispatchQueue.main.async {
                isBusy = false
                switch outcome {
                case .success(let value): onSuccess(value)
                case .failure(let error):
                    statusIsError = true
                    statusText = language.errorText(error)
                }
            }
        }
    }

    private func applyDiskState(dict: [String: Any], existed: Bool, snap: Bool) {
        diskDict = dict
        fileExisted = existed
        hasSnapshot = snap
        if let currentMax = PFXRadioCore.currentWatchMaxVersion(in: dict), currentMax > PFXRadioCore.stockWatchMaxVersion {
            targetMaxVersion = min(99, max(28, currentMax))
        }
    }

    private func reloadFromDisk() {
        runAsync(
            {
                let dict = try PFXPreferenceStore.readDomainDictionary(.nanoRegistry)
                let existed = (try? PFXPreferenceStore.domainFileExists(.nanoRegistry)) ?? true
                return (dict, existed, PFXPreferenceStore.hasSnapshot(for: .nanoRegistry))
            },
            onSuccess: { tuple in
                applyDiskState(dict: tuple.0, existed: tuple.1, snap: tuple.2)
            }
        )
    }

    private func performUnlock() {
        confirmKind = nil
        let changes = PFXRadioCore.watchUnlockChanges(
            targetMaxVersion: targetMaxVersion,
            allowLegacyWatches: allowLegacyWatches
        )
        runAsync(
            {
                _ = try PFXPreferenceStore.applyChanges(
                    .nanoRegistry,
                    changes: changes,
                    snapshotOwnedKeys: PFXRadioCore.watchOwnedKeys
                )
                let dict = try PFXPreferenceStore.readDomainDictionary(.nanoRegistry)
                let existed = (try? PFXPreferenceStore.domainFileExists(.nanoRegistry)) ?? true
                return (dict, existed)
            },
            onSuccess: { tuple in
                applyDiskState(dict: tuple.0, existed: tuple.1, snap: true)
                statusIsError = false
                statusText = language.text("pfx.watch.unlock_done")
            }
        )
    }

    private func performRestore() {
        confirmKind = nil
        runAsync(
            {
                if PFXPreferenceStore.hasSnapshot(for: .nanoRegistry) {
                    _ = try PFXPreferenceStore.restoreOwned(domain: .nanoRegistry)
                } else {
                    _ = try PFXPreferenceStore.removeKeys(
                        domain: .nanoRegistry,
                        keys: PFXRadioCore.watchOwnedKeys,
                        snapshotOwnedKeys: PFXRadioCore.watchOwnedKeys
                    )
                }
                let dict = try PFXPreferenceStore.readDomainDictionary(.nanoRegistry)
                let existed = (try? PFXPreferenceStore.domainFileExists(.nanoRegistry)) ?? true
                return (dict, existed)
            },
            onSuccess: { tuple in
                applyDiskState(dict: tuple.0, existed: tuple.1, snap: false)
                statusIsError = false
                statusText = language.text("pfx.watch.restore_done")
            }
        )
    }
}
