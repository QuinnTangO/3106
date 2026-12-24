import SwiftUI

private enum DGZAISheetTarget: Identifiable {
    case region
    var id: String { "region" }
}

struct DGZAppleIntelligenceDiagView: View {
    @Environment(\.appLanguage) private var language
    @State private var snapshot: DGZAIObservationSnapshot?
    @State private var isLoading = true
    @State private var networkResult: DGZAINetworkProbeResult?
    @State private var isProbingNetwork = false
    @State private var activeSheet: DGZAISheetTarget?
    @State private var isRespringing = false

    init() {}

    private var mergedObservations: [String: Bool?] {
        var obs = snapshot?.observations ?? [:]
        if let net = networkResult {
            obs["gcc_probed"] = net.gccProbed
            obs["tls_guzzoni_ok"] = net.tlsGuzzoniOK
            obs["tls_mask_api_ok"] = net.tlsMaskAPIOK
        }
        return obs
    }

    private var mergedValues: [String: String] {
        var vals = snapshot?.values ?? [:]
        if let net = networkResult {
            vals["gcc_country"] = net.gccCountry
        }
        return vals
    }

    private var channels: [DGZAIChannelResult] {
        DGZAICore.evaluate(observations: mergedObservations, values: mergedValues)
    }

    private var summary: DGZAISummary {
        DGZAICore.summarize(channels)
    }

