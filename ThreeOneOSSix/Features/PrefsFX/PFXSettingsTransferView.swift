import SwiftUI
import UniformTypeIdentifiers

/// Whitelist-only settings export / import for PFX-managed preference keys.
struct PFXSettingsTransferView: View {
    @Environment(\.appLanguage) private var language

    @State private var exportURL: URL? = nil
    @State private var exportKeyCount = 0
    @State private var pendingImport: [String: Any]? = nil
    @State private var showImporter = false
    @State private var isBusy = false
    @State private var statusText: String? = nil
    @State private var statusIsError = false

    init() {}

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: language.text("pfx.transfer.whitelist_notice"),
                    systemImage: "checkmark.shield.fill",
                    tint: .blue
                )
                FXNoticeCard(
                    text: language.text("pfx.transfer.scope_notice"),
                    systemImage: "square.stack.3d.up.fill",
                    tint: .secondary
                )
                if let statusText {
                    PFXNoticeBanner(text: statusText, isError: statusIsError, onDismiss: { self.statusText = nil })
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            Section {
                Button {
                    prepareExport()
                } label: {
                    Label(language.text("pfx.transfer.prepare_export"), systemImage: "square.and.arrow.up")
                }
                .disabled(isBusy)

                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label(language.text("pfx.transfer.share_export"), systemImage: "square.and.arrow.up.on.square")
                    }

                    HStack {
                        Text(language.text("pfx.transfer.exported_count"))
                        Spacer()
                        Text("\(exportKeyCount)")
                            .foregroundStyle(.secondary)
                            .font(.body.monospacedDigit())
                    }
                }
            } header: {
                Text(language.text("pfx.transfer.export_header"))
            } footer: {
                Text(language.text("pfx.transfer.export_footer"))
            }

            Section {
                Button {
                    showImporter = true
                } label: {
                    Label(language.text("pfx.transfer.choose_file"), systemImage: "doc.badge.arrow.up")
                }
                .disabled(isBusy)

                if let pendingImport {
                    previewBlock(for: pendingImport)
                }
            } header: {
                Text(language.text("pfx.transfer.import_header"))
            } footer: {
                Text(language.text("pfx.transfer.import_footer"))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("pfx.transfer.title"))
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { handlePickedFile(url) }
            case .failure(let error):
                statusIsError = true
                statusText = language.errorText(error)
            }
        }
        .overlay {
            if isBusy {
                ProgressView()
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func previewBlock(for values: [String: Any]) -> some View {
        let counts = PFXSettingsTransferCore.countByDomain(values)
        VStack(alignment: .leading, spacing: 8) {
            Text(language.text("pfx.transfer.preview_ready") + " \(values.count)")
                .font(.subheadline.weight(.semibold))
            Text(domainSummaryLine(counts))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(values.keys.sorted().joined(separator: ", "))
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(6)

            HStack(spacing: 12) {
                Button {
                    applyImport()
                } label: {
                    Text(language.text("pfx.transfer.confirm_import"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy)

                Button {
                    pendingImport = nil
                } label: {
                    Text(language.text("pfx.discard_changes"))
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 4)
    }

    private func domainSummaryLine(_ counts: [PFXPreferenceDomain: Int]) -> String {
        var parts: [String] = []
        let ordered: [PFXPreferenceDomain] = [.globalPreferences, .camera, .sharingd, .nanoRegistry]
        for domain in ordered {
            if let count = counts[domain], count > 0 {
                parts.append(domain.domainString + ": \(count)")
            }
        }
        return parts.joined(separator: "  ·  ")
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

    private func prepareExport() {
        runAsync(
            {
                var merged: [String: Any] = [:]
                let domains: [PFXPreferenceDomain] = [.globalPreferences, .camera, .sharingd, .nanoRegistry]
                for domain in domains {
                    if let dict = try? PFXPreferenceStore.readDomainDictionary(domain) {
                        let owned = PFXSettingsTransferCore.ownedKeys(for: domain)
                        for (key, value) in dict where owned.contains(key) {
                            merged[key] = value
                        }
                    }
                }
                let data = try PFXSettingsTransferCore.makeExportData(
                    values: merged,
                    allowedKeys: PFXSettingsTransferCore.allowedKeys
                )
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent(PFXSettingsTransferCore.exportFileName())
                try data.write(to: url, options: [.atomic])
                return (url, merged.count)
            },
            onSuccess: { tuple in
                exportURL = tuple.0
                exportKeyCount = tuple.1
                statusIsError = false
                statusText = language.text("pfx.transfer.export_ready")
            }
        )
    }

    private func handlePickedFile(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > PFXSettingsTransferCore.maxByteCount {
            statusIsError = true
            statusText = language.text(PFXSettingsTransferCore.errorTooLarge)
            return
        }

        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            switch PFXSettingsTransferCore.validateAndFilter(
                jsonData: data,
                allowedKeys: PFXSettingsTransferCore.allowedKeys
            ) {
            case .success(let values):
                statusText = nil
                if values.isEmpty {
                    pendingImport = nil
                    statusIsError = true
                    statusText = language.text("pfx.transfer.err.no_matching_keys")
                } else {
                    pendingImport = values
                    statusIsError = false
                }
            case .failure(let code):
                pendingImport = nil
                statusIsError = true
                statusText = language.hasText(code) ? language.text(code) : code
            }
        } catch {
            pendingImport = nil
            statusIsError = true
            statusText = language.errorText(error)
        }
    }

    private func applyImport() {
        guard let values = pendingImport else { return }
        let grouped = PFXSettingsTransferCore.groupByDomain(values)
        var ownedMap: [PFXPreferenceDomain: Set<String>] = [:]
        for domain in grouped.keys {
            ownedMap[domain] = PFXSettingsTransferCore.ownedKeys(for: domain)
        }
        runAsync(
            {
                _ = try PFXPreferenceStore.applyGroupedChanges(grouped, ownedKeysByDomain: ownedMap)
            },
            onSuccess: {
                pendingImport = nil
                statusIsError = false
                statusText = language.text("pfx.transfer.import_done")
            }
        )
    }
}
