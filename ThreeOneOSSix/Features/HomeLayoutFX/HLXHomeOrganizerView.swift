// Home Screen organizer and layout snapshot manager entry view (package G5 / HLX).

import SwiftUI

@MainActor
final class HLXHomeOrganizerModel: ObservableObject {
    @Published private(set) var overview: HLXLayoutOverview?
    @Published private(set) var userSnapshots: [HLXLayoutSnapshotMeta] = []
    @Published private(set) var autoSnapshots: [HLXLayoutSnapshotMeta] = []
    @Published private(set) var isWorking = false
    @Published var errorMessage: String?
    @Published var noticeMessage: String?

    private let store: HLXStore

    init(store: HLXStore = .shared) {
        self.store = store
    }

    private func resolve(_ raw: String, language: AppLanguage) -> String {
        language.hasText(raw) ? language.text(raw) : raw
    }

    private func refreshSnapshotData() async {
        let store = self.store
        let loaded = await Task.detached(priority: .utility) { () -> (HLXLayoutOverview?, [HLXLayoutSnapshotMeta], [HLXLayoutSnapshotMeta]) in
            let overview = try? store.loadOverview()
            let lists = store.loadSnapshots()
            return (overview, lists.user, lists.auto)
        }.value
        if let loadedOverview = loaded.0 {
            overview = loadedOverview
        }
        userSnapshots = loaded.1
        autoSnapshots = loaded.2
    }

    func loadInitial() async {
        await refreshSnapshotData()
    }

    private func runWork(
        successMessage: String,
        language: AppLanguage,
        operation: @escaping @Sendable (HLXStore) throws -> Int
    ) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        noticeMessage = nil
        let store = self.store
        let errorRaw: String? = await Task.detached(priority: .userInitiated) {
            do {
                _ = try operation(store)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value

        if let errorRaw {
            errorMessage = resolve(errorRaw, language: language)
        } else {
            noticeMessage = language.text(successMessage)
        }
        await refreshSnapshotData()
        isWorking = false
    }

    func applyTransform(_ kind: HLXTransformKind, language: AppLanguage) async {
        await runWork(successMessage: "hlx.success.transform", language: language) { store in
            try store.applyTransform(kind)
            return 0
        }
    }

    func saveSnapshot(name: String, language: AppLanguage) async {
        await runWork(successMessage: "hlx.success.save", language: language) { store in
            _ = try store.saveCurrentSnapshot(named: name)
            return 0
        }
    }

    func deleteSnapshot(id: UUID, language: AppLanguage) async {
        await runWork(successMessage: "hlx.success.delete", language: language) { store in
            try store.deleteUserSnapshot(id: id)
            return 0
        }
    }

    func previewUninstalledRemoval(id: UUID, removeUninstalled: Bool) async -> Int {
        let store = self.store
        return (try? await Task.detached(priority: .userInitiated) {
            try store.previewUninstalledRemovalCount(id: id, removeUninstalled: removeUninstalled)
        }.value) ?? 0
    }

    func restoreSnapshot(id: UUID, removeUninstalled: Bool, language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        noticeMessage = nil
        let store = self.store
        let outcome = await Task.detached(priority: .userInitiated) { () -> (Int, String?) in
            do {
                let removed = try store.restoreSnapshot(id: id, removeUninstalled: removeUninstalled)
                return (removed, nil)
            } catch {
                return (0, error.localizedDescription)
            }
        }.value

        if let errorRaw = outcome.1 {
            errorMessage = resolve(errorRaw, language: language)
        } else if removeUninstalled && outcome.0 > 0 {
            noticeMessage = language.text("hlx.success.restore.removed", String(outcome.0))
        } else {
            noticeMessage = language.text("hlx.success.restore")
        }
        await refreshSnapshotData()
        isWorking = false
    }

    func restoreFactoryOriginal(language: AppLanguage) async {
        await runWork(successMessage: "hlx.success.factory", language: language) { store in
            try store.restoreFactoryOriginal()
            return 0
        }
    }
}

public struct HLXHomeOrganizerView: View {
    @Environment(\.appLanguage) private var language

    @StateObject private var model = HLXHomeOrganizerModel()

    @State private var snapshotName = ""
    @State private var removeUninstalled = true
    @State private var activeAlert: ActiveAlert?

