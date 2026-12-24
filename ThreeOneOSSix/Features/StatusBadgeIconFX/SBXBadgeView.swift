import SwiftUI
import UIKit

struct SBXBadgeEditorSheet: View {
    let app: SBXInstalledApp
    let currentBadge: String
    let onDone: () -> Void

    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var input: String = ""
    @State private var errorText: String?
    @State private var isWorking = false

    init(app: SBXInstalledApp, currentBadge: String, onDone: @escaping () -> Void) {
        self.app = app
        self.currentBadge = currentBadge
        self.onDone = onDone
        _input = State(initialValue: currentBadge)
    }

    var body: some View {
        Group {
            List {
                Section {
                    HStack(spacing: 12) {
                        if let icon = SBXAppCatalog.loadIcon(for: app.bundleID, fallback: app.icon) {
                            Image(uiImage: icon)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 11).fill(Color.secondary.opacity(0.2))
                                .frame(width: 46, height: 46)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.headline)
                            Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    TextField(language.text("sbx.badge.inputPlaceholder"), text: $input)
                        .textInputAutocapitalization(.never)

                    HStack(spacing: 8) {
                        ForEach(["1", "5", "10", "99", "NEW"], id: \.self) { suggestion in
                            Button(suggestion) { input = suggestion }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.semibold))
                        }
                    }
                } footer: {
                    Text(language.text("sbx.badge.inputHint"))
                }

                if let errorText {
                    Section { Text(errorText).foregroundStyle(.red).font(.footnote) }
                }

                Section {
                    Button {
                        saveBadge()
                    } label: {
                        Label(language.text("sbx.badge.applyOne"), systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || SBXBadgeCore.badgeInputError(input) != nil)

                    Button(role: .destructive) {
                        clearBadge()
                    } label: {
                        Label(language.text("sbx.badge.clearOne"), systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(isWorking)
                }

                Section {
                    RespringButton()
                } footer: {
                    Text(language.text("sbx.badge.respringHint"))
                }
            }
            .navigationTitle(language.text("sbx.badge.editTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("sbx.common.cancel")) { dismiss() }
                }
            }
        }
    }

    private func saveBadge() {
        if let problem = SBXBadgeCore.badgeInputError(input) {
            errorText = language.text(problem)
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try SBXBadgeStore.shared.setBadge(input: input, for: app.bundleID)
            onDone()
            dismiss()
        } catch {
            errorText = language.errorText(error)
        }
    }

    private func clearBadge() {
        isWorking = true
        defer { isWorking = false }
        do {
            try SBXBadgeStore.shared.clearBadge(for: app.bundleID)
            onDone()
            dismiss()
        } catch {
            errorText = language.errorText(error)
        }
    }
}

struct SBXBadgeView: View {
    @Environment(\.appLanguage) private var language

    @State private var apps: [SBXInstalledApp] = []
    @State private var badgesByBundle: [String: String] = [:]
    @State private var searchText = ""
    @State private var editingApp: SBXInstalledApp?
    @State private var statusMessage: String?
    @State private var isErrorMessage = false
    @State private var isLoading = false
    @State private var showClearAllAlert = false
    @State private var backupSummary: String = ""

