import SwiftUI
import Darwin

private struct ASXSnifferDialog: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor
private final class ASXAdSnifferModel: ObservableObject {
    @Published var apps: [ASXTargetApp] = []
    @Published var selectedAppIDs: Set<String> = []
    @Published var candidates: [ASXSniffCandidate] = []
    @Published var selectedCandidateIDs: Set<String> = []
    @Published var isLoadingApps = false
    @Published var isScanning = false
    @Published var isBusy = false
    @Published var completedApps = 0
    @Published var totalApps = 0
    @Published var scannedDirectories = 0
    @Published var dialog: ASXSnifferDialog?

    private var cancelFlag: AdLockScanCancellationFlag?
    private var worker: Task<Void, Never>?

    func loadApps() {
        guard apps.isEmpty, !isLoadingApps else { return }
        isLoadingApps = true
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                AdSnifferService.thirdPartyApps()
            }.value
            self.apps = loaded
            self.selectedAppIDs = Set(loaded.map { $0.id })
            self.isLoadingApps = false
        }
    }

    func toggleApp(_ id: String) {
        if selectedAppIDs.contains(id) { selectedAppIDs.remove(id) }
        else { selectedAppIDs.insert(id) }
    }

    func toggleCandidate(_ id: String) {
        if selectedCandidateIDs.contains(id) { selectedCandidateIDs.remove(id) }
        else { selectedCandidateIDs.insert(id) }
    }

    func startScan() {
        guard !isScanning, !selectedAppIDs.isEmpty else { return }
        let chosen = apps.filter { selectedAppIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }

        let flag = AdLockScanCancellationFlag()
        cancelFlag = flag
        isScanning = true
        candidates = []
        selectedCandidateIDs = []
        completedApps = 0
        totalApps = chosen.count
        scannedDirectories = 0

        worker?.cancel()
        worker = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                AdSnifferService.sniff(apps: chosen, cancelFlag: flag) { completed, total, directories, partial in
                    Task { @MainActor in
                        guard let self, self.isScanning else { return }
                        self.completedApps = completed
                        self.totalApps = total
                        self.scannedDirectories = directories
                        self.candidates = partial
                        self.selectedCandidateIDs = self.selectedCandidateIDs.filter { id in
                            partial.contains(where: { $0.id == id })
                        }
                    }
                }
            }.value

            guard let self else { return }
            self.candidates = result.candidates
            self.selectedCandidateIDs = self.selectedCandidateIDs.filter { id in
                result.candidates.contains(where: { $0.id == id })
            }
            self.completedApps = result.scannedApps
            self.totalApps = chosen.count
            self.scannedDirectories = result.scannedDirectories
            self.isScanning = false

            if result.abortedDueToXPCInterruption {
                self.dialog = ASXSnifferDialog(
                    title: languageKeyString("asx.alert.interrupted_title"),
                    message: languageKeyString("sandbox.error.xpc_interrupted_4097")
                )
            }
        }
    }

    func stopScan() {
        cancelFlag?.cancel()
        worker?.cancel()
    }

    func addSelectedToAdLock() {
        let chosen = candidates.filter { selectedCandidateIDs.contains($0.id) }
        guard !chosen.isEmpty, !isBusy else { return }
        isBusy = true

        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> (Int, Int) in
                var added = 0
                var failed = 0
                for candidate in chosen {
                    var status = stat()
                    guard lstat(candidate.fullPath, &status) == 0 else {
                        failed += 1
                        continue
                    }
                    let mode = status.st_mode & S_IFMT
                    let isDirectory = mode == S_IFDIR
                    let isSymlink = mode == S_IFLNK
                    let owner = (try? FileManager.default.attributesOfItem(atPath: candidate.fullPath)[.ownerAccountName] as? String) ?? nil
                    let result = AdLockCustomWatchStore.shared.addValidatedRule(
                        rawPath: candidate.canonicalFullPath,
                        note: candidate.ruleName,
                        isDirectory: isDirectory,
                        ownerAccountName: owner,
                        isSymbolicLink: isSymlink
                    )
                    switch result {
                    case .success: added += 1
                    case .failure: failed += 1
                    }
                }
                return (added, failed)
            }.value

            isBusy = false
            dialog = ASXSnifferDialog(
                title: languageKeyString("asx.sniffer.add_rules"),
                message: languageKeyText(
                    "asx.sniffer.add_done",
                    Int64(outcome.0),
                    Int64(outcome.1)
                )
            )
        }
    }

    func cleanSelectedCandidates() {
        let chosen = candidates.filter { selectedCandidateIDs.contains($0.id) }
        guard !chosen.isEmpty, !isBusy else { return }
        isBusy = true

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                AdSnifferService.cleanCandidates(chosen)
            }.value

            if result.cleanedTargets > 0 {
                let chosenIDs = Set(chosen.map { $0.id })
                candidates.removeAll { chosenIDs.contains($0.id) }
            }
            selectedCandidateIDs = []
            isBusy = false

            if result.abortedDueToXPCInterruption {
                dialog = ASXSnifferDialog(
                    title: languageKeyString("asx.alert.interrupted_title"),
                    message: languageKeyString("sandbox.error.xpc_interrupted_4097")
                )
            } else {
                let bytesText = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
                dialog = ASXSnifferDialog(
                    title: languageKeyString("asx.sniffer.clean_selected"),
                    message: languageKeyText("asx.sniffer.clean_done", bytesText, Int64(result.deletedFiles))
                )
            }
        }
    }

}

private extension ASXSniffCandidate {
    var canonicalFullPath: String { AdLockPolicy.canonicalVarPath(fullPath) }
}

@inline(__always)
private func languageKeyString(_ key: String) -> String {
    languageKeyText(key)
}

