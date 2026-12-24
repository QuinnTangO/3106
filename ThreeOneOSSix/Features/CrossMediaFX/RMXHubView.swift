import SwiftUI
import UIKit

/// Shared UIActivityViewController wrapper for exporting multiple files at once.
struct RMXActivityShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct RMXAppGroupHubView: View {
    @Environment(\.appLanguage) private var language

    @State private var groups: [RMXProxyGroup] = []
    @State private var totalGroupCount = 0
    @State private var onlyKnownProxy = true
    @State private var selectedGroupPath: String?

    @State private var ruleFormat: RMXRuleFormat = .surgeModule
    @State private var moduleName = "3106"
    @State private var policyName = "PROXY"
    @State private var extraDomainsText = ""
    @State private var showPreview = false

    @State private var injectedRules: [RMXInjectedRule] = []
    @State private var bookmarkResult: RMXBookmarkExportResult?

    @State private var isScanningGroups = false
    @State private var isInjecting = false
    @State private var isRemovingRules = false
    @State private var isExportingBookmarks = false

    @State private var statusText = ""
    @State private var statusIsError = false
    @State private var showShareSheet = false
    @State private var shareItems: [URL] = []

    @State private var confirmRemoveAll = false
    @State private var removeRuleTarget: RMXInjectedRule?
    @State private var showRemoveOneAlert = false