    var body: some View {
        Group {
            List {
                introSection
                if snapshot?.xpcInterrupted == true {
                    Section {
                        FXNoticeCard(
                            text: language.text("sandbox.error.xpc_interrupted_4097"),
                            systemImage: "exclamationmark.octagon.fill",
                            tint: .red
                        )
                        .listRowBackground(Color.clear)
                    }
                }
                summarySection
                ForEach(channels) { channel in
                    channelSection(channel)
                }
            }
            .navigationTitle(language.text("dgz.ai.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareLink(item: exportReportText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(language.text("dgz.common.export_report"))
                }
            }
            .task {
                if snapshot == nil { runLocal() }
            }
            .sheet(item: $activeSheet) { target in
                switch target {
                case .region:
                    NavigationStack { GestaltRegionView() }
                }
            }
            .fullScreenCover(isPresented: $isRespringing) {
                RespringHTMLView()
                    .ignoresSafeArea()
                    .opacity(0.02)
                    .contentShape(Rectangle())
                    .onTapGesture { isRespringing = false }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                            isRespringing = false
                        }
                    }
            }
        }
    }

    private var introSection: some View {
        Section {
            FXNoticeCard(
                text: language.text("dgz.ai.intro_card"),
                systemImage: "brain.head.profile",
                tint: .indigo
            )
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            HStack {
                Text(language.text("dgz.common.backend"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(SandboxAccess.backend.displayName)
                    .font(.footnote.monospaced())
            }
        }
    }

    private var summarySection: some View {
        Section(header: Text(language.text("dgz.ai.summary.header"))) {
            HStack(spacing: 10) {
                statusBadge(summary.overallStatus)
                VStack(alignment: .leading, spacing: 3) {
                    Text(language.text("dgz.ai.summary.overall_label"))
                        .font(.subheadline.weight(.medium))
                    Text(summaryDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)

            HStack(spacing: 10) {
                Button {
                    runLocal()
                } label: {
                    Label(language.text("dgz.common.rescan"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(isLoading)

                if isLoading {
                    ProgressView()
                        .padding(.leading, 4)
                }

                Spacer()

                ShareLink(item: exportReportText) {
                    Label(language.text("dgz.common.export_report"), systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
            }

            if !mergedValues.isEmpty {
                let kv = mergedValues.sorted { $0.key < $1.key }
                ForEach(kv, id: \.key) { pair in
                    HStack {
                        Text(displayValueLabel(pair.key))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(pair.value)
                            .font(.caption.monospaced())
                    }
                }
            }
        }
    }

    private func channelSection(_ channel: DGZAIChannelResult) -> some View {
        Section {
            HStack {
                Text(language.text(channel.id.titleKey))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                statusBadge(channel.status)
            }
            Text(language.text(channel.id.subtitleKey))
                .font(.caption2)
                .foregroundStyle(.secondary)

            ForEach(channel.items) { item in
                itemRow(item)
            }

            if channel.id == .network {
                Button {
                    runNetworkProbe()
                } label: {
                    HStack {
                        Label(language.text("dgz.ai.action.run_probe"), systemImage: "network")
                        if isProbingNetwork {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isProbingNetwork)
            }
        }
    }

    private func itemRow(_ item: DGZAIItemResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: iconName(for: item.status))
                    .foregroundStyle(itemTint(item))
                Text(language.text(item.titleKey))
                    .font(.body.weight(.medium))
                Spacer()
                statusBadge(item.status, tintOverride: item.detailKey == "dgz.common.channel_unavailable" ? .gray : nil)
            }
            Text(resolveText(key: item.detailKey, args: item.detailArgs))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if item.action != .none {
                actionButton(item.action)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func actionButton(_ action: DGZAIAction) -> some View {
        switch action {
        case .none:
            EmptyView()
        case .openRegionSettings:
            Button(language.text("dgz.ai.action.open_region")) {
                activeSheet = .region
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.bordered)
        case .openSystemSettings:
            Button(language.text("dgz.ai.action.open_settings")) {
                openAppSettings()
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.bordered)
        case .runNetworkProbe:
            Button(language.text("dgz.ai.action.run_probe")) {
                runNetworkProbe()
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.bordered)
            .disabled(isProbingNetwork)
        case .retryGrant:
            Button(language.text("dgz.ai.action.retry")) {
                runLocal()
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.bordered)
        case .respring:
            Button(language.text("dgz.ai.action.respring")) {
                isRespringing = true
            }
            .font(.footnote.weight(.medium))
            .buttonStyle(.bordered)
        }
    }

    private func statusBadge(_ status: DGZAICheckStatus, tintOverride: Color? = nil) -> some View {
        let tint = tintOverride ?? color(for: status)
        return Text(language.text("dgz.status." + status.rawValue))
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }

    private func itemTint(_ item: DGZAIItemResult) -> Color {
        item.detailKey == "dgz.common.channel_unavailable" ? .gray : color(for: item.status)
    }

    private func color(for status: DGZAICheckStatus) -> Color {
        switch status {
        case .pass: return .green
        case .warn: return .orange
        case .fail: return .red
        case .unknown: return .gray
        }
    }

    private func iconName(for status: DGZAICheckStatus) -> String {
        switch status {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        case .unknown: return "circle.dashed"
        }
    }

    private var summaryDescription: String {
        if let blockerID = summary.primaryBlockerItemID,
           let item = channels.flatMap(\.items).first(where: { $0.id == blockerID }) {
            return language.text("dgz.ai.summary.blocker_prefix") + " " + language.text(item.titleKey) + "（" + resolveText(key: item.detailKey, args: item.detailArgs) + "）"
        }
        if summary.overallStatus == .pass {
            return language.text("dgz.ai.summary.all_pass")
        }
        return language.text("dgz.ai.summary.no_blocker")
    }

    private func resolveText(key: String, args: [String]) -> String {
        if args.isEmpty { return language.text(key) }
        return language.text(key, arguments: args)
    }

    private func displayValueLabel(_ key: String) -> String {
        switch key {
        case "region_code": return "RegionCode"
        case "locale_region": return "Locale Region"
        case "product_type": return "ProductType"
        case "free_gb": return language.text("dgz.ai.value.free_gb") + " (GB)"
        case "gcc_country": return "gspe1 gcc"
        default: return key
        }
    }

    private var exportReportText: String {
        var lines: [String] = []
        lines.append(language.text("dgz.ai.title") + " — 3106 DGZ")
        lines.append("Date: \(Date())")
        lines.append("OS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("Backend: \(SandboxAccess.backend.displayName)")
        lines.append("")
        for ch in channels {
            lines.append("[" + language.text(ch.id.titleKey) + "] " + language.text("dgz.status." + ch.status.rawValue))
            for item in ch.items {
                let detail = resolveText(key: item.detailKey, args: item.detailArgs)
                lines.append("- \(language.text(item.titleKey)) [\(item.status.rawValue.uppercased())]: \(detail)")
            }
            lines.append("")
        }
        lines.append("Values: \(mergedValues.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", "))")
        return lines.joined(separator: "\n")
    }

    private func runLocal() {
        isLoading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                DGZAIService.collectLocal()
            }.value
            snapshot = result
            isLoading = false
        }
    }

    private func runNetworkProbe() {
        guard !isProbingNetwork else { return }
        isProbingNetwork = true
        Task {
            let result = await DGZAIService.probeNetwork()
            networkResult = result
            isProbingNetwork = false
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }
}
