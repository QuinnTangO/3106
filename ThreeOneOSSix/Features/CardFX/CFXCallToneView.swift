// SPDX-License-Identifier: GPL-3.0-only
// Call recording disclosure tone silence UI with compliance notice and lock controls.

import SwiftUI

@MainActor
final class CFXCallToneModel: ObservableObject {
    @Published var snapshot: CFXToneSnapshot?
    @Published var isLoading = false
    @Published var isWorking = false
    @Published var errorKey: String?
    @Published var errorRaw: String?
    @Published var statusText: String?
    @Published var warningText: String?

    private func assign(error: Error, language: AppLanguage) {
        let desc = error.localizedDescription
        if language.hasText(desc) {
            errorKey = desc
            errorRaw = nil
        } else {
            errorKey = "cfx.tone.grant_failed"
            errorRaw = desc
        }
    }

    func refresh(language: AppLanguage) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            snapshot = try await CFXCallToneStore.inspect()
            errorKey = nil
            errorRaw = nil
        } catch {
            snapshot = nil
            assign(error: error, language: language)
        }
    }

    func silence(language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXCallToneStore.silence()
            statusText = language.text("cfx.tone.silence_ok_fmt", String(result.changedFiles))
            warningText = result.warnings.isEmpty ? nil : result.warnings.joined(separator: "\n")
            errorKey = nil
            snapshot = try? await CFXCallToneStore.inspect()
        } catch {
            warningText = nil
            assign(error: error, language: language)
        }
    }

    func restoreOriginal(language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXCallToneStore.restore()
            if result.warnings.isEmpty {
                statusText = language.text("cfx.tone.restore_ok_fmt", String(result.changedFiles))
            } else {
                statusText = language.text("cfx.tone.restore_partial_fmt", String(result.changedFiles))
            }
            warningText = result.warnings.isEmpty ? nil : result.warnings.joined(separator: "\n")
            errorKey = nil
            snapshot = try? await CFXCallToneStore.inspect()
        } catch {
            warningText = nil
            assign(error: error, language: language)
        }
    }

    func setLocked(_ locked: Bool, language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXCallToneStore.setLocked(locked)
            if result.warnings.isEmpty {
                statusText = locked
                    ? language.text("cfx.tone.lock_ok_fmt", String(result.changedFiles))
                    : language.text("cfx.tone.unlock_ok_fmt", String(result.changedFiles))
                warningText = nil
            } else {
                statusText = language.text("cfx.tone.flag_partial")
                warningText = result.warnings.joined(separator: "\n")
                    + "\n" + language.text("cfx.tone.chflags_warn")
            }
            errorKey = nil
            snapshot = try? await CFXCallToneStore.inspect()
        } catch {
            warningText = nil
            assign(error: error, language: language)
        }
    }
}

struct CFXCallToneView: View {
    @Environment(\.appLanguage) private var language
    @StateObject private var model = CFXCallToneModel()
    @State private var confirmSilence = false