    init() {}

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: language.text("rmx.hub.notice"),
                    systemImage: "square.stack.3d.up",
                    tint: .accentColor
                )
            }

            // MARK: Target App Group

            Section {
                HStack {
                    FXRowLabel(
                        title: language.text("rmx.hub.groups_title"),
                        subtitle: language.text(
                            "rmx.hub.groups_summary_format",
                            groups.filter { $0.isKnownProxy }.count.description,
                            totalGroupCount.description
                        ),
                        systemImage: "shippingbox",
                        tint: .indigo
                    )
                    Spacer()
                    if isScanningGroups { ProgressView() }
                }

                Button(language.text("rmx.hub.scan_button")) {
                    scanGroups()
                }
                .disabled(isScanningGroups)

                FXCapsuleToggle(
                    title: language.text("rmx.hub.only_known_label"),
                    subtitle: language.text("rmx.hub.only_known_subtitle"),
                    isOn: onlyKnownProxy,
                    onChange: { value in onlyKnownProxy = value }
                )

                if filteredGroups.isEmpty {
                    Text(language.text("rmx.hub.no_groups_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(language.text("rmx.hub.target_group_label"), selection: $selectedGroupPath) {
                        ForEach(filteredGroups) { group in
                            Text("\(group.displayName) · \(group.groupID)")
                                .tag(Optional(group.containerPath))
                        }
                    }
                    .onChange(of: onlyKnownProxy) { _ in ensureSelectionValid() }
                    .onChange(of: groups.count) { _ in ensureSelectionValid() }
                }
            } header: {
                Text(language.text("rmx.hub.group_section"))
            }

            // MARK: Rule builder

            Section {
                Picker(language.text("rmx.hub.format_label"), selection: $ruleFormat) {
                    Text(language.text("rmx.hub.format_surge")).tag(RMXRuleFormat.surgeModule)
                    Text(language.text("rmx.hub.format_stash")).tag(RMXRuleFormat.stashOverride)
                }
                .onChange(of: ruleFormat) { _ in
                    syncModuleNameSuggestionIfNeeded()
                }

                TextField(language.text("rmx.hub.module_name_label"), text: $moduleName)
                TextField(language.text("rmx.hub.policy_name_label"), text: $policyName)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)

                TextField(language.text("rmx.hub.extra_domains_label"), text: $extraDomainsText)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)

                DisclosureGroup(language.text("rmx.hub.preview_toggle"), isExpanded: $showPreview) {
                    Text(ruleContent)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.vertical, 4)
                }

                Button {
                    UIPasteboard.general.string = ruleContent
                    setStatus(language.text("rmx.hub.copied_toast"), isError: false)
                } label: {
                    Label(language.text("rmx.hub.copy_button"), systemImage: "doc.on.doc")
                }

                Button {
                    exportRuleFile()
                } label: {
                    Label(language.text("rmx.hub.export_file_button"), systemImage: "square.and.arrow.up")
                }
                .disabled(isInjecting)

                Button {
                    injectRule()
                } label: {
                    HStack {
                        Spacer()
                        if isInjecting { ProgressView().padding(.trailing, 6) }
                        Text(language.text("rmx.hub.inject_button"))
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(isInjecting || selectedGroup == nil)

                FXNoticeCard(
                    text: language.text("rmx.hub.reload_hint"),
                    systemImage: "arrow.triangle.2.circlepath",
                    tint: .orange
                )
            } header: {
                Text(language.text("rmx.hub.rules_section"))
            }

            // MARK: Injected rules ledger

            Section {
                if injectedRules.isEmpty {
                    Text(language.text("rmx.hub.no_injected_rules"))
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                }
                ForEach(injectedRules) { record in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(record.fileName)
                                .font(.body.weight(.medium))
                            Text("\(record.clientName) · \(record.relativeDirectory)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Text(ByteCountFormatter.string(fromByteCount: record.byteCount, countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            removeRuleTarget = record
                            showRemoveOneAlert = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .disabled(isRemovingRules)
                    }
                }

                if !injectedRules.isEmpty {
                    Button(language.text("rmx.hub.remove_all_button"), role: .destructive) {
                        confirmRemoveAll = true
                    }
                    .disabled(isRemovingRules)
                }
            } header: {
                Text(language.text("rmx.hub.injected_section"))
            }

            // MARK: Safari bookmarks read-only export

            Section {
                Button {
                    exportBookmarks()
                } label: {
                    HStack {
                        FXRowLabel(
                            title: language.text("rmx.hub.bookmarks_export_button"),
                            subtitle: bookmarkResult.map {
                                language.text("rmx.hub.bookmarks_last_result", $0.count.description)
                            } ?? language.text("rmx.hub.bookmarks_subtitle"),
                            systemImage: "bookmark",
                            tint: .blue
                        )
                        Spacer()
                        if isExportingBookmarks { ProgressView() }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isExportingBookmarks)

                if let result = bookmarkResult {
                    ShareLink(item: result.htmlURL) {
                        Label(language.text("rmx.hub.bookmarks_share_html"), systemImage: "square.and.arrow.up")
                    }
                    ShareLink(item: result.jsonURL) {
                        Label(language.text("rmx.hub.bookmarks_share_json"), systemImage: "curlybraces")
                    }
                    Text(result.sourceDatabasePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                FXNoticeCard(
                    text: language.text("rmx.hub.bookmarks_safety_note"),
                    systemImage: "lock.shield",
                    tint: .green
                )
            } header: {
                Text(language.text("rmx.hub.bookmarks_section"))
            }

            if !statusText.isEmpty {
                Section {
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(statusIsError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(language.text("rmx.hub.nav_title"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    scanGroups()
                    injectedRules = RMXHubService.listInjectedRules()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isScanningGroups)
            }
        }
        .sheet(isPresented: $showShareSheet) {
            RMXActivityShareSheet(items: shareItems)
        }
        .alert(language.text("rmx.hub.remove_confirm_title"), isPresented: $showRemoveOneAlert) {
            Button(language.text("rmx.common.cancel"), role: .cancel) { removeRuleTarget = nil }
            Button(language.text("rmx.hub.remove_confirm_action"), role: .destructive) {
                if let target = removeRuleTarget {
                    removeRules(ids: [target.id])
                }
                removeRuleTarget = nil
            }
        } message: {
            if let target = removeRuleTarget {
                Text(target.fileName)
            }
        }
        .alert(language.text("rmx.hub.remove_all_confirm_title"), isPresented: $confirmRemoveAll) {
            Button(language.text("rmx.common.cancel"), role: .cancel) {}
            Button(language.text("rmx.hub.remove_confirm_action"), role: .destructive) {
                removeRules(ids: injectedRules.map { $0.id })
            }
        } message: {
            Text(language.text("rmx.hub.remove_all_message", injectedRules.count.description))
        }
        .onAppear {
            injectedRules = RMXHubService.listInjectedRules()
            if groups.isEmpty && !isScanningGroups {
                scanGroups()
            }
        }
    }

    // MARK: - Derived state

    private var filteredGroups: [RMXProxyGroup] {
        onlyKnownProxy ? groups.filter { $0.isKnownProxy } : groups
    }

    private var selectedGroup: RMXProxyGroup? {
        guard let path = selectedGroupPath else { return filteredGroups.first }
        return filteredGroups.first { $0.containerPath == path } ?? filteredGroups.first
    }

    private var ruleContent: String {
        let extras = extraDomainsText
            .components(separatedBy: CharacterSet(charactersIn: ",\n\r; "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        switch ruleFormat {
        case .surgeModule:
            return RMXHubCore.buildSurgeModule(name: moduleName, domains: extras, policy: policyName)
        case .stashOverride:
            return RMXHubCore.buildStashOverride(name: moduleName, domains: extras, policy: policyName)
        }
    }

    private func ensureSelectionValid() {
        let list = filteredGroups
        if let current = selectedGroupPath, list.contains(where: { $0.containerPath == current }) {
            return
        }
        selectedGroupPath = list.first?.containerPath
        autoFormatForSelection()
    }

    private func autoFormatForSelection() {
        guard let group = selectedGroup else { return }
        ruleFormat = group.groupID.localizedCaseInsensitiveContains("stash") ? .stashOverride : .surgeModule
    }

    private func syncModuleNameSuggestionIfNeeded() {
        if moduleName == "3106" || moduleName.isEmpty {
            moduleName = "3106"
        }
    }

    // MARK: - Actions

    private func scanGroups() {
        guard !isScanningGroups else { return }
        isScanningGroups = true
        setStatus(language.text("rmx.hub.scanning"), isError: false)
        Task {
            let outcome: Result<(groups: [RMXProxyGroup], totalAppGroupCount: Int), Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXHubService.scanAppGroups()) }
                catch { return .failure(error) }
            }.value
            isScanningGroups = false
            switch outcome {
            case .failure(let error):
                groups = []
                setStatus(describe(error), isError: true)
            case .success(let value):
                groups = value.groups
                totalGroupCount = value.totalAppGroupCount
                ensureSelectionValid()
                autoFormatForSelection()
                setStatus(language.text("rmx.hub.scan_done_format", filteredGroups.count.description, totalGroupCount.description), isError: false)
            }
        }
    }

    private func injectRule() {
        guard let group = selectedGroup else {
            setStatus(language.text("rmx.error.hub_no_group"), isError: true)
            return
        }
        let content = ruleContent
        let format = ruleFormat
        let name = RMXHubCore.sanitizeModuleName(moduleName.isEmpty ? "3106" : moduleName, maxLength: 50)
        isInjecting = true
        setStatus(language.text("rmx.hub.injecting"), isError: false)

        Task {
            let outcome: Result<RMXInjectedRule, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try RMXHubService.injectRule(
                        content: content,
                        fileBaseName: name,
                        format: format,
                        group: group
                    ))
                } catch {
                    return .failure(error)
                }
            }.value
            isInjecting = false
            injectedRules = RMXHubService.listInjectedRules()
            switch outcome {
            case .failure(let error):
                setStatus(describe(error), isError: true)
            case .success(let record):
                setStatus(language.text("rmx.hub.inject_success", record.fullPath), isError: false)
            }
        }
    }

    private func exportRuleFile() {
        let content = ruleContent
        let format = ruleFormat
        let name = moduleName.isEmpty ? "3106" : moduleName
        isInjecting = true
        Task {
            let outcome: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXHubService.exportRuleFileToShare(content: content, format: format, moduleName: name)) }
                catch { return .failure(error) }
            }.value
            isInjecting = false
            switch outcome {
            case .failure(let error):
                setStatus(describe(error), isError: true)
            case .success(let url):
                shareItems = [url]
                showShareSheet = true
            }
        }
    }

    private func removeRules(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        isRemovingRules = true
        Task {
            let outcome: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXHubService.removeInjectedRules(ids: ids)) }
                catch { return .failure(error) }
            }.value
            isRemovingRules = false
            injectedRules = RMXHubService.listInjectedRules()
            switch outcome {
            case .failure(let error):
                setStatus(describe(error), isError: true)
            case .success(let count):
                setStatus(language.text("rmx.hub.remove_done_format", count.description), isError: false)
            }
        }
    }

    private func exportBookmarks() {
        guard !isExportingBookmarks else { return }
        isExportingBookmarks = true
        setStatus(language.text("rmx.hub.bookmarks_exporting"), isError: false)
        Task {
            let outcome: Result<RMXBookmarkExportResult, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXHubService.exportSafariBookmarks()) }
                catch { return .failure(error) }
            }.value
            isExportingBookmarks = false
            switch outcome {
            case .failure(let error):
                setStatus(describe(error), isError: true)
            case .success(let result):
                bookmarkResult = result
                setStatus(language.text("rmx.hub.bookmarks_success_format", result.count.description), isError: false)
            }
        }
    }

    private func setStatus(_ text: String, isError: Bool) {
        statusText = text
        statusIsError = isError
    }

    private func describe(_ error: Error) -> String {
        if let hubError = error as? RMXHubError {
            let base = language.text(hubError.messageKey)
            if let detail = hubError.detailText, !detail.isEmpty {
                if language.hasText(detail) {
                    return base + "\n" + language.text(detail)
                }
                return base + "\n" + detail
            }
            return base
        }
        return language.errorText(error)
    }
}
