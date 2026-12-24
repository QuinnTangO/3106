import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

enum SBXIconRenderer {
    static func renderSquarePNG(image: UIImage, zoom: Double, panX: Double, panY: Double,
                                canvasSide: Double, outputSide: CGFloat = 180) -> Data? {
        let rect = SBXWebClipCore.destinationDrawRect(
            imageWidth: image.size.width,
            imageHeight: image.size.height,
            zoom: zoom, panX: panX, panY: panY,
            canvasSide: canvasSide, outputSide: Double(outputSide)
        )
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outputSide, height: outputSide))
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
        }
        return rendered.pngData()
    }

    static func centeredSquarePNG(image: UIImage, outputSide: CGFloat = 180) -> Data? {
        renderSquarePNG(image: image, zoom: 1, panX: 0, panY: 0, canvasSide: 200, outputSide: outputSide)
    }
}

struct SBXIconEditorSheet: View {
    let app: SBXInstalledApp
    let existingRecord: SBXThemedIconRecord?
    let onChanged: (String, Bool) -> Void

    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss

    @State private var selectedImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var title: String
    @State private var hideOriginal: Bool
    @State private var zoom: Double = 1
    @State private var zoomAnchor: Double = 1
    @State private var panX: Double = 0
    @State private var panY: Double = 0
    @State private var dragAnchorX: Double = 0
    @State private var dragAnchorY: Double = 0
    @State private var isWorking = false
    @State private var errorText: String?

    private let canvasSide: Double = 250

    init(app: SBXInstalledApp, existingRecord: SBXThemedIconRecord?, onChanged: @escaping (String, Bool) -> Void) {
        self.app = app
        self.existingRecord = existingRecord
        self.onChanged = onChanged
        _title = State(initialValue: existingRecord?.title ?? app.name)
        _hideOriginal = State(initialValue: existingRecord?.hideOriginal ?? true)
        if let existing = existingRecord,
           let data = SBXIconThemeStore.shared.thumbnailData(for: existing),
           let image = UIImage(data: data) {
            _selectedImage = State(initialValue: image)
        }
    }

