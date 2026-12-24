import SwiftUI

private func avxViewText(_ key: String, _ fallback: String) -> String {
    NSLocalizedString(key, value: fallback, comment: "")
}

private func avxViewFormat(_ key: String, _ fallback: String, _ args: CVarArg...) -> String {
    String(format: avxViewText(key, fallback), arguments: args)
}

@MainActor
final class AVXVaultViewModel: ObservableObject {
    @Published var snapshots: [AVXVaultSnapshot] = []
    @Published var apps: [AVXAppCandidate] = []
    @Published var selectedAppID = ""
    @Published var isWorking = false
    @Published var progress: Double = 0
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var residualBundleIDs: [String] = []
    @Published var selectedResidualID = ""
    @Published var pendingWALBundleID: String?
    @Published var showWALAlert = false

    func refresh() async {
        guard !isWorking else { return }
        let loadedSnapshots = AVXVaultService.listSnapshots()
        let loadedApps = await Task.detached(priority: .userInitiated) {
            AVXVaultService.installedAppCandidates()
        }.value
        applyLists(snapshots: loadedSnapshots, apps: loadedApps)
        await refreshResiduals()
    }

    func createSnapshot(bundleID: String, allowActiveWAL: Bool) {
        guard !isWorking, !bundleID.isEmpty else { return }
        isWorking = true
        progress = 0
        statusMessage = nil
        errorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await AVXVaultService.createSnapshot(
                    bundleID: bundleID,
                    allowActiveWAL: allowActiveWAL,
                    progress: { [weak self] value in
                        Task { @MainActor [weak self] in self?.progress = value }
                    }
                )
                self.isWorking = false
                self.progress = 1
                self.pendingWALBundleID = nil
                self.statusMessage = avxViewFormat(
                    "avx.status.snapshotCreated",
                    "Created snapshot of %1$@ (%2$lld items).",
                    result.manifest.displayTitle,
                    Int64(result.manifest.expectedItemCount)
                )
                await self.refreshAfterWork()
            } catch AVXVaultError.activeWAL {
                self.isWorking = false
                self.pendingWALBundleID = bundleID
                self.showWALAlert = true
            } catch {
                self.isWorking = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func restore(_ snapshot: AVXVaultSnapshot) {
        guard !isWorking else { return }
        isWorking = true
        progress = 0
        statusMessage = nil
        errorMessage = nil
        let bundleID = snapshot.manifest.sourceBundleID
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await AVXVaultService.restoreSnapshot(
                    snapshot,
                    targetBundleID: bundleID,
                    progress: { [weak self] value in
                        Task { @MainActor [weak self] in self?.progress = value }
                    }
                )
                self.isWorking = false
                self.progress = 1
                self.statusMessage = avxViewFormat(
                    "avx.status.restoreDone",
                    "Restored %1$lld items into %2$@'s current container. The vault was kept so you can verify first and release it manually.",
                    Int64(result.itemCount),
                    result.targetBundleID
                )
                await self.refreshAfterWork()
            } catch {
                self.isWorking = false
                self.errorMessage = error.localizedDescription
                await self.refreshResiduals()
            }
        }
    }

    func release(_ snapshot: AVXVaultSnapshot) {
        guard !isWorking else { return }
        do {
            try AVXVaultService.deleteSnapshot(id: snapshot.id)
            statusMessage = avxViewText("avx.status.released", "Released the local staging vault space.")
            snapshots = AVXVaultService.listSnapshots()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func recoverResidual(bundleID: String) {
        guard !isWorking, !bundleID.isEmpty else { return }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await AVXVaultService.recoverResidualBackup(bundleID: bundleID)
                self.isWorking = false
                self.statusMessage = avxViewFormat(
                    "avx.status.residualRecovered",
                    "Recovered the pre-restore data for %1$@ from the interrupted scene.",
                    bundleID
                )
                await self.refreshAfterWork()
            } catch {
                self.isWorking = false
                self.errorMessage = error.localizedDescription
                await self.refreshResiduals()
            }
        }
    }

    private func refreshAfterWork() async {
        let loadedSnapshots = AVXVaultService.listSnapshots()
        applyLists(snapshots: loadedSnapshots, apps: apps)
        await refreshResiduals()
    }

    private func applyLists(snapshots: [AVXVaultSnapshot], apps: [AVXAppCandidate]) {
        self.snapshots = snapshots
        self.apps = apps
        if !apps.contains(where: { $0.bundleID == selectedAppID }) {
            selectedAppID = apps.first?.bundleID ?? ""
        }
    }

    private func refreshResiduals() async {
        let candidates = Array(Set(apps.map(\.bundleID) + snapshots.map(\.manifest.sourceBundleID))).sorted()
        let residuals = await Task.detached(priority: .userInitiated) {
            candidates.filter { AVXVaultService.hasResidualBackup(bundleID: $0) }
        }.value
        residualBundleIDs = residuals
        if !residuals.contains(selectedResidualID) {
            selectedResidualID = residuals.first ?? ""
        }
    }
}

