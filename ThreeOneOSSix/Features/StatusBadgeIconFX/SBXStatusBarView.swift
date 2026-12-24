import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SBXActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct SBXStatusPreviewBar: View {
    @Environment(\.appLanguage) private var language
    let config: SBXStatusConfig

    private var clockText: String {
        if config.timeOn, !config.time.isEmpty { return config.time }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date())
    }

    private var carrierText: String {
        if config.carrierOn, !config.carrier.isEmpty { return config.carrier }
        if config.secondaryCarrierOn, !config.secondaryCarrier.isEmpty { return config.secondaryCarrier }
        return "5G"
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(carrierText)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 130, alignment: .leading)
                if config.networkTypeOn {
                    Text(SBXStatusCore.cellularTypeLabel(for: config.cellularType))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(clockText)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                Spacer(minLength: 8)
                cellularBars
                Image(systemName: "wifi")
                    .font(.system(size: 13, weight: .semibold))
                    .opacity(config.wifiOn && config.wifiBars == 0 ? 0.25 : 1)
                batteryView
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if config.hasHiddenIcons {
                Text(language.text("sbx.status.previewHiddenCount", String(hiddenIconCount)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hiddenIconCount: Int {
        [config.hideVPN, config.hideLocation, config.hideRotationLock, config.hideAlarm,
         config.hideRingerSilence, config.hideQuietMode, config.hideBluetooth].filter { $0 }.count
    }

    private var cellularBars: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill((config.gsmOn ? config.gsmBars : 4) > index ? Color.white : Color.white.opacity(0.28))
                    .frame(width: 3, height: CGFloat(5 + index * 2))
            }
        }
        .frame(height: 11)
    }

    private var batteryView: some View {
        HStack(spacing: 3) {
            if config.batteryOn {
                Text("\(config.battery)%")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
            }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.8), lineWidth: 1)
                    .frame(width: 23, height: 11)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.white)
                    .frame(width: CGFloat(Double(config.batteryOn ? config.battery : 85) / 100.0 * 19), height: 7)
                    .padding(.leading, 2)
            }
        }
    }
}

struct SBXStatusBarView: View {
    @Environment(\.appLanguage) private var language

    @State private var config: SBXStatusConfig
    @State private var customPresets: [SBXStatusPreset] = []
    @State private var statusMessage: String?
    @State private var isErrorMessage = false
    @State private var isBusy = false
    @State private var canOfferRespring = false
    @State private var showRebootNotice = false
    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""
    @State private var exportURL: URL?
    @State private var showExporter = false
    @State private var showImporter = false

    init() {
        _config = State(initialValue: SBXStatusStore.shared.loadDraft() ?? SBXStatusConfig())
    }

    private var usesArchive: Bool { SBXStatusStore.usesArchiveFormat }

    private var validationKey: String? { SBXStatusCore.validationError(for: config) }

