import SwiftUI

private struct ASXSlimDialog: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor
private final class ASXDeepSlimModel: ObservableObject {
    @Published var items: [ASXDeepSlimItem] = []
    @Published var selectedIDs: Set<String> = []
    @Published var isScanning = false
    @Published var isCleaning = false
    @Published var completedApps = 0
    @Published var totalApps = 0
    @Published var skippedRunningApps = 0
    @Published var hasScanned = false
    @Published var dialog: ASXSlimDialog?

    private var cancelFlag: AdLockScanCancellationFlag?
    private var worker: Task<Void, Never>?

    private static func currentLanguage() -> AppLanguage {
        let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? AppLanguage.english.rawValue
        return AppLanguage(rawValue: raw) ?? .english
    }

    var selectedBytes: Int64 {
        items.filter { selectedIDs.contains($0.id) }.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    func toggle(_ id: String) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) }
        else { selectedIDs.insert(id) }
    }

    func selectPureLogs() {
        selectedIDs = Set(items.filter { $0.isPureLogTarget }.map { $0.id })
    }

    func selectAll() {
        selectedIDs = Set(items.map { $0.id })
    }

    func clearSelection() {
        selectedIDs = []
    }

    func startScan() {
        guard !isScanning, !isCleaning else { return }
        let flag = AdLockScanCancellationFlag()
        cancelFlag = flag
        isScanning = true
        hasScanned = true
        completedApps = 0
        skippedRunningApps = 0

        worker?.cancel()
        worker = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                let apps = DeepSlimService.thirdPartyApps()
                let total = apps.count
                let scanResult = DeepSlimService.scan(apps: apps, cancelFlag: flag) { completed, _, _ in
                    Task { @MainActor in
                        self?.completedApps = completed
                        self?.totalApps = total
                    }
                }
                return (scanResult, total)
            }.value

            guard let self else { return }
            let scanResult = result.0
            self.items = scanResult.items
            // Default selection: pure `.log` targets only (all others opt-in).
            self.selectedIDs = Set(scanResult.items.filter { $0.isPureLogTarget }.map { $0.id })
            self.completedApps = scanResult.scannedApps
            self.totalApps = max(result.1, scanResult.scannedApps)
            self.skippedRunningApps = scanResult.skippedRunningApps
            self.isScanning = false

            if scanResult.abortedDueToXPCInterruption {
                let lang = Self.currentLanguage()
                self.dialog = ASXSlimDialog(
                    title: lang.text("asx.alert.interrupted_title"),
                    message: lang.text("sandbox.error.xpc_interrupted_4097")
                )
            }
        }
    }

    func stopScan() {
        cancelFlag?.cancel()
        worker?.cancel()
    }

    func cleanSelected() {
        let chosen = items.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty, !isCleaning, !isScanning else { return }
        isCleaning = true

        worker = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                DeepSlimService.clean(items: chosen)
            }.value

            guard let self else { return }
            // Drop processed items locally; manual rescan refreshes any partial leftovers.
            if result.cleanedItems > 0 || result.deletedFiles > 0 {
                let cleanedIDs = Set(chosen.map { $0.id })
                self.items.removeAll { cleanedIDs.contains($0.id) }
            }
            self.selectedIDs = []
            self.isCleaning = false

            let lang = Self.currentLanguage()
            if result.abortedDueToXPCInterruption {
                self.dialog = ASXSlimDialog(
                    title: lang.text("asx.alert.interrupted_title"),
                    message: lang.text("sandbox.error.xpc_interrupted_4097")
                )
            } else {
                let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
                let base = lang.text("asx.slim.clean_done", freed, Int64(result.deletedFiles))
                let extra = result.skippedRunningItems > 0
                    ? "\n" + lang.text("asx.slim.skipped_running_clean", Int64(result.skippedRunningItems))
                    : ""
                self.dialog = ASXSlimDialog(
                    title: lang.text("asx.slim.clean_selected"),
                    message: base + extra
                )
            }
        }
    }
}