    var body: some View {
        Group {
            List {
                Section {
                    HStack(spacing: 14) {
                        previewColumn(
                            label: language.text("sbx.icon.originalLabel"),
                            image: app.icon ?? iconForBundleID(app.bundleID)
                        )
                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.title3)
                        previewColumn(
                            label: language.text("sbx.icon.customLabel"),
                            image: selectedImage
                        )
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }

                if let selectedImage {
                    Section(language.text("sbx.icon.cropSection")) {
                        HStack {
                            Spacer()
                            cropCanvas(image: selectedImage)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                )
                                .gesture(dragGesture)
                                .simultaneousGesture(magnifyGesture)
                                .clipped()
                            Spacer()
                        }
                        .padding(.vertical, 4)

                        HStack {
                            Text(language.text("sbx.icon.zoomLabel")).font(.caption).foregroundStyle(.secondary)
                            Slider(value: Binding(
                                get: { zoom },
                                set: { newValue in
                                    zoom = newValue
                                    let clamped = SBXWebClipCore.clampPan(
                                        x: panX, y: panY, imageWidth: selectedImage.size.width,
                                        imageHeight: selectedImage.size.height, zoom: zoom, canvasSide: canvasSide
                                    )
                                    panX = clamped.x
                                    panY = clamped.y
                                }
                            ), in: 1...5)
                            Button(language.text("sbx.icon.resetCrop")) { resetCrop() }
                                .font(.caption)
                        }
                    }
                }

                Section {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(language.text("sbx.icon.pickFromPhotos"), systemImage: "photo.on.rectangle")
                    }
                    Button { showFileImporter = true } label: {
                        Label(language.text("sbx.icon.pickFromFiles"), systemImage: "folder")
                    }
                }

                Section(language.text("sbx.icon.nameSection")) {
                    TextField(language.text("sbx.icon.customTitle"), text: $title)
                    FXCapsuleToggle(
                        title: language.text("sbx.icon.hideOriginal"),
                        subtitle: language.text("sbx.icon.hideOriginalHint"),
                        systemImage: "eye.slash",
                        isOn: hideOriginal,
                        onChange: { hideOriginal = $0 }
                    )
                }

                if let errorText {
                    Section { Text(errorText).foregroundStyle(.red).font(.footnote) }
                }

                Section {
                    Button { applyTheme() } label: {
                        Label(language.text("sbx.icon.applyOne"), systemImage: "paintbrush.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || selectedImage == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if existingRecord != nil {
                        Button(role: .destructive) { restoreThis() } label: {
                            Label(language.text("sbx.icon.restoreOne"), systemImage: "arrow.uturn.backward")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(isWorking)
                    }

                    RespringButton()
                } footer: {
                    Text(language.text("sbx.icon.respringHint"))
                }
            }
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(language.text("sbx.common.cancel")) { dismiss() }
                }
            }
            .onChange(of: photoItem) { newItem in
                guard let newItem else { return }
                Task {
                    do {
                        if let data = try await newItem.loadTransferable(type: Data.self),
                           let image = UIImage(data: data) {
                            await MainActor.run {
                                selectedImage = image
                                resetCrop()
                                errorText = nil
                            }
                        }
                    } catch {
                        await MainActor.run { errorText = language.errorText(error) }
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image]) { result in
                switch result {
                case .success(let url):
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                        selectedImage = image
                        resetCrop()
                        errorText = nil
                    } else {
                        errorText = language.text("sbx.icon.invalidImage")
                    }
                case .failure(let error):
                    errorText = language.errorText(error)
                }
            }
        }
    }

    private func previewColumn(label: String, image: UIImage?) -> some View {
        VStack(spacing: 6) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.secondary.opacity(0.16))
                    .frame(width: 64, height: 64)
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func cropCanvas(image: UIImage) -> some View {
        let rect = SBXWebClipCore.destinationDrawRect(
            imageWidth: image.size.width, imageHeight: image.size.height,
            zoom: zoom, panX: panX, panY: panY,
            canvasSide: canvasSide, outputSide: canvasSide
        )
        return ZStack {
            Color.black
            Image(uiImage: image)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
        }
        .frame(width: canvasSide, height: canvasSide)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var cropImageWidth: Double {
        selectedImage.map { Double($0.size.width) } ?? canvasSide
    }

    private var cropImageHeight: Double {
        selectedImage.map { Double($0.size.height) } ?? canvasSide
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let clamped = SBXWebClipCore.clampPan(
                    x: dragAnchorX + value.translation.width,
                    y: dragAnchorY + value.translation.height,
                    imageWidth: cropImageWidth,
                    imageHeight: cropImageHeight,
                    zoom: zoom, canvasSide: canvasSide
                )
                panX = clamped.x
                panY = clamped.y
            }
            .onEnded { _ in
                dragAnchorX = panX
                dragAnchorY = panY
            }
    }

    private var magnifyGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                zoom = min(8, max(1, zoomAnchor * value))
                let clamped = SBXWebClipCore.clampPan(
                    x: panX, y: panY,
                    imageWidth: cropImageWidth,
                    imageHeight: cropImageHeight,
                    zoom: zoom, canvasSide: canvasSide
                )
                panX = clamped.x
                panY = clamped.y
            }
            .onEnded { _ in
                zoomAnchor = zoom
                dragAnchorX = panX
                dragAnchorY = panY
            }
    }

    private func resetCrop() {
        zoom = 1
        zoomAnchor = 1
        panX = 0
        panY = 0
        dragAnchorX = 0
        dragAnchorY = 0
    }

    private func applyTheme() {
        guard let image = selectedImage else { return }
        guard let png = SBXIconRenderer.renderSquarePNG(
            image: image, zoom: zoom, panX: panX, panY: panY, canvasSide: canvasSide
        ) else {
            errorText = language.text("sbx.icon.invalidImage")
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            _ = try SBXIconThemeStore.shared.apply(
                bundleID: app.bundleID, iconPNG: png,
                title: title, hideOriginal: hideOriginal
            )
            onChanged(language.text("sbx.icon.applySuccess"), false)
            dismiss()
        } catch {
            errorText = language.errorText(error)
        }
    }

    private func restoreThis() {
        guard let record = existingRecord else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try SBXIconThemeStore.shared.restore(recordID: record.id)
            onChanged(language.text("sbx.icon.restoreOneSuccess"), false)
            dismiss()
        } catch {
            errorText = language.errorText(error)
        }
    }
}

struct SBXIconThemeView: View {
    @Environment(\.appLanguage) private var language