    var body: some View {
        List {
            Section {
                FXRowLabel(
                    title: language.text("sbx.badge.headerTitle"),
                    subtitle: language.text("sbx.badge.headerSubtitle"),
                    systemImage: "app.badge",
                    tint: .red
                )

                HStack(spacing: 10) {
                    Button {
                        refreshAll()
                    } label: {
                        Label(language.text("sbx.badge.refresh"), systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading)

                    Button {
                        restoreBackup()
                    } label: {
                        Label(language.text("sbx.badge.restoreBackup"), systemImage: "clock.arrow.circlepath")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoading || !SBXBadgeStore.shared.hasBackup)

                    Spacer()

                    Button(role: .destructive) {
                        showClearAllAlert = true
                    } label: {
                        Image(systemName: "trash.circle")
                    }
                    .disabled(isLoading)
                    .accessibilityLabel(language.text("sbx.badge.clearAll"))
                }

                if !backupSummary.isEmpty {
                    Text(backupSummary).font(.caption).foregroundStyle(.secondary)
                }

                RespringButton()
            } footer: {
                Text(language.text("sbx.badge.respringHint"))
            }

            if let statusMessage {
                Section {
                    FXNoticeCard(
                        text: statusMessage,
                        systemImage: isErrorMessage ? "exclamationmark.triangle" : "checkmark.circle",
                        tint: isErrorMessage ? .red : .green
                    )
                    .listRowBackground(Color.clear)
                }
            }

            Section(language.text("sbx.badge.appsSection")) {
                if isLoading && apps.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else if filteredApps.isEmpty {
                    Text(language.text("sbx.badge.noApps")).foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        Button {
                            editingApp = app
                        } label: {
                            badgeRow(app)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: language.text("sbx.badge.search"))
        .navigationTitle(language.text("sbx.badge.title"))
        .onAppear {
            if apps.isEmpty { refreshAll() } else { updateBackupSummary() }
        }
        .alert(language.text("sbx.badge.clearAllConfirmTitle"), isPresented: $showClearAllAlert) {
            Button(language.text("sbx.common.cancel"), role: .cancel) {}
            Button(language.text("sbx.badge.clearAll"), role: .destructive) { clearAllBadges() }
        } message: {
            Text(language.text("sbx.badge.clearAllConfirmMessage"))
        }
        .sheet(item: $editingApp) { app in
            SBXBadgeEditorSheet(app: app, currentBadge: badgesByBundle[app.bundleID] ?? "") {
                refreshAll()
                showStatus(language.text("sbx.badge.changedNeedRespring"), isError: false)
            }
        }
    }

    private var filteredApps: [SBXInstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = query.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID.localizedCaseInsensitiveContains(query)
        }
        return matched.sorted { lhs, rhs in
            let lHas = !(badgesByBundle[lhs.bundleID] ?? "").isEmpty
            let rHas = !(badgesByBundle[rhs.bundleID] ?? "").isEmpty
            if lHas != rHas { return lHas }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func badgeRow(_ app: SBXInstalledApp) -> some View {
        HStack(spacing: 12) {
            if let icon = SBXAppCatalog.loadIcon(for: app.bundleID, fallback: app.icon) {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(0.18))
                    .frame(width: 42, height: 42)
                    .overlay(Image(systemName: "app").foregroundStyle(.secondary))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(app.bundleID)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let badge = badgesByBundle[app.bundleID], !badge.isEmpty {
                Text(badge)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.red, in: Capsule())
            } else {
                Image(systemName: "plus.circle").foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func updateBackupSummary() {
        guard let backup = SBXBadgeStore.shared.loadSavedBackup() else {
            backupSummary = ""
            return
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        backupSummary = language.text(
            "sbx.badge.backupSummary",
            String(backup.badges.count),
            formatter.string(from: backup.createdAt)
        )
    }

    private func refreshAll() {
        isLoading = true
        let result: Result<([String: String], [SBXInstalledApp]), Error> = Result {
            let loaded = try SBXBadgeStore.shared.loadBadges()
            let badgeMap = loaded.badges.reduce(into: [String: String]()) { map, item in
                map[item.bundleID] = item.badge
            }
            let catalog = SBXAppCatalog.loadInstalledApps()
            // Ensure every DB badged app also has a row even if AppIconHelper didn't return it.
            var catalogIDs = Set(catalog.map { $0.bundleID })
            var extraApps: [SBXInstalledApp] = []
            for item in loaded.badges where !catalogIDs.contains(item.bundleID) {
                extraApps.append(SBXInstalledApp(
                    bundleID: item.bundleID,
                    name: item.displayName,
                    icon: iconForBundleID(item.bundleID)
                ))
                catalogIDs.insert(item.bundleID)
            }
            var merged = catalog
            merged.append(contentsOf: extraApps)
            return (badgeMap, merged)
        }
        isLoading = false
        switch result {
        case .success(let (map, list)):
            badgesByBundle = map
            apps = list
            updateBackupSummary()
            if statusMessage == nil || isErrorMessage {
                statusMessage = nil
                isErrorMessage = false
            }
        case .failure(let error):
            showStatus(language.errorText(error), isError: true)
        }
    }

    private func clearAllBadges() {
        do {
            try SBXBadgeStore.shared.clearAllBadges()
            refreshAll()
            showStatus(language.text("sbx.badge.changedNeedRespring"), isError: false)
        } catch {
            showStatus(language.errorText(error), isError: true)
        }
    }

    private func restoreBackup() {
        do {
            _ = try SBXBadgeStore.shared.restoreBackupValues()
            refreshAll()
            showStatus(language.text("sbx.badge.restoreSuccess"), isError: false)
        } catch {
            showStatus(language.errorText(error), isError: true)
        }
    }

    private func showStatus(_ text: String, isError: Bool) {
        statusMessage = text
        isErrorMessage = isError
    }
}