    var body: some View {
        List {
            Section {
                SBXStatusPreviewBar(config: config)
                    .listRowBackground(Color.clear)
            }

            Section {
                if let validationKey {
                    Text(language.text(validationKey))
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                actionButtons
                if canOfferRespring {
                    RespringButton()
                }
                if showRebootNotice {
                    FXNoticeCard(
                        text: language.text("sbx.status.rebootNotice"),
                        systemImage: "power",
                        tint: .orange
                    )
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(isErrorMessage ? Color.red : Color.secondary)
                }
            } footer: {
                Text(usesArchive ? language.text("sbx.status.modeArchive") : language.text("sbx.status.modeClassic"))
            }

            Section(language.text("sbx.status.presets")) {
                Menu {
                    ForEach(SBXStatusCore.builtinPresets) { preset in
                        Button(preset.name) { applyPreset(preset) }
                    }
                    if !customPresets.isEmpty {
                        Divider()
                        ForEach(customPresets) { preset in
                            Menu(preset.name) {
                                Button(language.text("sbx.status.loadPreset")) { applyPreset(preset) }
                                Button(language.text("sbx.status.exportPreset")) { exportPreset(preset) }
                                Button(language.text("sbx.common.delete"), role: .destructive) {
                                    SBXStatusStore.shared.deleteCustomPreset(id: preset.id)
                                    customPresets = SBXStatusStore.shared.loadCustomPresets()
                                }
                            }
                        }
                    }
                } label: {
                    FXRowLabel(
                        title: language.text("sbx.status.choosePreset"),
                        systemImage: "square.stack.3d.up",
                        tint: .accentColor
                    )
                }

                Button {
                    newPresetName = ""
                    showSavePresetAlert = true
                } label: {
                    Label(language.text("sbx.status.savePreset"), systemImage: "plus.square.on.square")
                }

                Button { exportPreset(SBXStatusPreset(name: "3106-StatusPreset", config: config)) } label: {
                    Label(language.text("sbx.status.exportCurrent"), systemImage: "square.and.arrow.up")
                }

                Button { showImporter = true } label: {
                    Label(language.text("sbx.status.importPreset"), systemImage: "square.and.arrow.down")
                }
            }

            Section(language.text("sbx.status.carrierSection")) {
                FXCapsuleToggle(
                    title: language.text("sbx.status.carrierName"),
                    isOn: config.carrierOn,
                    onChange: { config.carrierOn = $0 }
                )
                if config.carrierOn {
                    TextField(language.text("sbx.status.carrierText"), text: $config.carrier)
                        .textInputAutocapitalization(.never)
                }

                FXCapsuleToggle(
                    title: language.text("sbx.status.secondaryCarrier"),
                    isOn: config.secondaryCarrierOn,
                    onChange: { config.secondaryCarrierOn = $0 }
                )
                if config.secondaryCarrierOn {
                    TextField(language.text("sbx.status.carrierText"), text: $config.secondaryCarrier)
                        .textInputAutocapitalization(.never)
                }

                FXCapsuleToggle(
                    title: language.text("sbx.status.networkType"),
                    subtitle: language.text("sbx.status.archiveOnlyHint"),
                    systemImage: "antenna.radiowaves.left.and.right",
                    isOn: config.networkTypeOn,
                    onChange: { config.networkTypeOn = $0 }
                )
                if config.networkTypeOn {
                    Picker(language.text("sbx.status.networkType"), selection: $config.cellularType) {
                        ForEach(SBXStatusCore.cellularTypeOptions, id: \.value) { option in
                            Text(option.label).tag(option.value)
                        }
                    }
                }
            }

            Section(language.text("sbx.status.signalSection")) {
                FXCapsuleToggle(
                    title: language.text("sbx.status.gsmBars"),
                    isOn: config.gsmOn,
                    onChange: { config.gsmOn = $0 }
                )
                if config.gsmOn {
                    HStack {
                        Slider(value: Binding(
                            get: { Double(config.gsmBars) },
                            set: { config.gsmBars = Int($0) }
                        ), in: 0...4, step: 1)
                        Text("\(config.gsmBars)").monospacedDigit().frame(width: 24)
                    }
                }

                FXCapsuleToggle(
                    title: language.text("sbx.status.secondaryGsmBars"),
                    isOn: config.secondaryGsmOn,
                    onChange: { config.secondaryGsmOn = $0 }
                )
                if config.secondaryGsmOn {
                    HStack {
                        Slider(value: Binding(
                            get: { Double(config.secondaryGsmBars) },
                            set: { config.secondaryGsmBars = Int($0) }
                        ), in: 0...4, step: 1)
                        Text("\(config.secondaryGsmBars)").monospacedDigit().frame(width: 24)
                    }
                }

                FXCapsuleToggle(
                    title: language.text("sbx.status.wifiBars"),
                    isOn: config.wifiOn,
                    onChange: { config.wifiOn = $0 }
                )
                if config.wifiOn {
                    HStack {
                        Slider(value: Binding(
                            get: { Double(config.wifiBars) },
                            set: { config.wifiBars = Int($0) }
                        ), in: 0...3, step: 1)
                        Text("\(config.wifiBars)").monospacedDigit().frame(width: 24)
                    }
                }

                FXCapsuleToggle(
                    title: language.text("sbx.status.clockText"),
                    isOn: config.timeOn,
                    onChange: { config.timeOn = $0 }
                )
                if config.timeOn {
                    TextField(language.text("sbx.status.clockPlaceholder"), text: $config.time)
                        .textInputAutocapitalization(.never)
                }

                FXCapsuleToggle(
                    title: language.text("sbx.status.batteryPercent"),
                    isOn: config.batteryOn,
                    onChange: { config.batteryOn = $0 }
                )
                if config.batteryOn {
                    HStack {
                        Slider(value: Binding(
                            get: { Double(config.battery) },
                            set: { config.battery = Int($0) }
                        ), in: 0...100, step: 1)
                        Text("\(config.battery)%").monospacedDigit().frame(width: 44)
                    }
                }
            }

            Section {
                FXCapsuleToggle(title: language.text("sbx.status.hideVPN"), systemImage: "lock.circle", isOn: config.hideVPN, onChange: { config.hideVPN = $0 })
                FXCapsuleToggle(title: language.text("sbx.status.hideLocation"), systemImage: "location", isOn: config.hideLocation, onChange: { config.hideLocation = $0 })
                FXCapsuleToggle(title: language.text("sbx.status.hideRotationLock"), systemImage: "arrow.clockwise", isOn: config.hideRotationLock, onChange: { config.hideRotationLock = $0 })
                FXCapsuleToggle(title: language.text("sbx.status.hideAlarm"), systemImage: "alarm", isOn: config.hideAlarm, onChange: { config.hideAlarm = $0 })
                FXCapsuleToggle(title: language.text("sbx.status.hideSilent"), systemImage: "bell.slash", isOn: config.hideRingerSilence, onChange: { config.hideRingerSilence = $0 })
                FXCapsuleToggle(title: language.text("sbx.status.hideFocus"), systemImage: "moon", isOn: config.hideQuietMode, onChange: { config.hideQuietMode = $0 })
                FXCapsuleToggle(title: language.text("sbx.status.hideBluetooth"), systemImage: "antenna.radiowaves.left.and.right", isOn: config.hideBluetooth, onChange: { config.hideBluetooth = $0 })
            } header: {
                Text(language.text("sbx.status.hiddenIconsSection"))
            } footer: {
                Text(language.text("sbx.status.archiveOnlyHint"))
            }

            if config.hasHiddenIcons || usesArchive {
                Section {
                    FXNoticeCard(
                        text: language.text("sbx.status.systemStatusWarning"),
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .orange
                    )
                    .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle(language.text("sbx.status.title"))
        .disabled(isBusy)
        .onAppear {
            customPresets = SBXStatusStore.shared.loadCustomPresets()
            if let index = SBXStatusStore.shared.loadIndex() {
                canOfferRespring = !index.appliedUsesArchive && index.appliedConfig != nil
            }
        }
        .alert(language.text("sbx.status.savePreset"), isPresented: $showSavePresetAlert) {
            TextField(language.text("sbx.status.presetName"), text: $newPresetName)
            Button(language.text("sbx.common.cancel"), role: .cancel) {}
            Button(language.text("sbx.common.save")) { saveCurrentPreset() }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    let preset = try SBXStatusStore.shared.importPresetJSON(data)
                    config = preset.config
                    showMessage(language.text("sbx.status.presetImported"), isError: false)
                } catch {
                    showMessage(language.errorText(error), isError: true)
                }
            case .failure(let error):
                showMessage(language.errorText(error), isError: true)
            }
        }
        .sheet(isPresented: $showExporter) {
            if let exportURL {
                SBXActivityView(activityItems: [exportURL])
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 12) {
            Button {
                performApply()
            } label: {
                Label(language.text("sbx.status.apply"), systemImage: "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isBusy || validationKey != nil)

            Button(role: .destructive) {
                performRestore()
            } label: {
                Label(language.text("sbx.status.restore"), systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        }
        .padding(.vertical, 2)
    }

    private func applyPreset(_ preset: SBXStatusPreset) {
        config = preset.config
        statusMessage = nil
    }

    private func saveCurrentPreset() {
        do {
            try SBXStatusStore.shared.saveCustomPreset(name: newPresetName, config: config)
            customPresets = SBXStatusStore.shared.loadCustomPresets()
            showMessage(language.text("sbx.status.presetSaved"), isError: false)
        } catch {
            showMessage(language.errorText(error), isError: true)
        }
    }

    private func exportPreset(_ preset: SBXStatusPreset) {
        do {
            let data = try SBXStatusStore.shared.presetJSONData(preset)
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("3106-status-preset.json")
            try data.write(to: temp, options: .atomic)
            exportURL = temp
            showExporter = true
        } catch {
            showMessage(language.errorText(error), isError: true)
        }
    }

    private func performApply() {
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try SBXStatusStore.shared.apply(config: config)
            showRebootNotice = outcome.usedArchive && outcome.hasHiddenIcons
            canOfferRespring = !outcome.usedArchive
            showMessage(language.text("sbx.status.applySuccess"), isError: false)
        } catch {
            canOfferRespring = false
            showMessage(language.errorText(error), isError: true)
        }
    }

    private func performRestore() {
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try SBXStatusStore.shared.restore()
            config = SBXStatusConfig()
            canOfferRespring = false
            showRebootNotice = outcome.needsFullReboot
            showMessage(language.text("sbx.status.restoreSuccess"), isError: false)
        } catch {
            showMessage(language.errorText(error), isError: true)
        }
    }

    private func showMessage(_ text: String, isError: Bool) {
        statusMessage = text
        isErrorMessage = isError
    }
}
