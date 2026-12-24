import SwiftUI
import Darwin

enum PFXDeviceInfo {
    static var osMajor: Int {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    static var iPhoneMajor: Int? {
        var sys = utsname()
        uname(&sys)
        let machine = withUnsafePointer(to: &sys.machine) { pointer -> String in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return PFXPreferenceCore.iPhoneMajor(fromMachineString: machine)
    }
}

struct PFXNoticeBanner: View {
    let text: String
    var isError: Bool = false
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isError ? Color.orange : Color.green)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("common.close"))
            }
        }
        .padding(12)
        .background(
            (isError ? Color.orange : Color.green).opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }
}

/// Shared List-based switch catalog with staged draft, batch Apply / Discard
/// and owned-key snapshot Restore. Never kills SpringBoard or any app process.
struct PFXSpecSwitchesList: View {
    @Environment(\.appLanguage) private var language

    let domain: PFXPreferenceDomain
    let specs: [PFXPreferenceSpec]
    let groups: [String]
    let groupTitleKeys: [String: String]
    let ownedKeys: Set<String>
    let effectNoticeKey: String
    let riskNoticeKey: String
    let restoreSuccessKey: String
    let livePreview: (([String: Bool], [String: Double]) -> AnyView)?

    @State private var baseline: [String: Any] = [:]
    @State private var toggleDraft: [String: Bool] = [:]
    @State private var doubleDraft: [String: Double] = [:]
    @State private var fileExisted = true
    @State private var hasSnapshot = false
    @State private var isBusy = false
    @State private var statusText: String? = nil
    @State private var statusIsError = false
    @State private var showRestoreConfirm = false
    @State private var didLoad = false

    init(
        domain: PFXPreferenceDomain,
        specs: [PFXPreferenceSpec],
        groups: [String],
        groupTitleKeys: [String: String],
        ownedKeys: Set<String>,
        effectNoticeKey: String,
        riskNoticeKey: String,
        restoreSuccessKey: String = "pfx.restore_done_respring",
        livePreview: (([String: Bool], [String: Double]) -> AnyView)? = nil
    ) {
        self.domain = domain
        self.specs = specs
        self.groups = groups
        self.groupTitleKeys = groupTitleKeys
        self.ownedKeys = ownedKeys
        self.effectNoticeKey = effectNoticeKey
        self.riskNoticeKey = riskNoticeKey
        self.restoreSuccessKey = restoreSuccessKey
        self.livePreview = livePreview
    }