    @State private var apps: [SBXInstalledApp] = []
    @State private var recordsByBundle: [String: SBXThemedIconRecord] = [:]
    @State private var searchText = ""
    @State private var editingApp: SBXInstalledApp?
    @State private var batchMode = false
    @State private var selectedIDs: [String] = []
    @State private var batchHideOriginal = true
    @State private var batchPhotoItems: [PhotosPickerItem] = []
    @State private var statusMessage: String?
    @State private var isErrorMessage = false
    @State private var isWorking = false
    @State private var showRestoreAllAlert = false

    var body: some View {
        List {
            Section {
                FXRowLabel(
                    title: language.text("sbx.icon.headerTitle"),
                    subtitle: language.text("sbx.icon.headerSubtitle"),
                    systemImage: "app.badge.fill",
                    tint: .accentColor
                )

                if !recordsByBundle.isEmpty {
                    Text(language.text("sbx.icon.activeCount", String(recordsByBundle.count)))
                        .font(.caption).foregroundStyle(.secondary)
                }

                topControlButtons

                RespringButton()
            } footer: {
                Text(language.text("sbx.icon.respringHint"))
            }

            if batchMode {
                Section(language.text("sbx.icon.batchSection")) {
                    Text(language.text("sbx.icon.selectedCount", String(selectedIDs.count)))
                        .font(.footnote).foregroundStyle(.secondary)

                    FXCapsuleToggle(
                        title: language.text("sbx.icon.hideOriginal"),
                        isOn: batchHideOriginal,
                        onChange: { batchHideOriginal = $0 }
                    )

                    PhotosPicker(selection: $batchPhotoItems, matching: .images) {
                        Label(language.text("sbx.icon.batchApplyPhotos"), systemImage: "photo.stack")
                    }
                    .disabled(selectedIDs.isEmpty || isWorking)

                    Button {
                        batchApplyWithOriginalIcons()
                    } label: {
                        Label(language.text("sbx.icon.batchApplyOriginal"), systemImage: "square.grid.2x2")
                    }
                    .disabled(selectedIDs.isEmpty || isWorking)
                }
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

            Section(language.text("sbx.icon.appsSection")) {
                ForEach(filteredApps) { app in
                    Button {
                        handleTap(app)
                    } label: {
                        appRow(app)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .searchable(text: $searchText, prompt: language.text("sbx.icon.search"))
        .navigationTitle(language.text("sbx.icon.title"))
        .onAppear { reloadData() }
        .alert(language.text("sbx.icon.restoreAllTitle"), isPresented: $showRestoreAllAlert) {
            Button(language.text("sbx.common.cancel"), role: .cancel) {}
            Button(language.text("sbx.icon.restoreAll"), role: .destructive) { restoreAllThemes() }
        } message: {
            Text(language.text("sbx.icon.restoreAllMessage"))
        }
        .sheet(item: $editingApp) { app in
            SBXIconEditorSheet(
                app: app,
                existingRecord: recordsByBundle[app.bundleID],
                onChanged: { message, isError in
                    reloadData()
                    showStatus(message, isError: isError)
                }
            )
        }
        .onChange(of: batchPhotoItems) { items in
            guard !items.isEmpty else { return }
            Task { await applyBatchPhotos(items) }
        }
    }

    private var topControlButtons: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation { batchMode.toggle() }
                if !batchMode { selectedIDs.removeAll() }
            } label: {
                Text(language.text(batchMode ? "sbx.icon.exitBatch" : "sbx.icon.batchMode"))
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.bordered)

            Spacer()

            Button {
                showRestoreAllAlert = true
            } label: {
                Text(language.text("sbx.icon.restoreAll"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.red)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking || recordsByBundle.isEmpty)
        }
    }

    private var filteredApps: [SBXInstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = query.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID.localizedCaseInsensitiveContains(query)
        }
        return base.sorted { lhs, rhs in
            let lHas = recordsByBundle[lhs.bundleID] != nil
            let rHas = recordsByBundle[rhs.bundleID] != nil
            if lHas != rHas { return lHas }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func appRow(_ app: SBXInstalledApp) -> some View {
        let record = recordsByBundle[app.bundleID]
        let newIcon: UIImage? = record.flatMap { rec in
            SBXIconThemeStore.shared.thumbnailData(for: rec).flatMap { UIImage(data: $0) }
        }
        return HStack(spacing: 10) {
            if batchMode {
                Image(systemName: selectedIDs.contains(app.bundleID) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selectedIDs.contains(app.bundleID) ? Color.accentColor : Color.secondary)
            }

            iconThumb(image: app.icon ?? iconForBundleID(app.bundleID), placeholder: "app")

            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)

            iconThumb(image: newIcon, placeholder: "photo")

            VStack(alignment: .leading, spacing: 3) {
                Text(record?.title ?? app.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let record {
                    Text(record.hideOriginal ? language.text("sbx.icon.stateReplaced") : language.text("sbx.icon.stateAdded"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(app.bundleID)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if !batchMode, let record {
                Button {
                    restoreSingle(record)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .contentShape(Rectangle())
    }

    private func iconThumb(image: UIImage?, placeholder: String) -> some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.secondary.opacity(0.14))
                    .overlay(Image(systemName: placeholder).font(.caption).foregroundStyle(.secondary))
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func handleTap(_ app: SBXInstalledApp) {
        if batchMode {
            if let idx = selectedIDs.firstIndex(of: app.bundleID) {
                selectedIDs.remove(at: idx)
            } else {
                selectedIDs.append(app.bundleID)
            }
        } else {
            editingApp = app
        }
    }

    private func reloadData() {
        let index = SBXIconThemeStore.shared.loadIndex()
        recordsByBundle = Dictionary(index.records.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        if apps.isEmpty {
            Task.detached(priority: .userInitiated) {
                let scanned = SBXAppCatalog.loadInstalledApps()
                await MainActor.run { apps = scanned }
            }
        }
    }

    @MainActor
    private func applyBatchPhotos(_ items: [PhotosPickerItem]) async {
        isWorking = true
        var applied = 0
        var lastError: String?
        for (offset, item) in items.enumerated() {
            guard offset < selectedIDs.count else { break }
            let bundleID = selectedIDs[offset]
            do {
                if let data = try await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data),
                   let png = SBXIconRenderer.centeredSquarePNG(image: image) {
                    _ = try SBXIconThemeStore.shared.apply(
                        bundleID: bundleID, iconPNG: png,
                        title: recordsByBundle[bundleID]?.title ?? apps.first(where: { $0.bundleID == bundleID })?.name ?? bundleID,
                        hideOriginal: batchHideOriginal
                    )
                    applied += 1
                } else {
                    lastError = language.text("sbx.icon.invalidImage")
                }
            } catch {
                lastError = language.errorText(error)
            }
        }
        batchPhotoItems = []
        isWorking = false
        reloadData()
        if let lastError, applied == 0 {
            showStatus(lastError, isError: true)
        } else {
            showStatus(language.text("sbx.icon.batchSuccess", String(applied)), isError: false)
        }
    }

    private func batchApplyWithOriginalIcons() {
        isWorking = true
        var applied = 0
        var lastError: String?
        for bundleID in selectedIDs {
            guard let png = SBXIconThemeStore.shared.defaultIconPNG(bundleID: bundleID) else {
                lastError = language.text("sbx.icon.invalidImage")
                continue
            }
            do {
                _ = try SBXIconThemeStore.shared.apply(
                    bundleID: bundleID, iconPNG: png,
                    title: recordsByBundle[bundleID]?.title ?? apps.first(where: { $0.bundleID == bundleID })?.name ?? bundleID,
                    hideOriginal: batchHideOriginal
                )
                applied += 1
            } catch {
                lastError = language.errorText(error)
            }
        }
        isWorking = false
        reloadData()
        if let lastError, applied == 0 {
            showStatus(lastError, isError: true)
        } else {
            showStatus(language.text("sbx.icon.batchSuccess", String(applied)), isError: false)
        }
    }

    private func restoreSingle(_ record: SBXThemedIconRecord) {
        isWorking = true
        defer { isWorking = false }
        do {
            try SBXIconThemeStore.shared.restore(recordID: record.id)
            reloadData()
            showStatus(language.text("sbx.icon.restoreOneSuccess"), isError: false)
        } catch {
            showStatus(language.errorText(error), isError: true)
        }
    }

    private func restoreAllThemes() {
        isWorking = true
        defer { isWorking = false }
        do {
            try SBXIconThemeStore.shared.restoreAll()
            reloadData()
            showStatus(language.text("sbx.icon.restoreAllSuccess"), isError: false)
        } catch {
            showStatus(language.errorText(error), isError: true)
        }
    }

    private func showStatus(_ text: String, isError: Bool) {
        statusMessage = text
        isErrorMessage = isError
    }
}