@inline(__always)
private func languageKeyText(_ key: String, _ arguments: CVarArg...) -> String {
    // Resolve via the current preferred AppLanguage so alerts match page locale.
    let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? AppLanguage.english.rawValue
    let language = AppLanguage(rawValue: raw) ?? .english
    return arguments.isEmpty
        ? language.text(key)
        : String(format: language.text(key), locale: language.locale, arguments: arguments)
}

public struct ASXAdSnifferView: View {
    @Environment(\.appLanguage) private var language
    @StateObject private var model = ASXAdSnifferModel()
    @State private var searchText = ""
    @State private var showCleanConfirm = false

    public init() {}

    private var filteredApps: [ASXTargetApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.apps }
        return model.apps.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.bundleID.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectedCandidates: [ASXSniffCandidate] {
        model.candidates.filter { model.selectedCandidateIDs.contains($0.id) }
    }

    private var selectedCleanBytes: Int64 {
        selectedCandidates.reduce(Int64(0)) { $0 + $1.byteSize }
    }

    public var body: some View {
        List {
            scopeSection
            appSelectionSection

            if model.isScanning {
                scanningSection
            } else {
                Button {
                    model.startScan()
                } label: {
                    Label(
                        language.text("asx.sniffer.start"),
                        systemImage: "magnifyingglass.circle"
                    )
                    .font(.body.weight(.semibold))
                }
                .disabled(model.selectedAppIDs.isEmpty || model.isBusy)

                resultsSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("asx.entry.sniffer"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            prompt: language.text("asx.sniffer.search_placeholder")
        )
        .task { model.loadApps() }
        .alert(item: $model.dialog) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text(language.text("common.ok")))
            )
        }
        .alert(
            language.text("asx.sniffer.clean_confirm_title"),
            isPresented: $showCleanConfirm
        ) {
            Button(language.text("common.cancel"), role: .cancel) {}
            Button(language.text("common.delete"), role: .destructive) {
                model.cleanSelectedCandidates()
            }
        } message: {
            Text(language.text("asx.sniffer.clean_confirm_message"))
        }
    }

    @ViewBuilder
    private var scopeSection: some View {
        Section {
            FXRowLabel(
                title: language.text("asx.entry.sniffer"),
                subtitle: language.text("asx.sniffer.subtitle"),
                systemImage: "magnifyingglass"
            )
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var appSelectionSection: some View {
        Section {
            if model.isLoadingApps {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(language.text("asx.sniffer.loading_apps"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if filteredApps.isEmpty {
                Text(language.text("asx.sniffer.no_apps"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Button(language.text("asx.action.select_all")) {
                        model.selectedAppIDs = Set(model.apps.map { $0.id })
                    }
                    .font(.caption)
                    Spacer()
                    Button(language.text("asx.action.clear_selection")) {
                        model.selectedAppIDs = []
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)

                ForEach(filteredApps) { app in
                    Button {
                        model.toggleApp(app.id)
                    } label: {
                        HStack(spacing: 10) {
                            FXRowLabel(
                                title: app.name,
                                subtitle: app.bundleID,
                                systemImage: "app.fill"
                            )
                            Spacer(minLength: 6)
                            Image(
                                systemName: model.selectedAppIDs.contains(app.id)
                                    ? "checkmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(
                                model.selectedAppIDs.contains(app.id) ? Color.accentColor : Color.secondary
                            )
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("\(language.text("asx.sniffer.apps")) (\(model.selectedAppIDs.count)/\(model.apps.count))")
        }
    }

    @ViewBuilder
    private var scanningSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                ProgressView(
                    value: Double(model.completedApps),
                    total: Double(max(model.totalApps, 1))
                )
                Text(
                    language.text(
                        "asx.sniffer.progress",
                        Int64(model.completedApps),
                        Int64(model.totalApps),
                        Int64(model.scannedDirectories)
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Button(role: .cancel) {
                    model.stopScan()
                } label: {
                    Label(language.text("common.cancel"), systemImage: "stop.circle")
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        Section {
            if model.candidates.isEmpty {
                Text(language.text("asx.sniffer.empty"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Button(language.text("asx.action.select_all")) {
                        model.selectedCandidateIDs = Set(model.candidates.map { $0.id })
                    }
                    .font(.caption)
                    Spacer()
                    Button(language.text("asx.action.clear_selection")) {
                        model.selectedCandidateIDs = []
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)

                ForEach(model.candidates) { candidate in
                    Button {
                        model.toggleCandidate(candidate.id)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(
                                systemName: model.selectedCandidateIDs.contains(candidate.id)
                                    ? "checkmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(
                                model.selectedCandidateIDs.contains(candidate.id) ? Color.accentColor : Color.secondary
                            )
                            .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(candidate.ruleName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(
                                        ByteCountFormatter.string(
                                            fromByteCount: candidate.byteSize,
                                            countStyle: .file
                                        )
                                    )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                }
                                Text("\(candidate.appName) · \(candidate.relativePath)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                Text(language.text("asx.sniffer.file_count", Int64(candidate.fileCount)))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(language.text(candidate.riskKey))
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    model.addSelectedToAdLock()
                } label: {
                    Label(
                        language.text("asx.sniffer.add_rules"),
                        systemImage: "lock.shield"
                    )
                }
                .disabled(selectedCandidates.isEmpty || model.isBusy)

                Button(role: .destructive) {
                    showCleanConfirm = true
                } label: {
                    Label(
                        language.text("asx.sniffer.clean_selected"),
                        systemImage: "trash"
                    )
                }
                .disabled(selectedCandidates.isEmpty || model.isBusy)
            }

            if model.isBusy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("\(ByteCountFormatter.string(fromByteCount: selectedCleanBytes, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("\(language.text("asx.sniffer.results_title")) (\(model.candidates.count))")
        }
    }
}