    private var pending: [String: Any?] {
        PFXPreferenceCore.buildPendingChanges(
            specs: specs,
            toggleDraft: toggleDraft,
            doubleDraft: doubleDraft,
            baseline: baseline
        )
    }

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: language.text(effectNoticeKey),
                    systemImage: "bolt.circle.fill",
                    tint: .blue
                )
                FXNoticeCard(
                    text: language.text(riskNoticeKey),
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .orange
                )
                if !fileExisted {
                    FXNoticeCard(
                        text: language.text("pfx.file_missing_notice"),
                        systemImage: "doc.badge.plus",
                        tint: .orange
                    )
                }
                if let statusText {
                    PFXNoticeBanner(
                        text: statusText,
                        isError: statusIsError,
                        onDismiss: { self.statusText = nil }
                    )
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            if let livePreview {
                Section {
                    livePreview(toggleDraft, doubleDraft)
                }
            }

            ForEach(groups, id: \.self) { group in
                let groupSpecs = specs.filter { $0.group == group }
                if !groupSpecs.isEmpty {
                    Section {
                        ForEach(groupSpecs) { spec in
                            row(for: spec)
                        }
                    } header: {
                        Text(language.text(groupTitleKeys[group] ?? ""))
                    }
                }
            }

            Section {
                Button {
                    showRestoreConfirm = true
                } label: {
                    HStack {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                        Text(language.text("pfx.restore_page_snapshot"))
                        Spacer()
                        if hasSnapshot {
                            Text(language.text("pfx.snapshot_ready"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(isBusy || !hasSnapshot)
            } footer: {
                Text(language.text("pfx.restore_footer"))
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            if pending.count > 0 {
                FXPendingApplyBar(
                    pendingCount: pending.count,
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
            if !didLoad {
                didLoad = true
                loadState()
            }
        }
        .alert(language.text("pfx.restore_confirm_title"), isPresented: $showRestoreConfirm) {
            Button(role: .cancel) {} label: { Text(language.text("common.cancel")) }
            Button(role: .destructive) { performRestore() } label: { Text(language.text("pfx.restore_action")) }
        } message: {
            Text(language.text("pfx.restore_confirm_message"))
        }
    }

    @ViewBuilder
    private func row(for spec: PFXPreferenceSpec) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FXCapsuleToggle(
                title: language.text(spec.titleKey),
                subtitle: language.text(spec.subtitleKey),
                systemImage: spec.systemImage,
                isOn: toggleDraft[spec.key] ?? spec.isToggleOn(in: baseline),
                tint: .accentColor,
                onChange: { newValue in
                    toggleDraft[spec.key] = newValue
                }
            )
            if spec.usesCustomDouble {
                let currentVal = doubleDraft[spec.key] ?? (spec.activeValue as? Double ?? 0.1)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(language.text("pfx.lg.opacity_value"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.2f", currentVal))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { currentVal },
                            set: { newVal in
                                doubleDraft[spec.key] = newVal
                                if newVal > 0 { toggleDraft[spec.key] = true }
                            }
                        ),
                        in: 0...1,
                        step: PFXLiquidGlassCore.sliderStep(for: spec.key)
                    )
                    .disabled(!(toggleDraft[spec.key] ?? spec.isToggleOn(in: baseline)))
                    .opacity((toggleDraft[spec.key] ?? spec.isToggleOn(in: baseline)) ? 1.0 : 0.45)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func applyResultToUI(
        diskDict: [String: Any],
        existed: Bool,
        hasBackup: Bool
    ) {
        baseline = diskDict
        toggleDraft = PFXPreferenceCore.buildToggleDraft(specs: specs, from: diskDict)
        doubleDraft = PFXPreferenceCore.buildDoubleDraft(specs: specs, from: diskDict)
        fileExisted = existed
        hasSnapshot = hasBackup
    }

    private func loadState() {
        let targetDomain = domain
        runAsync(
            {
                let existed = (try? PFXPreferenceStore.domainFileExists(targetDomain)) ?? true
                let dict = try PFXPreferenceStore.readDomainDictionary(targetDomain)
                let snap = PFXPreferenceStore.hasSnapshot(for: targetDomain)
                return (dict, existed, snap)
            },
            onSuccess: { tuple in
                applyResultToUI(diskDict: tuple.0, existed: tuple.1, hasBackup: tuple.2)
            },
            onFailure: { error in
                statusIsError = true
                statusText = language.errorText(error)
            }
        )
    }

    private func runAsync<T>(
        _ work: @escaping () throws -> T,
        onSuccess: @escaping (T) -> Void,
        onFailure: @escaping (Error) -> Void
    ) {
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try work() }
            DispatchQueue.main.async {
                isBusy = false
                switch outcome {
                case .success(let value): onSuccess(value)
                case .failure(let error): onFailure(error)
                }
            }
        }
    }

    private func applyDraft() {
        let patch = pending
        guard !patch.isEmpty else { return }
        let targetDomain = domain
        let targetOwned = ownedKeys
        runAsync(
            {
                _ = try PFXPreferenceStore.applyChanges(targetDomain, changes: patch, snapshotOwnedKeys: targetOwned)
                let dict = try PFXPreferenceStore.readDomainDictionary(targetDomain)
                let existed = (try? PFXPreferenceStore.domainFileExists(targetDomain)) ?? true
                let snap = PFXPreferenceStore.hasSnapshot(for: targetDomain)
                return (dict, existed, snap)
            },
            onSuccess: { tuple in
                applyResultToUI(diskDict: tuple.0, existed: tuple.1, hasBackup: tuple.2)
                statusIsError = false
                statusText = language.text("pfx.apply_success")
            },
            onFailure: { error in
                statusIsError = true
                statusText = language.errorText(error)
            }
        )
    }

    private func discardDraft() {
        toggleDraft = PFXPreferenceCore.buildToggleDraft(specs: specs, from: baseline)
        doubleDraft = PFXPreferenceCore.buildDoubleDraft(specs: specs, from: baseline)
        statusText = nil
    }

    private func performRestore() {
        let targetDomain = domain
        runAsync(
            {
                _ = try PFXPreferenceStore.restoreOwned(domain: targetDomain)
                let dict = try PFXPreferenceStore.readDomainDictionary(targetDomain)
                let existed = (try? PFXPreferenceStore.domainFileExists(targetDomain)) ?? true
                return (dict, existed)
            },
            onSuccess: { tuple in
                applyResultToUI(diskDict: tuple.0, existed: tuple.1, hasBackup: false)
                statusIsError = false
                statusText = language.text(restoreSuccessKey)
            },
            onFailure: { error in
                statusIsError = true
                statusText = language.errorText(error)
            }
        )
    }
}
