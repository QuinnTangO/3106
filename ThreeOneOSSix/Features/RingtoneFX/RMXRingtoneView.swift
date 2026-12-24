import SwiftUI
import UniformTypeIdentifiers

struct RMXRingtoneMakerView: View {
    @Environment(\.appLanguage) private var language

    @State private var stagedURL: URL?
    @State private var stagedSourceLabel = ""
    @State private var toneName = ""
    @State private var sourceDuration: Double = 0
    @State private var trimStart: Double = 0
    @State private var clipDuration: Double = 30

    @State private var showImporter = false
    @State private var isWorking = false
    @State private var statusText = ""
    @State private var statusIsError = false

    @State private var libraryItems: [RMXRingtoneLibraryItem] = []
    @State private var directoryReadable = false
    @State private var deleteTarget: RMXRingtoneLibraryItem?
    @State private var showDeleteAlert = false

    init() {}

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: language.text("rmx.tone.notice"),
                    systemImage: "music.note",
                    tint: .accentColor
                )
            }

            Section(header: Text(language.text("rmx.tone.source_section"))) {
                Button {
                    showImporter = true
                } label: {
                    FXRowLabel(
                        title: language.text("rmx.tone.import_button"),
                        subtitle: stagedSourceLabel.isEmpty
                            ? language.text("rmx.tone.import_subtitle")
                            : stagedSourceLabel,
                        systemImage: "square.and.arrow.down",
                        tint: .accentColor
                    )
                }
                .buttonStyle(.plain)

                if stagedURL != nil {
                    TextField(language.text("rmx.tone.name_placeholder"), text: $toneName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled(false)

                    if sourceDuration > 0 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(language.text("rmx.tone.start_label", formatSeconds(effectiveRange.start)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $trimStart, in: 0...maxStartSliderValue, step: 0.5)
                                .onChange(of: trimStart) { newValue in
                                    trimStart = newValue
                                    normalizeSliders()
                                }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(language.text("rmx.tone.duration_label", formatSeconds(effectiveRange.end - effectiveRange.start)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $clipDuration, in: 1...maxClipSliderValue, step: 0.5)
                                .onChange(of: clipDuration) { newValue in
                                    clipDuration = newValue
                                    normalizeSliders()
                                }
                        }

                        Text(language.text(
                            "rmx.tone.range_summary",
                            formatSeconds(effectiveRange.start),
                            formatSeconds(effectiveRange.end),
                            formatSeconds(effectiveRange.end - effectiveRange.start)
                        ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                        Button(language.text("rmx.tone.clear_source"), role: .destructive) {
                            clearStagedSource()
                        }
                        .font(.caption)
                        .disabled(isWorking)
                    }

                    Button {
                        Task { await installTapped() }
                    } label: {
                        HStack {
                            Spacer()
                            if isWorking {
                                ProgressView().padding(.trailing, 6)
                            }
                            Text(isWorking ? language.text("rmx.tone.installing") : language.text("rmx.tone.install_button"))
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                    }
                    .disabled(isWorking || stagedURL == nil)
                }
            }

            if !statusText.isEmpty {
                Section {
                    Text(statusText)
                        .font(.footnote)
                        .foregroundStyle(statusIsError ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                }
            }

            Section {
                if libraryItems.isEmpty {
                    Text(language.text("rmx.tone.empty_list"))
                        .foregroundStyle(.secondary)
                }
                ForEach(libraryItems) { item in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.displayName)
                                .font(.body.weight(.medium))
                            Text(item.fileName)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
                                Text(item.isManagedByRMX
                                     ? language.text("rmx.tone.managed_badge")
                                     : language.text("rmx.tone.external_badge"))
                                    .foregroundStyle(item.isManagedByRMX ? Color.green : Color.secondary)
                                if !item.existsOnDisk {
                                    Text(language.text("rmx.tone.missing_badge"))
                                        .foregroundStyle(Color.orange)
                                }
                            }
                            .font(.caption2)
                        }
                        Spacer()
                        if item.isManagedByRMX {
                            Button(role: .destructive) {
                                deleteTarget = item
                                showDeleteAlert = true
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .disabled(isWorking)
                        } else {
                            Image(systemName: "lock")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if !directoryReadable {
                    Text(language.text("rmx.tone.list_partial_note"))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            } header: {
                HStack {
                    Text(language.text("rmx.tone.installed_section"))
                    Spacer()
                    Button {
                        refreshLibrary()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isWorking)
                }
            }

            Section {
                FXNoticeCard(
                    text: language.text("rmx.tone.delete_safety_note"),
                    systemImage: "shield.checkerboard",
                    tint: .green
                )
            }
        }
        .navigationTitle(language.text("rmx.tone.nav_title"))
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [UTType.audio],
            allowsMultipleSelection: false
        ) { result in
            handleImporter(result)
        }
        .alert(language.text("rmx.tone.delete_confirm_title"), isPresented: $showDeleteAlert) {
            Button(language.text("rmx.common.cancel"), role: .cancel) {
                deleteTarget = nil
            }
            Button(language.text("rmx.tone.delete_action"), role: .destructive) {
                performDelete()
            }
        } message: {
            if let target = deleteTarget {
                Text(language.text("rmx.tone.delete_confirm_message", target.fileName))
            }
        }
        .onAppear {
            refreshLibrary()
        }
    }

    // MARK: - Derived trim values (<= 30s iOS custom ringtone cap, >= 1s interval)

    private var effectiveRange: (start: Double, end: Double) {
        let raw = RMXRingtoneCore.clampTrimRange(
            start: trimStart,
            duration: clipDuration,
            maxDuration: RMXRingtoneCore.defaultMaxDuration
        )
        guard sourceDuration > 0 else { return raw }
        let maxStart = max(0, sourceDuration - min(1.0, sourceDuration))
        let start = min(raw.start, maxStart)
        let span = min(raw.end - raw.start, max(0.05, sourceDuration - start))
        return (start, start + span)
    }

    private var maxStartSliderValue: Double {
        max(0.5, sourceDuration - 1.0)
    }

    private var maxClipSliderValue: Double {
        min(RMXRingtoneCore.defaultMaxDuration, max(1.0, sourceDuration - effectiveRange.start))
    }

    private func normalizeSliders() {
        let range = effectiveRange
        trimStart = range.start
        clipDuration = max(1.0, min(range.end - range.start, RMXRingtoneCore.defaultMaxDuration))
    }

    private func formatSeconds(_ value: Double) -> String {
        String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), max(0, value))
    }

    // MARK: - Actions

    private func handleImporter(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            setStatus(describe(error), isError: true)
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                isWorking = true
                setStatus(language.text("rmx.tone.importing"), isError: false)
                let outcome: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                    do { return .success(try RMXRingtoneService.stageImportedAudio(from: url)) }
                    catch { return .failure(error) }
                }.value

                isWorking = false
                switch outcome {
                case .failure(let error):
                    setStatus(describe(error), isError: true)
                case .success(let newURL):
                    if let previous = stagedURL {
                        RMXRingtoneService.discardStagedSource(previous)
                    }
                    stagedURL = newURL
                    let base = (url.lastPathComponent as NSString).deletingPathExtension
                    toneName = RMXRingtoneCore.sanitizeToneName(base)
                    trimStart = 0
                    clipDuration = 30
                    sourceDuration = await RMXRingtoneService.probeSourceDurationSeconds(at: newURL)
                    normalizeSliders()
                    stagedSourceLabel = url.lastPathComponent
                    setStatus(language.text("rmx.tone.source_ready"), isError: false)
                }
            }
        }
    }

    private func clearStagedSource() {
        if let url = stagedURL {
            RMXRingtoneService.discardStagedSource(url)
        }
        stagedURL = nil
        stagedSourceLabel = ""
        sourceDuration = 0
        trimStart = 0
        clipDuration = 30
        setStatus(language.text("rmx.tone.source_cleared"), isError: false)
    }

    private func installTapped() async {
        guard let source = stagedURL else { return }
        let name = toneName
        let range = effectiveRange
        isWorking = true
        setStatus(language.text("rmx.tone.installing"), isError: false)

        let outcome: Result<RMXRingtoneInstallResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let value = try await RMXRingtoneService.installRingtone(
                    sourceURL: source,
                    desiredName: name,
                    start: range.start,
                    duration: range.end - range.start
                )
                return .success(value)
            } catch {
                return .failure(error)
            }
        }.value

        isWorking = false
        switch outcome {
        case .failure(let error):
            setStatus(describe(error), isError: true)
        case .success(let result):
            refreshLibrary()
            let key = result.plistUpdated ? "rmx.tone.install_success" : "rmx.tone.install_success_no_plist"
            setStatus(language.text(key, result.displayName, result.fileName) + "\n" + language.text("rmx.tone.settings_hint"), isError: false)
        }
    }

    private func refreshLibrary() {
        Task {
            let library = await Task.detached(priority: .utility) {
                RMXRingtoneService.listInstalledTones()
            }.value
            libraryItems = library.items
            directoryReadable = library.directoryReadable
        }
    }

    private func performDelete() {
        guard let target = deleteTarget else { return }
        deleteTarget = nil
        guard target.isManagedByRMX else { return }
        isWorking = true
        Task {
            let outcome: Result<RMXRingtoneRemovalResult, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXRingtoneService.removeManagedTones([target.fileName])) }
                catch { return .failure(error) }
            }.value
            isWorking = false
            switch outcome {
            case .failure(let error):
                setStatus(describe(error), isError: true)
            case .success(let result):
                refreshLibrary()
                let key = result.plistUpdated ? "rmx.tone.delete_done" : "rmx.tone.delete_done_no_plist"
                setStatus(language.text(key, result.removedFileNames.count.description), isError: false)
            }
        }
    }

    private func setStatus(_ text: String, isError: Bool) {
        statusText = text
        statusIsError = isError
    }

    private func describe(_ error: Error) -> String {
        if let ringError = error as? RMXRingtoneError {
            let base = language.text(ringError.messageKey)
            if let detail = ringError.detailText, !detail.isEmpty {
                return base + "\n" + detail
            }
            return base
        }
        return language.errorText(error)
    }
}