    init() {}

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    FXNoticeCard(
                        text: language.text("cfx.tone.legal_risk"),
                        systemImage: "exclamationmark.shield.fill",
                        tint: .red
                    )
                    Text(language.text("cfx.tone.how_it_works"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.clear)

            if let status = model.statusText {
                Section {
                    FXNoticeCard(text: status, systemImage: "info.circle.fill", tint: .accentColor)
                    if let warn = model.warningText {
                        FXNoticeCard(text: warn, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }
                .listRowBackground(Color.clear)
            }

            if model.isLoading {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(language.text("cfx.loading")).foregroundStyle(.secondary)
                    }
                }
            } else if let errorKey = model.errorKey, model.snapshot == nil {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        FXNoticeCard(text: language.text(errorKey), systemImage: "folder.badge.questionmark", tint: .orange)
                        if let raw = model.errorRaw, !raw.isEmpty {
                            Text(raw)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if errorKey != "cfx.tone.directory_missing" {
                            Text(language.text("cfx.unlock_guide"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button(language.text("cfx.retry")) {
                            Task { await model.refresh(language: language) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                }
            } else if let snapshot = model.snapshot {
                Section {
                    HStack {
                        FXRowLabel(
                            title: stateTitle(snapshot),
                            subtitle: language.text("cfx.tone.state_subtitle"),
                            systemImage: stateIcon(snapshot),
                            tint: stateTint(snapshot)
                        )
                        Spacer()
                    }
                    ForEach(snapshot.files) { file in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: file.isImmutable ? "lock.fill" : (file.matchesSilentAsset ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                                .foregroundStyle(file.isImmutable ? Color.orange : (file.matchesSilentAsset ? Color.green : Color.secondary))
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(file.targetName)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(file.assetName) · \(file.expectedSilentSize) B")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if !file.exists {
                                    Text(language.text(file.optional ? "cfx.tone.absent_optional" : "cfx.tone.absent_required"))
                                        .font(.caption2)
                                        .foregroundStyle(file.optional ? Color.secondary : Color.red)
                                } else if !file.isRegularNonSymlink {
                                    Text(language.text("cfx.tone.not_regular"))
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                } else {
                                    HStack(spacing: 8) {
                                        if file.isImmutable {
                                            Text(language.text("cfx.tone.flag_locked"))
                                                .foregroundStyle(.orange)
                                        }
                                        if file.matchesSilentAsset {
                                            Text(language.text("cfx.tone.state_silenced_short"))
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    .font(.caption2)
                                }
                            }
                        }
                    }
                } header: {
                    Text(language.text("cfx.tone.files_header"))
                }

                Section {
                    if snapshot.anyLocked {
                        Button {
                            Task { await model.setLocked(false, language: language) }
                        } label: {
                            Label(language.text("cfx.tone.unlock_button"), systemImage: "lock.open.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(model.isWorking)
                    }

                    Button {
                        confirmSilence = true
                    } label: {
                        Label(language.text("cfx.tone.silence_button"), systemImage: "speaker.slash.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isWorking || snapshot.anyLocked || snapshot.isSilenced == true)

                    Button {
                        Task { await model.restoreOriginal(language: language) }
                    } label: {
                        Label(language.text("cfx.tone.restore_button"), systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isWorking)

                    Button {
                        Task { await model.setLocked(true, language: language) }
                    } label: {
                        Label(language.text("cfx.tone.relock_button"), systemImage: "lock.fill")
                    }
                    .disabled(model.isWorking)
                } footer: {
                    Text(language.text("cfx.tone.footer"))
                }
            }
        }
        .navigationTitle(language.text("cfx.tone.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await model.refresh(language: language) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isLoading || model.isWorking)
            }
        }
        .overlay {
            if model.isWorking {
                ZStack {
                    Color.black.opacity(0.1).ignoresSafeArea()
                    ProgressView()
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .task {
            if model.snapshot == nil { await model.refresh(language: language) }
        }
        .confirmationDialog(language.text("cfx.tone.silence_confirm_title"), isPresented: $confirmSilence, titleVisibility: .visible) {
            Button(language.text("cfx.tone.silence_button")) {
                Task { await model.silence(language: language) }
            }
            Button(language.text("cfx.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("cfx.tone.legal_risk"))
        }
    }

    private func stateTitle(_ snapshot: CFXToneSnapshot) -> String {
        if snapshot.anyLocked { return language.text("cfx.tone.state_locked") }
        switch snapshot.isSilenced {
        case .some(true): return language.text("cfx.tone.state_silenced")
        case .some(false): return language.text("cfx.tone.state_original")
        case .none: return language.text("cfx.tone.state_partial")
        }
    }

    private func stateIcon(_ snapshot: CFXToneSnapshot) -> String {
        if snapshot.anyLocked { return "lock.shield" }
        switch snapshot.isSilenced {
        case .some(true): return "speaker.slash.circle.fill"
        case .some(false): return "speaker.wave.2.circle.fill"
        case .none: return "exclamationmark.circle"
        }
    }

    private func stateTint(_ snapshot: CFXToneSnapshot) -> Color {
        if snapshot.anyLocked { return .orange }
        switch snapshot.isSilenced {
        case .some(true): return .green
        case .some(false): return .accentColor
        case .none: return .orange
        }
    }
}