public struct AVXAPFSVaultView: View {
    @StateObject private var model = AVXVaultViewModel()
    @State private var restoreCandidate: AVXVaultSnapshot?
    @State private var releaseCandidate: AVXVaultSnapshot?
    @State private var showResidualConfirm = false

    public init() {}

    public var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: avxViewText(
                        "avx.guide.body",
                        "APFS clonefile uses copy-on-write blocks, so local snapshots are near-instant and initially share disk blocks instead of duplicating data. Snapshots stay in this app's Documents/APFSStagingVault and are excluded from backups."
                    ),
                    systemImage: "bolt.circle",
                    tint: .blue
                )
                FXNoticeCard(
                    text: avxViewText(
                        "avx.guide.complement",
                        "Restore always resolves the app's current live container path, so it still works after reinstalling an app changes its container UUID. Unlike .3106save compressed export packages (for cross-device/archive export), this vault is a fast on-device staging and rollback space."
                    ),
                    systemImage: "arrow.triangle.2.circlepath",
                    tint: .accentColor
                )
            }

            if !model.residualBundleIDs.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(
                            avxViewText("avx.residual.title", "Interrupted restore detected"),
                            systemImage: "exclamationmark.octagon.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(.red)
                        Text(String(format:
                            avxViewText("avx.residual.detail", "A .3106_pre_restore_bak folder exists inside %1$@. New restores are blocked until the scene is handled. Close the app completely, then recover the original pre-restore data back into place."),
                            model.selectedResidualID
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if model.residualBundleIDs.count > 1 {
                            Picker(avxViewText("avx.residual.app", "App"), selection: $model.selectedResidualID) {
                                ForEach(model.residualBundleIDs, id: \.self) { Text($0).tag($0) }
                            }
                        }
                        Button(role: .destructive) {
                            showResidualConfirm = true
                        } label: {
                            Label(avxViewText("avx.residual.recover", "Recover interrupted restore scene"), systemImage: "arrow.uturn.backward.circle")
                        }
                        .disabled(model.isWorking || model.selectedResidualID.isEmpty)
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.55), lineWidth: 1.5))
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }
            }

            Section {
                Picker(selection: $model.selectedAppID) {
                    ForEach(model.apps) { app in
                        Text(app.name).tag(app.bundleID)
                    }
                } label: {
                    FXRowLabel(
                        title: avxViewText("avx.create.pickApp", "App to stage"),
                        subtitle: model.selectedAppID.isEmpty ? avxViewText("avx.common.none", "None selected") : model.selectedAppID,
                        systemImage: "app.dashed"
                    )
                }
                .disabled(model.apps.isEmpty || model.isWorking)

                Button {
                    model.createSnapshot(bundleID: model.selectedAppID, allowActiveWAL: false)
                } label: {
                    HStack {
                        Label(avxViewText("avx.create.button", "Create APFS staging snapshot"), systemImage: "camera.aperture")
                        Spacer()
                        Text(avxViewText("avx.create.scope", "Documents + App Support + Preferences"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(model.isWorking || model.selectedAppID.isEmpty)

                Button {
                    Task { await model.refresh() }
                } label: {
                    Label(avxViewText("avx.common.refresh", "Refresh apps and snapshots"), systemImage: "arrow.clockwise")
                }
                .disabled(model.isWorking)
            } header: {
                Text(avxViewText("avx.create.header", "Create local CoW snapshot"))
            } footer: {
                Text(avxViewText(
                    "avx.create.footer",
                    "Fixed scope: Documents, Library/Application Support, Library/Preferences. Keychain and 3106 itself are never touched. Symlinks are never followed. If SQLite WAL files were modified in the last 5 seconds, you can choose to quit the app first."
                ))
            }

            if model.isWorking {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: model.progress, total: 1.0)
                        Text(avxViewText("avx.working", "Working in background… Keep 3106 open."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let status = model.statusMessage {
                Section { FXNoticeCard(text: status, systemImage: "checkmark.circle", tint: .green) }
            }
            if let error = model.errorMessage {
                Section { FXNoticeCard(text: error, systemImage: "exclamationmark.triangle", tint: .red) }
            }

            Section {
                if model.snapshots.isEmpty {
                    Text(avxViewText("avx.empty", "No local APFS staging snapshots yet."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.snapshots) { snapshot in
                        VStack(alignment: .leading, spacing: 8) {
                            FXRowLabel(
                                title: snapshot.manifest.displayTitle,
                                subtitle: subtitle(for: snapshot),
                                systemImage: "square.stack.3d.up",
                                tint: .blue
                            )
                            HStack {
                                Button {
                                    restoreCandidate = snapshot
                                } label: {
                                    Label(avxViewText("avx.restore.button", "Restore"), systemImage: "clock.arrow.circlepath")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isWorking)
                                Spacer()
                                Button(role: .destructive) {
                                    releaseCandidate = snapshot
                                } label: {
                                    Label(avxViewText("avx.release.button", "Release vault space"), systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.isWorking)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                Text(avxViewText("avx.snapshots.header", "Snapshots on this device"))
            } footer: {
                Text(avxViewText("avx.snapshots.footer", "Restoring never deletes a vault automatically. Verify the app first, then tap Release vault space."))
            }
        }
        .navigationTitle(avxViewText("avx.title", "APFS Staging Vault"))
        .task {
            await model.refresh()
        }
        .alert(
            avxViewText("avx.wal.alertTitle", "Database still being written"),
            isPresented: $model.showWALAlert
        ) {
            Button(avxViewText("avx.common.cancel", "Cancel"), role: .cancel) {
                model.pendingWALBundleID = nil
            }
            Button(avxViewText("avx.wal.continue", "Snapshot anyway (WAL warning)"), role: .destructive) {
                let id = model.pendingWALBundleID ?? model.selectedAppID
                model.createSnapshot(bundleID: id, allowActiveWAL: true)
            }
        } message: {
            Text(avxViewText("avx.wal.alertBody", "A SQLite -wal file changed within the last 5 seconds, so recent commits may not be checkpointed. Fully quit the app and retry for the safest snapshot. You may override this for backup only; restore always requires closing the app."))
        }
        .alert(
            avxViewText("avx.restore.confirmTitle", "Restore snapshot into current container?"),
            isPresented: Binding(
                get: { restoreCandidate != nil },
                set: { if !$0 { restoreCandidate = nil } }
            )
        ) {
            Button(avxViewText("avx.common.cancel", "Cancel"), role: .cancel) { restoreCandidate = nil }
            Button(avxViewText("avx.restore.confirmAction", "Restore and verify")) {
                if let snapshot = restoreCandidate { model.restore(snapshot) }
                restoreCandidate = nil
            }
        } message: {
            Text(avxViewText("avx.restore.confirmBody", "The app must be completely quit. Current target folders are moved into .3106_pre_restore_bak first and rolled back automatically if anything fails."))
        }
        .alert(
            avxViewText("avx.release.confirmTitle", "Release this staging snapshot?"),
            isPresented: Binding(
                get: { releaseCandidate != nil },
                set: { if !$0 { releaseCandidate = nil } }
            )
        ) {
            Button(avxViewText("avx.common.cancel", "Cancel"), role: .cancel) { releaseCandidate = nil }
            Button(avxViewText("avx.release.confirmAction", "Delete snapshot"), role: .destructive) {
                if let snapshot = releaseCandidate { model.release(snapshot) }
                releaseCandidate = nil
            }
        } message: {
            Text(avxViewText("avx.release.confirmBody", "Only this snapshot folder under Documents/APFSStagingVault is removed. App container data is untouched."))
        }
        .alert(
            avxViewText("avx.residual.confirmTitle", "Recover data from interrupted restore?"),
            isPresented: $showResidualConfirm
        ) {
            Button(avxViewText("avx.common.cancel", "Cancel"), role: .cancel) {}
            Button(avxViewText("avx.residual.recover", "Recover interrupted restore scene")) {
                model.recoverResidual(bundleID: model.selectedResidualID)
            }
        } message: {
            Text(avxViewText("avx.residual.confirmBody", "Directories saved in .3106_pre_restore_bak will be moved back to the app's current container. Half-written restored copies are cleared only after originals are back."))
        }
    }

    private func subtitle(for snapshot: AVXVaultSnapshot) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let date = formatter.string(from: snapshot.manifest.createdAt)
        let size = ByteCountFormatter.string(fromByteCount: snapshot.manifest.logicalByteSize, countStyle: .file)
        return String(format:
            "%1$@ · %2$d items · %3$@ · %4$@",
            date,
            snapshot.manifest.verifiedItemCount,
            size,
            snapshot.manifest.sourceBundleID
        )
    }
}
