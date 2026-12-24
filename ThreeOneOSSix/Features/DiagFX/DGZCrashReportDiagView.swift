import SwiftUI

struct DGZCrashReportDiagView: View {
    @Environment(\.appLanguage) private var language
    @State private var scanResult: DGZCrashScanResult?
    @State private var isScanning = false
    @State private var selectedFilter: DGZCrashFilter = .all
    @State private var searchText = ""

    init() {}

    private var items: [DGZCrashFileItem] { scanResult?.items ?? [] }

    private var panicCount: Int {
        items.filter { $0.report.category == .kernelPanic }.count
    }

    private var filteredItems: [DGZCrashFileItem] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard selectedFilter.matches(item.report.category) else { return false }
            if trimmed.isEmpty { return true }
            return item.fileName.localizedCaseInsensitiveContains(trimmed)
                || item.report.name.localizedCaseInsensitiveContains(trimmed)
                || item.report.bugType.localizedCaseInsensitiveContains(trimmed)
                || item.report.reasonText.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        Group {
            List {
                guideSection
                filterSection
                sourceSection
                reportSection
            }
            .navigationTitle(language.text("dgz.crash.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isScanning)
                    .accessibilityLabel(language.text("dgz.common.rescan"))
                }
            }
            .task {
                if scanResult == nil { refresh() }
            }
        }
    }

    private var guideSection: some View {
        Section {
            FXNoticeCard(
                text: language.text("dgz.crash.reboot_guide"),
                systemImage: "bolt.trianglebadge.exclamationmark.fill",
                tint: .orange
            )
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(language.text("dgz.crash.panic_count_label"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(panicCount)")
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(panicCount > 0 ? Color.red : Color.secondary)
                }
                Spacer()
                Button {
                    selectedFilter = .kernelPanic
                } label: {
                    Text(language.text("dgz.crash.show_panics"))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Button {
                    refresh()
                } label: {
                    Text(language.text("dgz.common.rescan"))
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(isScanning)
            }
            if isScanning {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(language.text("dgz.crash.scanning"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if scanResult?.xpcInterrupted == true {
                FXNoticeCard(
                    text: language.text("sandbox.error.xpc_interrupted_4097"),
                    systemImage: "exclamationmark.octagon.fill",
                    tint: .red
                )
            }
        }
    }

    private var filterSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DGZCrashFilter.allCases) { f in
                        let active = selectedFilter == f
                        Button {
                            selectedFilter = f
                        } label: {
                            Text(language.text(f.titleKey))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(active ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(active ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            TextField(language.text("dgz.crash.search_prompt"), text: $searchText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled(true)
        }
    }

    @ViewBuilder
    private var sourceSection: some View {
        if let sources = scanResult?.sources, !sources.isEmpty {
            Section(header: Text(language.text("dgz.crash.sources_header"))) {
                ForEach(sources) { src in
                    if src.accessible {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.caption)
                            Text(src.path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text("\(src.count)")
                                .font(.caption2.monospacedDigit())
                        }
                    } else {
                        HStack {
                            Image(systemName: "lock.slash")
                                .foregroundStyle(.gray)
                                .font(.caption)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(language.text("dgz.common.channel_unavailable"))
                                    .font(.caption)
                                    .foregroundStyle(.gray)
                                Text(src.path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
            }
        }
    }

    private var reportSection: some View {
        Section(header: Text("\(language.text("dgz.crash.list_header")) (\(filteredItems.count))")) {
            if filteredItems.isEmpty, !isScanning {
                Text(scanResult == nil || scanResult?.sources.contains(where: { $0.accessible }) == true
                     ? language.text("dgz.crash.empty_list")
                     : language.text("dgz.common.channel_unavailable"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredItems) { item in
                    NavigationLink {
                        DGZCrashDetailView(item: item)
                    } label: {
                        DGZCrashRowLabel(item: item, language: language)
                    }
                }
            }
        }
    }

    private func refresh() {
        guard !isScanning else { return }
        isScanning = true
        Task {
            let res = await DGZCrashService.scanReports()
            scanResult = res
            isScanning = false
        }
    }
}

private struct DGZCrashRowLabel: View {
    let item: DGZCrashFileItem
    let language: AppLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(item.report.name.isEmpty ? item.fileName : item.report.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text(language.text(item.report.category.titleKey))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.15), in: Capsule())
                    .foregroundStyle(tint)
            }
            Text(summaryText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(timeLine)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }

    private var tint: Color {
        switch item.report.category {
        case .kernelPanic: return .red
        case .jetsam: return .orange
        case .appCrash: return .pink
        case .other: return .gray
        }
    }

    private var summaryText: String {
        if !item.report.reasonText.isEmpty { return item.report.reasonText }
        if !item.report.terminationReason.isEmpty { return item.report.terminationReason }
        if !item.report.exceptionSummary.isEmpty { return item.report.exceptionSummary }
        return language.text("dgz.crash.no_summary")
    }

    private var timeLine: String {
        let ts = item.report.timestamp.isEmpty ? nil : item.report.timestamp
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let mod = df.string(from: item.modifiedDate)
        return "\(ts ?? mod) · bug_type \(item.report.bugType.isEmpty ? "?" : item.report.bugType)"
    }
}

struct DGZCrashDetailView: View {
    @Environment(\.appLanguage) private var language
    let item: DGZCrashFileItem

    @State private var fullText: String?
    @State private var isLoadingRaw = true
    @State private var showRaw = false

    var body: some View {
        List {
            Section {
                HStack {
                    Text(language.text(item.report.category.titleKey))
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(categoryColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(categoryColor)
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(header: Text(language.text("dgz.crash.detail_fields"))) {
                fieldRow(language.text("dgz.crash.field_name"), value: item.report.name)
                fieldRow("bug_type", value: item.report.bugType)
                fieldRow(language.text("dgz.crash.field_time"), value: item.report.timestamp)
                fieldRow(language.text("dgz.crash.field_os"), value: item.report.osVersion)
                fieldRow(language.text("dgz.crash.field_file"), value: item.fileName)
            }

            Section(header: Text(language.text("dgz.crash.detail_reasons"))) {
                fieldRow(language.text("dgz.crash.field_reason"), value: item.report.reasonText)
                fieldRow(language.text("dgz.crash.field_termination"), value: item.report.terminationReason)
                fieldRow(language.text("dgz.crash.field_exception"), value: item.report.exceptionSummary)
                fieldRow(language.text("dgz.crash.field_codes"), value: item.report.exceptionCodes)
            }

            Section(header: Text(language.text("dgz.crash.detail_frames"))) {
                if item.report.topFrames.isEmpty {
                    Text(language.text("dgz.crash.no_frames"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(item.report.topFrames.enumerated()), id: \.offset) { pair in
                        Text("\(pair.offset + 1). \(pair.element)")
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }

            Section {
                Button(showRaw ? language.text("dgz.crash.hide_raw") : language.text("dgz.crash.show_raw")) {
                    showRaw.toggle()
                }
                if showRaw {
                    if isLoadingRaw {
                        HStack {
                            ProgressView()
                            Text(language.text("dgz.crash.loading_raw"))
                                .font(.footnote)
                        }
                    } else {
                        ScrollView {
                            Text(fullText ?? language.text("dgz.crash.raw_unavailable"))
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 420)
                    }
                }
            }
        }
        .navigationTitle(item.report.name.isEmpty ? item.fileName : item.report.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareLink(item: exportText) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .task {
            isLoadingRaw = true
            fullText = await DGZCrashService.loadFullText(for: item)
            isLoadingRaw = false
        }
    }

    private var categoryColor: Color {
        switch item.report.category {
        case .kernelPanic: return .red
        case .jetsam: return .orange
        case .appCrash: return .pink
        case .other: return .gray
        }
    }

    private func fieldRow(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(.footnote)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private var exportText: String {
        if let fullText, !fullText.isEmpty { return fullText }
        return "name=\(item.report.name)\nbug_type=\(item.report.bugType)\ntimestamp=\(item.report.timestamp)\nreason=\(item.report.reasonText)\n" + item.report.topFrames.joined(separator: "\n")
    }
}
