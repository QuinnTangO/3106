import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct KLXLockScreenKeypadView: View {
    @Environment(\.appLanguage) private var language

    @State private var showImporter = false
    @State private var importedTheme: KLXImportedTheme?
    @State private var inspection: KLXCacheInspection?
    @State private var isWorking = false
    @State private var autoRespring = false
    @State private var showApplyConfirm = false
    @State private var showRestoreConfirm = false
    @State private var bannerMessage: String?
    @State private var bannerIsError = false
    @State private var canOfferRespring = false
    @State private var showRespringPrompt = false
    @State private var showRespringCover = false

    private let keypadRows: [[Int]] = [
        [1, 2, 3],
        [4, 5, 6],
        [7, 8, 9],
        [0],
    ]

    private var allowedImportTypes: [UTType] {
        [UTType(filenameExtension: "passthm") ?? .zip, .zip, .png, .data]
    }

    private var canApplyNow: Bool {
        guard let importedTheme, importedTheme.digits.count == 10, !isWorking else { return false }
        guard let inspection, !inspection.targets.isEmpty else { return false }
        return inspection.completeGroupCount > 0 && inspection.issues.isEmpty
    }

    init() {}

    var body: some View {
        Form {
            Section {
                FXNoticeCard(
                    text: language.text("klx.safety"),
                    systemImage: "lock.shield",
                    tint: .accentColor
                )
            }

            importSection
            previewSection
            applySection
            statusSection

            if canOfferRespring {
                Section {
                    RespringButton()
                    Text(language.text("klx.respring.hint"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let bannerMessage {
                Section {
                    FXNoticeCard(
                        text: bannerMessage,
                        systemImage: bannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        tint: bannerIsError ? .orange : .green
                    )
                }
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: allowedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { runImport(from: url) }
            case .failure(let error):
                showBanner(localizedMessage(for: error), isError: true)
            }
        }
        .task {
            refreshInspection(verify: false, showProgress: false)
        }
        .alert(language.text("klx.action.confirm_apply_title"), isPresented: $showApplyConfirm) {
            Button(language.text("common.ok")) { runApply() }
            Button(language.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("klx.action.confirm_apply_msg", inspection?.targets.count ?? 0))
        }
        .alert(language.text("klx.action.confirm_restore_title"), isPresented: $showRestoreConfirm) {
            Button(language.text("common.ok")) { runRestore() }
            Button(language.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("klx.action.confirm_restore_msg"))
        }
        .alert(language.text("klx.respring.title"), isPresented: $showRespringPrompt) {
            Button(language.text("klx.respring.now")) { showRespringCover = true }
            Button(language.text("klx.respring.later"), role: .cancel) {}
        } message: {
            Text(language.text("klx.respring.prompt"))
        }
        .fullScreenCover(isPresented: $showRespringCover) {
            RespringHTMLView()
                .ignoresSafeArea()
                .opacity(0.02)
                .contentShape(Rectangle())
                .onTapGesture { showRespringCover = false }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                        showRespringCover = false
                    }
                }
        }
    }

    private var importSection: some View {
        Section {
            FXRowLabel(
                title: language.text("klx.import.title"),
                subtitle: language.text("klx.import.subtitle"),
                systemImage: "square.and.arrow.down",
                tint: .accentColor
            )
            Button {
                guard !isWorking else { return }
                showImporter = true
            } label: {
                HStack(spacing: 10) {
                    Label(language.text("klx.import.choose"), systemImage: "folder.badge.plus")
                    Spacer()
                    if isWorking {
                        ProgressView()
                    }
                }
            }
            .disabled(isWorking)

            if let theme = importedTheme {
                HStack(spacing: 8) {
                    Image(systemName: theme.wasSingleImage ? "square.on.square" : "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text(theme.sourceName)
                        .font(.footnote)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(language.text("klx.action.clear_preview")) {
                        importedTheme = nil
                    }
                    .font(.caption)
                    .disabled(isWorking)
                }
            }

            Text(language.text("klx.import.single_hint"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var previewSection: some View {
        Section {
            VStack(spacing: 12) {
                ForEach(keypadRows, id: \.self) { row in
                    HStack(spacing: 22) {
                        ForEach(row, id: \.self) { digit in
                            previewKey(digit: digit)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)

            Text(
                importedTheme != nil
                    ? language.text("klx.preview.ready")
                    : language.text("klx.preview.empty")
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text(language.text("klx.preview.title"))
        }
    }

    private func previewKey(digit: Int) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.36), Color(white: 0.20)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    )
                if let data = importedTheme?.digits[digit], let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                } else {
                    Text(verbatim: "\(digit)")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .frame(width: 68, height: 68)
            Text(verbatim: "\(digit)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 76)
    }

    private var applySection: some View {
        Section {
            FXCapsuleToggle(
                title: language.text("klx.toggle.auto_respring"),
                subtitle: language.text("klx.toggle.auto_respring_sub"),
                systemImage: "arrow.triangle.2.circlepath",
                isOn: autoRespring,
                tint: .accentColor,
                onChange: { autoRespring = $0 }
            )

            Button {
                showApplyConfirm = true
            } label: {
                FXRowLabel(
                    title: language.text("klx.action.apply"),
                    subtitle: language.text("klx.action.apply_sub"),
                    systemImage: "paintbrush.fill",
                    tint: .accentColor
                )
            }
            .disabled(!canApplyNow)

            Button {
                showRestoreConfirm = true
            } label: {
                FXRowLabel(
                    title: language.text("klx.action.restore"),
                    subtitle: language.text("klx.action.restore_sub"),
                    systemImage: "clock.arrow.circlepath",
                    tint: .orange
                )
            }
            .disabled(isWorking || inspection?.hasApplyBackup != true)
        }
    }

    private var statusSection: some View {
        Section {
            if let inspection {
                if inspection.directories.isEmpty {
                    Text(language.text("klx.status.no_cache"))
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else {
                    Text(language.text("klx.status.cache_dirs", inspection.directories.count))
                    Text(language.text("klx.status.targets", inspection.targets.count))
                    Text(language.text("klx.status.groups", inspection.completeGroupCount))
                    if inspection.incompleteGroupCount > 0 {
                        Text(language.text("klx.status.incomplete", inspection.incompleteGroupCount))
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if !inspection.issues.isEmpty {
                        Text(language.text("klx.status.issues", inspection.issues.count))
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if inspection.verificationChecked {
                        Text(language.text("klx.status.verified", inspection.verifiedCount, inspection.verifiedTotal))
                            .font(.footnote)
                            .foregroundStyle(inspection.verifiedCount == inspection.verifiedTotal ? Color.green : Color.orange)
                    }
                }
                if inspection.hasApplyBackup, let date = inspection.lastAppliedAt {
                    Text(language.text("klx.status.last_apply", formattedDate(date), inspection.lastBackupCount))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text(language.text("klx.status.no_apply"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    ProgressView()
                    Text(language.text("klx.status.checking"))
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                refreshInspection(verify: true, showProgress: true)
            } label: {
                Label(language.text("klx.action.refresh_status"), systemImage: "checklist")
            }
            .disabled(isWorking)

            Button {
                clearStaging()
            } label: {
                Label(language.text("klx.action.clear_staging"), systemImage: "trash.slash")
            }
            .disabled(isWorking)
        } header: {
            Text(language.text("klx.status.title"))
        }
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func showBanner(_ message: String, isError: Bool) {
        bannerMessage = message
        bannerIsError = isError
    }

    private func localizedMessage(for error: Error) -> String {
        if let keyError = error as? KLXLockKeypadError {
            switch keyError {
            case .missingDigits(let digits):
                return language.text(
                    "klx.error.missing_digits",
                    digits.sorted().map(String.init).joined(separator: ", ")
                )
            case .duplicateDigit(let digit):
                return language.text("klx.error.duplicate_digit", digit)
            case .ambiguousFileName(let name):
                return language.text("klx.error.ambiguous_filename", name)
            default:
                return language.errorText(keyError)
            }
        }
        let description = error.localizedDescription
        if language.hasText(description) {
            return language.text(description)
        }
        return language.errorText(error)
    }

    private func refreshInspection(verify: Bool, showProgress: Bool) {
        guard !isWorking else { return }
        if showProgress { isWorking = true }
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                KLXLockKeypadService.inspect(verifyReadback: verify)
            }.value
            inspection = result
            if showProgress {
                isWorking = false
                showBanner(
                    language.text("klx.status.verified", result.verifiedCount, result.verifiedTotal),
                    isError: result.verifiedCount != result.verifiedTotal
                )
            }
        }
    }

    private func runImport(from url: URL) {
        isWorking = true
        Task { @MainActor in
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    try KLXLockKeypadService.loadImport(from: url)
                }.value
                importedTheme = imported
                isWorking = false
                showBanner(
                    imported.wasSingleImage
                        ? language.text("klx.notice.single_expanded")
                        : language.text("klx.notice.imported", imported.digits.count),
                    isError: false
                )
            } catch {
                isWorking = false
                showBanner(localizedMessage(for: error), isError: true)
            }
        }
    }

    private func runApply() {
        guard let importedTheme else { return }
        let payload = importedTheme.digits
        isWorking = true
        Task { @MainActor in
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try KLXLockKeypadService.apply(digits: payload)
                }.value
                isWorking = false
                canOfferRespring = true
                showBanner(language.text("klx.notice.applied", summary.verifiedCount), isError: false)
                refreshInspection(verify: true, showProgress: false)
                if autoRespring {
                    showRespringPrompt = true
                }
            } catch {
                isWorking = false
                refreshInspection(verify: false, showProgress: false)
                showBanner(localizedMessage(for: error), isError: true)
            }
        }
    }

    private func runRestore() {
        isWorking = true
        Task { @MainActor in
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try KLXLockKeypadService.restore()
                }.value
                isWorking = false
                refreshInspection(verify: true, showProgress: false)
                if summary.failedCount > 0 {
                    showBanner(language.text("klx.error.restore_partial", summary.failedCount), isError: true)
                } else {
                    showBanner(
                        language.text("klx.notice.restored", summary.restoredCount, summary.quarantinedCount),
                        isError: false
                    )
                }
            } catch {
                isWorking = false
                showBanner(localizedMessage(for: error), isError: true)
            }
        }
    }

    private func clearStaging() {
        isWorking = true
        Task { @MainActor in
            do {
                let removed = try await Task.detached(priority: .userInitiated) {
                    try KLXLockKeypadService.clearStagingCaches()
                }.value
                isWorking = false
                showBanner(language.text("klx.notice.staging_cleared", removed), isError: false)
            } catch {
                isWorking = false
                showBanner(localizedMessage(for: error), isError: true)
            }
        }
    }
}