    private enum ActiveAlert: Identifiable {
        case transform(HLXTransformKind)
        case restore(HLXLayoutSnapshotMeta, Int)
        case delete(HLXLayoutSnapshotMeta)
        case factory

        var id: String {
            switch self {
            case .transform(let kind): return "transform-" + kind.rawValue
            case .restore(let meta, _): return "restore-" + meta.id.uuidString
            case .delete(let meta): return "delete-" + meta.id.uuidString
            case .factory: return "factory"
            }
        }
    }

    public init() {}

    public var body: some View {
        Form {
            overviewSection
            toolsSection

            if let errorMessage = model.errorMessage {
                Section {
                    FXNoticeCard(text: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .red)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)
                }
            }
            if let noticeMessage = model.noticeMessage {
                Section {
                    FXNoticeCard(text: noticeMessage, systemImage: "checkmark.circle.fill", tint: .green)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)
                }
            }

            namedSnapshotSection
            restoreOptionsSection
            autoSnapshotSection
            factorySection
            respringSection
        }
        .navigationTitle(language.text("hlx.title"))
        .navigationBarTitleDisplayMode(.large)
        .disabled(model.isWorking)
        .overlay {
            if model.isWorking {
                ProgressView()
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .task {
            await model.loadInitial()
        }
        .alert(item: $activeAlert) { target in
            makeAlert(target)
        }
    }

    // MARK: - Sections

    private var overviewSection: some View {
        Section {
            HStack(spacing: 12) {
                metricCell(value: model.overview?.pages ?? 0, label: language.text("hlx.overview.pages"))
                metricCell(value: model.overview?.appCount ?? 0, label: language.text("hlx.overview.apps"))
                metricCell(value: model.overview?.folderCount ?? 0, label: language.text("hlx.overview.folders"))
            }
            .padding(.vertical, 4)

            HStack(spacing: 10) {
                if let overview = model.overview {
                    if overview.structureProblem == nil {
                        Label(language.text("hlx.health.ok"), systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label(language.text("hlx.health.bad"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        if let reason = overview.structureProblem {
                            Text(reason)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ProgressView()
                    Text(language.text("hlx.overview.loading"))
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                Task { await model.loadInitial() }
            } label: {
                FXRowLabel(
                    title: language.text("hlx.action.refresh"),
                    systemImage: "arrow.clockwise",
                    tint: .blue
                )
            }
            .disabled(model.isWorking)
        } header: {
            Text(language.text("hlx.overview.title"))
        }
    }

    private func metricCell(value: Int, label: String) -> some View {
        VStack(spacing: 4) {
            Text(String(value))
                .font(.title2.weight(.bold).monospacedDigit())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var toolsSection: some View {
        Section {
            ForEach(HLXTransformKind.allCases) { kind in
                Button {
                    activeAlert = .transform(kind)
                } label: {
                    FXRowLabel(
                        title: language.text(kind.titleKey),
                        subtitle: language.text(kind.subtitleKey),
                        systemImage: kind.systemImage,
                        tint: kind == .ungroupAllFolders ? .orange : .accentColor
                    )
                }
            }
        } header: {
            Text(language.text("hlx.tools.title"))
        } footer: {
            Text(language.text("hlx.tools.footer"))
        }
    }

    private var namedSnapshotSection: some View {
        Section {
            TextField(language.text("hlx.snapshot.placeholder"), text: $snapshotName)
                .textInputAutocapitalization(.sentences)
            Button {
                let name = snapshotName
                snapshotName = ""
                Task { await model.saveSnapshot(name: name, language: language) }
            } label: {
                FXRowLabel(
                    title: language.text("hlx.action.save"),
                    systemImage: "square.and.arrow.down",
                    tint: .accentColor
                )
            }
            .disabled(model.isWorking || HLXCore.sanitizedSnapshotName(snapshotName) == nil)

            Text(language.text("hlx.snapshot.nameRule"))
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.userSnapshots.isEmpty {
                Text(language.text("hlx.snapshot.empty"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.userSnapshots) { meta in
                    snapshotRow(meta, allowDelete: true)
                }
            }
        } header: {
            Text(language.text("hlx.snapshot.title"))
        }
    }

    private var restoreOptionsSection: some View {
        Section {
            FXCapsuleToggle(
                title: language.text("hlx.removeUninstalled.title"),
                subtitle: language.text("hlx.removeUninstalled.sub"),
                systemImage: "app.badge.checkmark",
                isOn: removeUninstalled,
                tint: .accentColor
            ) { newValue in
                removeUninstalled = newValue
            }
        } header: {
            Text(language.text("hlx.restore.optionsTitle"))
        }
    }

    private var autoSnapshotSection: some View {
        Section {
            if model.autoSnapshots.isEmpty {
                Text(language.text("hlx.auto.empty"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.autoSnapshots) { meta in
                    snapshotRow(meta, allowDelete: false)
                }
            }
        } header: {
            Text(language.text("hlx.auto.title"))
        } footer: {
            Text(language.text("hlx.auto.sub"))
        }
    }

    private var factorySection: some View {
        Section {
            Button {
                activeAlert = .factory
            } label: {
                FXRowLabel(
                    title: language.text("hlx.factory.button"),
                    subtitle: language.text("hlx.factory.sub"),
                    systemImage: "clock.arrow.circlepath",
                    tint: .orange
                )
            }
        } header: {
            Text(language.text("hlx.factory.title"))
        } footer: {
            Text(language.text("hlx.factory.footer"))
        }
    }

    private var respringSection: some View {
        Section {
            RespringButton()
            FXNoticeCard(text: language.text("hlx.notice.localOnly"), systemImage: "lock.shield", tint: .green)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
        } header: {
            Text(language.text("hlx.notice.respring"))
        }
    }

    private func snapshotRow(_ meta: HLXLayoutSnapshotMeta, allowDelete: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(meta.name)
                .font(.body.weight(.medium))
            HStack(spacing: 8) {
                Text(meta.createdAt, style: .date)
                Text(meta.createdAt, style: .time)
                Text("·")
                Text(language.text("hlx.snapshot.apps", String(meta.appCount)))
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    Task {
                        let removed = await model.previewUninstalledRemoval(id: meta.id, removeUninstalled: removeUninstalled)
                        activeAlert = .restore(meta, removed)
                    }
                } label: {
                    Text(language.text("hlx.action.restore"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.accentColor)

                if allowDelete {
                    Button {
                        activeAlert = .delete(meta)
                    } label: {
                        Text(language.text("hlx.action.delete"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
        }
        .padding(.vertical, 4)
    }

    // MARK: - Alerts

    private func makeAlert(_ target: ActiveAlert) -> Alert {
        switch target {
        case .transform(let kind):
            return Alert(
                title: Text(language.text(kind.titleKey)),
                message: Text(language.text("hlx.confirm.transform")),
                primaryButton: .default(Text(language.text("hlx.action.apply"))) {
                    Task { await model.applyTransform(kind, language: language) }
                },
                secondaryButton: .cancel(Text(language.text("hlx.action.cancel")))
            )
        case .restore(let meta, let removedCount):
            let message = removeUninstalled
                ? language.text("hlx.confirm.restore.removal", String(removedCount))
                : language.text("hlx.confirm.restore.plain")
            return Alert(
                title: Text(meta.name),
                message: Text(message),
                primaryButton: .destructive(Text(language.text("hlx.action.restore"))) {
                    Task {
                        await model.restoreSnapshot(id: meta.id, removeUninstalled: removeUninstalled, language: language)
                    }
                },
                secondaryButton: .cancel(Text(language.text("hlx.action.cancel")))
            )
        case .delete(let meta):
            return Alert(
                title: Text(language.text("hlx.confirm.delete.title")),
                message: Text(language.text("hlx.confirm.delete.message", meta.name)),
                primaryButton: .destructive(Text(language.text("hlx.action.delete"))) {
                    Task { await model.deleteSnapshot(id: meta.id, language: language) }
                },
                secondaryButton: .cancel(Text(language.text("hlx.action.cancel")))
            )
        case .factory:
            return Alert(
                title: Text(language.text("hlx.confirm.factory.title")),
                message: Text(language.text("hlx.confirm.factory.message")),
                primaryButton: .destructive(Text(language.text("hlx.factory.button"))) {
                    Task { await model.restoreFactoryOriginal(language: language) }
                },
                secondaryButton: .cancel(Text(language.text("hlx.action.cancel")))
            )
        }
    }
}
