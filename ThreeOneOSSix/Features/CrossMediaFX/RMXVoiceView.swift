import SwiftUI

struct RMXVoiceMemosView: View {
    @Environment(\.appLanguage) private var language

    @State private var recordings: [RMXVoiceRecording] = []
    @State private var selectedIDs: Set<String> = []
    @State private var scannedRoots: [String] = []
    @State private var skippedRoots: [RMXSkippedVoiceRoot] = []

    @State private var cacheItems: [RMXModelCacheItem] = []
    @State private var isScanning = false
    @State private var isExporting = false
    @State private var isScanningCache = false

    @State private var statusText = ""
    @State private var statusIsError = false
    @State private var archiveURL: URL?
    @State private var showShareSheet = false
    @State private var shareItems: [URL] = []

    init() {}

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: language.text("rmx.voice.notice"),
                    systemImage: "waveform.circle",
                    tint: .accentColor
                )
            }

            // MARK: Recording library

            Section {
                HStack {
                    Button(language.text("rmx.voice.scan_recordings_button")) {
                        scanRecordings()
                    }
                    .disabled(isScanning || isExporting)
                    Spacer()
                    if isScanning {
                        ProgressView()
                    } else {
                        Text(language.text("rmx.voice.found_count_format", recordings.count.description))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !recordings.isEmpty {
                    HStack {
                        Button(language.text("rmx.voice.select_all")) {
                            selectedIDs = Set(recordings.map { $0.id })
                        }
                        .font(.caption.weight(.semibold))
                        Button(language.text("rmx.voice.deselect_all")) {
                            selectedIDs.removeAll()
                        }
                        .font(.caption.weight(.semibold))
                        Spacer()
                    }

                    ForEach(recordings) { rec in
                        Button {
                            toggleSelection(rec.id)
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: selectedIDs.contains(rec.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIDs.contains(rec.id) ? Color.accentColor : Color.secondary)
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rec.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text(rec.fileName)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(subtitleLine(for: rec))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    exportSelected()
                } label: {
                    HStack {
                        Spacer()
                        if isExporting { ProgressView().padding(.trailing, 6) }
                        Text(isExporting ? language.text("rmx.voice.exporting") : language.text("rmx.voice.export_zip_button"))
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(selectedIDs.isEmpty || isExporting || isScanning)

                if let archiveURL {
                    ShareLink(item: archiveURL) {
                        Label(language.text("rmx.voice.share_last_zip"), systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text(language.text("rmx.voice.library_section"))
            }

            // MARK: Scanned / skipped roots diagnostics

            if !scannedRoots.isEmpty || !skippedRoots.isEmpty {
                Section {
                    if !skippedRoots.isEmpty {
                        FXNoticeCard(
                            text: language.text("rmx.voice.skipped_warning", skippedRoots.count.description),
                            systemImage: "exclamationmark.triangle",
                            tint: .orange
                        )
                        ForEach(skippedRoots) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.path)
                                    .font(.caption2.monospaced())
                                Text(localizedReason(item.reason))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !scannedRoots.isEmpty {
                        DisclosureGroup(language.text("rmx.voice.scanned_roots_disclosure", scannedRoots.count.description)) {
                            ForEach(scannedRoots, id: \.self) { path in
                                Text(path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                } header: {
                    Text(language.text("rmx.voice.roots_section"))
                }
            }

            // MARK: AI model cache inspection

            Section {
                HStack {
                    Button(language.text("rmx.voice.scan_cache_button")) {
                        scanCaches()
                    }
                    .disabled(isScanningCache)
                    Spacer()
                    if isScanningCache { ProgressView() }
                    Text(language.text("rmx.voice.backend_format", SandboxAccess.backend.displayName))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if cacheItems.contains(where: { !$0.accessible }) {
                    FXNoticeCard(
                        text: language.text(SandboxAccess.backend == .hotd0g
                                            ? "rmx.voice.cache_partial_hotd0g_notice"
                                            : "rmx.voice.cache_partial_notice"),
                        systemImage: "info.circle",
                        tint: .orange
                    )
                }

                if cacheItems.isEmpty && !isScanningCache {
                    Text(language.text("rmx.voice.cache_empty_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ForEach(cacheItems) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(language.text(item.titleKey))
                            .font(.body.weight(.medium))
                        Text(item.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if item.accessible {
                            Text(language.text(
                                "rmx.voice.cache_stats_format",
                                RMXVoiceCore.formatByteSize(item.totalBytes),
                                item.fileCount.description
                            ))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        }
                        Text(language.text(item.noteKey))
                            .font(.caption2)
                            .foregroundStyle(item.accessible ? Color.secondary : Color.orange)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(language.text("rmx.voice.cache_section"))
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
        .navigationTitle(language.text("rmx.voice.nav_title"))
        .sheet(isPresented: $showShareSheet) {
            RMXActivityShareSheet(items: shareItems)
        }
        .onAppear {
            if cacheItems.isEmpty && !isScanningCache {
                scanCaches()
            }
            if recordings.isEmpty && !isScanning {
                scanRecordings()
            }
        }
    }

    // MARK: - Helpers

    private var selectedRecordings: [RMXVoiceRecording] {
        recordings.filter { selectedIDs.contains($0.id) }
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func subtitleLine(for rec: RMXVoiceRecording) -> String {
        let size = RMXVoiceCore.formatByteSize(rec.byteCount)
        if let dur = rec.durationSeconds, dur > 0 {
            return "\(formatDuration(dur)) · \(size)"
        }
        return size
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    private func localizedReason(_ reason: String) -> String {
        language.hasText(reason) ? language.text(reason) : reason
    }

    // MARK: - Actions

    private func scanRecordings() {
        guard !isScanning else { return }
        isScanning = true
        setStatus(language.text("rmx.voice.scanning"), isError: false)
        Task {
            let outcome: Result<RMXVoiceScanResult, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXVoiceService.scanRecordings()) }
                catch { return .failure(error) }
            }.value
            isScanning = false
            switch outcome {
            case .failure(let error):
                // Hard abort (e.g. XPC 4097): keep any previous data rather than presenting an empty library.
                setStatus(describe(error), isError: true)
            case .success(let result):
                recordings = result.recordings
                scannedRoots = result.scannedRoots
                skippedRoots = result.skippedRoots
                selectedIDs = selectedIDs.intersection(Set(result.recordings.map { $0.id }))
                setStatus(language.text("rmx.voice.scan_done_summary", result.recordings.count.description), isError: false)
            }
        }
    }

    private func exportSelected() {
        let list = selectedRecordings
        guard !list.isEmpty else {
            setStatus(language.text("rmx.error.voice_no_selection"), isError: true)
            return
        }
        isExporting = true
        setStatus(language.text("rmx.voice.exporting"), isError: false)
        Task {
            let outcome: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try RMXVoiceService.exportRecordingsZIP(list)) }
                catch { return .failure(error) }
            }.value
            isExporting = false
            switch outcome {
            case .failure(let error):
                setStatus(describe(error), isError: true)
            case .success(let url):
                archiveURL = url
                let sizeNumber = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)
                let byteCount = sizeNumber?.int64Value ?? 0
                setStatus(language.text("rmx.voice.export_done_format", RMXVoiceCore.formatByteSize(byteCount)), isError: false)
                shareItems = [url]
                showShareSheet = true
            }
        }
    }

    private func scanCaches() {
        guard !isScanningCache else { return }
        isScanningCache = true
        Task {
            let items = await Task.detached(priority: .utility) {
                RMXVoiceService.scanModelCaches()
            }.value
            cacheItems = items
            isScanningCache = false
        }
    }

    private func setStatus(_ text: String, isError: Bool) {
        statusText = text
        statusIsError = isError
    }

    private func describe(_ error: Error) -> String {
        if let voiceError = error as? RMXVoiceError {
            let base = language.text(voiceError.messageKey)
            if let detail = voiceError.detailText, !detail.isEmpty {
                return base + "\n" + detail
            }
            return base
        }
        return language.errorText(error)
    }
}