public struct ASXDeepSlimmingView: View {
    @Environment(\.appLanguage) private var language
    @StateObject private var model = ASXDeepSlimModel()
    @State private var showCleanConfirm = false

    public init() {}

    public var body: some View {
        List {
            scopeSection
            actionSection

            if model.isScanning || model.isCleaning {
                progressSection
            } else {
                summarySection
                resultsSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("asx.entry.slimming"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: $model.dialog) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text(language.text("common.ok")))
            )
        }
        .alert(
            language.text("asx.slim.clean_confirm_title"),
            isPresented: $showCleanConfirm
        ) {
            Button(language.text("common.cancel"), role: .cancel) {}
            Button(language.text("common.delete"), role: .destructive) {
                model.cleanSelected()
            }
        } message: {
            Text(language.text("asx.slim.clean_confirm_message"))
        }
    }

    @ViewBuilder
    private var scopeSection: some View {
        Section {
            FXRowLabel(
                title: language.text("asx.entry.slimming"),
                subtitle: language.text("asx.slim.scope_notice"),
                systemImage: "internaldrive"
            )
            .padding(.vertical, 2)
            Text(language.text("asx.slim.default_log_hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        Section {
            if !model.isScanning {
                Button {
                    model.startScan()
                } label: {
                    Label(
                        model.hasScanned ? language.text("asx.slim.rescan") : language.text("asx.slim.start"),
                        systemImage: "arrow.down.circle"
                    )
                }
                .disabled(model.isCleaning)
            }

            if model.hasScanned && !model.items.isEmpty {
                HStack {
                    Button(language.text("asx.slim.select_safe_logs")) {
                        model.selectPureLogs()
                    }
                    .font(.caption)
                    Spacer()
                    Button(language.text("asx.action.select_all")) {
                        model.selectAll()
                    }
                    .font(.caption)
                    Spacer()
                    Button(language.text("asx.action.clear_selection")) {
                        model.clearSelection()
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(
                        language.text(
                            "asx.slim.progress",
                            Int64(model.completedApps),
                            Int64(max(model.totalApps, model.completedApps))
                        )
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if model.isScanning {
                    Button(role: .cancel) {
                        model.stopScan()
                    } label: {
                        Label(language.text("common.cancel"), systemImage: "stop.circle")
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var summarySection: some View {
        Section {
            HStack {
                Text(language.text("asx.slim.estimated_release"))
                Spacer()
                Text(
                    ByteCountFormatter.string(
                        fromByteCount: model.selectedBytes,
                        countStyle: .file
                    )
                )
                .font(.body.weight(.semibold))
                .foregroundStyle(.green)
            }
            if model.skippedRunningApps > 0 {
                Text(language.text("asx.slim.running_skip", Int64(model.skippedRunningApps)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        Section {
            if model.items.isEmpty {
                if model.hasScanned {
                    Text(language.text("asx.slim.empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(model.items) { item in
                    Button {
                        model.toggle(item.id)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(
                                systemName: model.selectedIDs.contains(item.id)
                                    ? "checkmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(
                                model.selectedIDs.contains(item.id) ? Color.accentColor : Color.secondary
                            )
                            .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(language.text(item.category.localizationKey))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if item.isPureLogTarget {
                                        Text(".log")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                    Spacer()
                                    Text(
                                        ByteCountFormatter.string(
                                            fromByteCount: item.sizeBytes,
                                            countStyle: .file
                                        )
                                    )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                }
                                Text("\(item.appName) · \(item.relativeDirectory)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                Text("\(language.text("asx.sniffer.file_count", Int64(item.fileCount))) · \(language.text("asx.slim.note.regenerable"))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                Button(role: .destructive) {
                    showCleanConfirm = true
                } label: {
                    Label(language.text("asx.slim.clean_selected"), systemImage: "sparkles")
                }
                .disabled(model.selectedIDs.isEmpty || model.isCleaning)
            }
        } header: {
            if model.hasScanned {
                Text("\(language.text("asx.slim.items_title")) (\(model.items.count))")
            }
        }
    }
}
