// SPDX-License-Identifier: GPL-3.0-only
// Wallet card face UI: list, interactive crop, 53-preset gallery, text overlay, apply/restore.

import SwiftUI
import UIKit
import PhotosUI

enum CFXWalletPresetThumbnailCache {
    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        return c
    }()

    static func thumbnail(for presetID: String) -> UIImage? {
        if let cached = cache.object(forKey: presetID as NSString) { return cached }
        guard let preset = CFXWalletCore.presets.first(where: { $0.id == presetID }) else { return nil }
        var config = CFXWalletRenderConfig()
        config.presetID = preset.id
        config.textPosition = "centre"
        config.fontScale = 0.62
        let rendered = CFXWalletRenderer.renderImage(config: config, customImage: nil, size: CGSize(width: 300, height: 190))
        if let rendered {
            cache.setObject(rendered, forKey: presetID as NSString)
        }
        return rendered
    }
}

@MainActor
final class CFXWalletModel: ObservableObject {
    @Published var cards: [CFXWalletCard] = []
    @Published var isLoading = false
    @Published var isWorking = false
    @Published var errorKey: String?
    @Published var errorRaw: String?
    @Published var statusText: String?

    func refresh(language: AppLanguage) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            cards = try await CFXWalletStore.scanCards()
            errorKey = nil
            errorRaw = nil
        } catch {
            cards = []
            let desc = error.localizedDescription
            if language.hasText(desc) { errorKey = desc; errorRaw = nil }
            else { errorKey = "cfx.wallet.grant_failed"; errorRaw = desc }
        }
    }

    func apply(config: CFXWalletRenderConfig, customImageData: Data?, cardIDs: [String], language: AppLanguage) async {
        guard !isWorking, !cardIDs.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXWalletStore.apply(config: config, customImageData: customImageData, toCardIDs: cardIDs)
            if result.cardsApplied > 0 {
                statusText = language.text(
                    "cfx.wallet.apply_ok_fmt",
                    String(result.cardsApplied), String(result.filesWritten), String(result.cacheFilesMarked)
                ) + (result.issues.isEmpty ? "" : "\n" + result.issues.prefix(3).joined(separator: "\n"))
            } else {
                statusText = result.issues.first ?? language.text("cfx.wallet.no_art")
            }
            cards = try await CFXWalletStore.scanCards()
            errorKey = nil
        } catch {
            errorKey = "cfx.wallet.operation_failed"
            errorRaw = error.localizedDescription
        }
    }

    func restore(cardIDs: [String]?, language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXWalletStore.restore(cardIDs: cardIDs)
            if result.failures.isEmpty {
                statusText = language.text("cfx.wallet.restore_ok_fmt", String(result.restoredFiles))
            } else {
                statusText = result.failures.prefix(3).joined(separator: "\n")
            }
            cards = try await CFXWalletStore.scanCards()
            errorKey = nil
        } catch {
            let desc = error.localizedDescription
            if language.hasText(desc) {
                errorKey = desc
                errorRaw = nil
            } else {
                errorKey = "cfx.wallet.operation_failed"
                errorRaw = desc
            }
        }
    }
}

struct CFXWalletCardView: View {
    @Environment(\.appLanguage) private var language
    @StateObject private var model = CFXWalletModel()

    init() {}

    var body: some View {
        List {
            Section {
                FXNoticeCard(
                    text: language.text("cfx.wallet.intro"),
                    systemImage: "wallet.pass.fill",
                    tint: .accentColor
                )
            }
            .listRowBackground(Color.clear)

            if let status = model.statusText {
                Section {
                    FXNoticeCard(text: status, systemImage: "checkmark.circle.fill", tint: .green)
                }
                .listRowBackground(Color.clear)
            }

            if model.isLoading {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(language.text("cfx.loading"))
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let key = model.errorKey {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(language.text(key))
                            .font(.body.weight(.medium))
                        if let raw = model.errorRaw, !raw.isEmpty {
                            Text(raw)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        FXNoticeCard(
                            text: language.text("cfx.unlock_guide"),
                            systemImage: "lock.open.trianglebadge.exclamationmark",
                            tint: .orange
                        )
                        Button(language.text("cfx.retry")) {
                            Task { await model.refresh(language: language) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Section {
                    NavigationLink {
                        CFXWalletBatchView(cards: model.cards, model: model)
                    } label: {
                        FXRowLabel(
                            title: language.text("cfx.wallet.batch_entry"),
                            subtitle: language.text("cfx.wallet.batch_subtitle"),
                            systemImage: "rectangle.stack.badge.plus",
                            tint: .accentColor
                        )
                    }
                    .disabled(model.cards.isEmpty)
                }

                Section {
                    if model.cards.isEmpty {
                        FXNoticeCard(
                            text: language.text("cfx.wallet.empty_hint"),
                            systemImage: "creditcard.trianglebadge.exclamationmark",
                            tint: .secondary
                        )
                    } else {
                        ForEach(model.cards) { card in
                            NavigationLink {
                                CFXWalletCardDetailView(cardID: card.cardID, model: model)
                            } label: {
                                CFXWalletCardRow(card: card, modifiedBadge: language.text("cfx.wallet.modified"))
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(language.text("cfx.wallet.cards_header"))
                        Spacer()
                        if model.isWorking {
                            ProgressView()
                                .scaleEffect(0.8)
                        }
                    }
                }

                if CFXWalletStore.hasAnyBackupIndex() || model.cards.contains(where: { $0.isModified }) {
                    Section {
                        Button(role: .destructive) {
                            Task { await model.restore(cardIDs: nil, language: language) }
                        } label: {
                            FXRowLabel(
                                title: language.text("cfx.wallet.restore_all"),
                                systemImage: "arrow.counterclockwise.circle",
                                tint: .red
                            )
                        }
                        .disabled(model.isWorking)
                    }
                }
            }
        }
        .navigationTitle(language.text("cfx.wallet.title"))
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
        .task {
            if model.cards.isEmpty { await model.refresh(language: language) }
        }
    }
}

struct CFXWalletCardRow: View {
    let card: CFXWalletCard
    let modifiedBadge: String

    var body: some View {
        HStack(spacing: 12) {
            if let data = card.previewPNG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 92, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                    Image(systemName: "wallet.pass")
                        .foregroundStyle(.secondary)
                }
                .frame(width: 92, height: 58)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(card.displayTitle)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if !card.subtitleText.isEmpty {
                    Text(card.subtitleText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text("\(card.artworkNames.count) · " + (card.isModified ? modifiedBadge : ""))
                    .font(.caption2)
                    .foregroundStyle(card.isModified ? Color.green : Color.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

struct CFXWalletBatchView: View {
    @Environment(\.appLanguage) private var language
    let cards: [CFXWalletCard]
    @ObservedObject var model: CFXWalletModel
    @State private var selected: Set<String> = []
    @State private var editorPresented = false

    var body: some View {
        List {
            Section {
                FXNoticeCard(text: language.text("cfx.wallet.batch_hint"), systemImage: "checklist")
            }
            Section {
                ForEach(cards) { card in
                    Button {
                        if selected.contains(card.cardID) { selected.remove(card.cardID) }
                        else { selected.insert(card.cardID) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(card.cardID) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(card.cardID) ? Color.accentColor : Color.secondary)
                            CFXWalletCardRow(card: card, modifiedBadge: language.text("cfx.wallet.modified"))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(language.text("cfx.wallet.batch_title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(language.text("cfx.wallet.select_all")) {
                    if selected.count == cards.count { selected.removeAll() }
                    else { selected = Set(cards.map { $0.cardID }) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                HStack {
                    Button {
                        editorPresented = true
                    } label: {
                        Label(language.text("cfx.wallet.apply_selected_fmt", String(selected.count)), systemImage: "paintbrush.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty || model.isWorking)

                    Button {
                        Task { await model.restore(cardIDs: Array(selected), language: language) }
                    } label: {
                        Text(language.text("cfx.wallet.restore_selected"))
                    }
                    .buttonStyle(.bordered)
                    .disabled(selected.isEmpty || model.isWorking)
                }
            }
            .padding()
            .background(.bar)
        }
        .sheet(isPresented: $editorPresented) {
            NavigationStack {
                CFXWalletEditorView(
                    targetCardIDs: Array(selected).sorted(),
                    model: model,
                    titleText: language.text("cfx.wallet.batch_editor_title"),
                    isBatch: true
                )
            }
        }
    }
}

struct CFXWalletCardDetailView: View {
    @Environment(\.appLanguage) private var language
    let cardID: String
    @ObservedObject var model: CFXWalletModel

    private var card: CFXWalletCard? {
        model.cards.first { $0.cardID == cardID }
    }

    var body: some View {
        CFXWalletEditorView(
            targetCardIDs: [cardID],
            model: model,
            titleText: card?.displayTitle ?? language.text("cfx.wallet.editor_title"),
            isBatch: false
        )
        .navigationTitle(card?.displayTitle ?? language.text("cfx.wallet.editor_title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CFXWalletEditorView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let targetCardIDs: [String]
    @ObservedObject var model: CFXWalletModel
    let titleText: String
    let isBatch: Bool

    @State private var config = CFXWalletRenderConfig()
    @State private var customImageData: Data?
    @State private var pickerItem: PhotosPickerItem?
    @State private var selectedCategory = "all"
    @State private var confirmRestore = false

    var body: some View {
        Form {
            if model.statusText != nil || model.errorKey != nil {
                Section {
                    if let status = model.statusText {
                        FXNoticeCard(text: status, systemImage: "checkmark.circle.fill", tint: .green)
                    }
                    if let key = model.errorKey {
                        FXNoticeCard(text: language.text(key) + (model.errorRaw.map { "\n\($0)" } ?? ""), systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }
                    FXNoticeCard(text: language.text("cfx.wallet.reopen_wallet_tip"), systemImage: "wallet.pass", tint: .accentColor)
                    RespringButton()
                }
            }

            Section {
                CFXWalletCropPreviewBox(config: $config, customImageData: $customImageData)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))

                HStack {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label(language.text("cfx.wallet.pick_image"), systemImage: "photo.on.rectangle")
                    }
                    Spacer()
                    if customImageData != nil {
                        Button(language.text("cfx.wallet.clear_image"), role: .destructive) {
                            customImageData = nil
                            config.useCustomImage = false
                        }
                        .font(.subheadline)
                    }
                }

                if config.useCustomImage {
                    HStack {
                        Text(language.text("cfx.wallet.zoom"))
                        Slider(value: $config.zoom, in: 1...6)
                        Button(language.text("cfx.wallet.reset_crop")) {
                            config.zoom = 1
                            config.offsetX = 0
                            config.offsetY = 0
                        }
                        .font(.caption)
                    }
                }
            } header: {
                Text(language.text("cfx.wallet.crop_header"))
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryChip(id: "all", title: language.text("cfx.wallet.cat_all"))
                        ForEach(CFXWalletCore.categoryIDs, id: \.self) { cat in
                            categoryChip(id: cat, title: language.text("cfx.wallet.cat.\(cat)"))
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

                let filtered = CFXWalletCore.presets.filter { selectedCategory == "all" || $0.category == selectedCategory }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(filtered, id: \.id) { preset in
                        CFXWalletPresetCell(preset: preset, selected: config.presetID == preset.id) {
                            config.presetID = preset.id
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            } header: {
                Text(language.text("cfx.wallet.gallery_header"))
            }

            Section {
                FXCapsuleToggle(
                    title: language.text("cfx.wallet.show_title"),
                    isOn: config.showTitle,
                    onChange: { config.showTitle = $0 }
                )
                TextField(language.text("cfx.wallet.custom_title_hint"), text: $config.title)
                    .disabled(!config.showTitle)
                FXCapsuleToggle(
                    title: language.text("cfx.wallet.show_subtitle"),
                    isOn: config.showSubtitle,
                    onChange: { config.showSubtitle = $0 }
                )
                TextField(language.text("cfx.wallet.custom_subtitle_hint"), text: $config.subtitle)
                    .disabled(!config.showSubtitle)
                Picker(language.text("cfx.wallet.text_position"), selection: $config.textPosition) {
                    Text(language.text("cfx.wallet.pos_centre")).tag("centre")
                    Text(language.text("cfx.wallet.pos_top")).tag("top")
                    Text(language.text("cfx.wallet.pos_bottom")).tag("bottom")
                }
                .pickerStyle(.segmented)
                Picker(language.text("cfx.wallet.text_color"), selection: $config.textColorMode) {
                    Text(language.text("cfx.wallet.color_preset")).tag("preset")
                    Text(language.text("cfx.wallet.color_light")).tag("light")
                    Text(language.text("cfx.wallet.color_dark")).tag("dark")
                }
                HStack {
                    Text(language.text("cfx.wallet.font_scale"))
                    Slider(value: $config.fontScale, in: 0.6...1.8)
                }
            } header: {
                Text(language.text("cfx.wallet.text_header"))
            }

            Section {
                Button {
                    Task {
                        await model.apply(
                            config: config,
                            customImageData: customImageData,
                            cardIDs: targetCardIDs,
                            language: language
                        )
                    }
                } label: {
                    HStack {
                        Spacer()
                        if model.isWorking { ProgressView().padding(.trailing, 6) }
                        Text(isBatch
                             ? language.text("cfx.wallet.apply_selected_fmt", String(targetCardIDs.count))
                             : language.text("cfx.wallet.apply_one"))
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isWorking || targetCardIDs.isEmpty)

                if !isBatch, let firstID = targetCardIDs.first,
                   model.cards.first(where: { $0.cardID == firstID })?.isModified == true {
                    Button(role: .destructive) {
                        confirmRestore = true
                    } label: {
                        Text(language.text("cfx.wallet.restore_one"))
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(model.isWorking)
                }
            } footer: {
                Text(language.text("cfx.wallet.apply_footer"))
            }
        }
        .navigationTitle(titleText)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let uiImage = UIImage(data: data),
                   let normalized = CFXWalletRenderer.normalizedImage(uiImage, maxDimension: 2560),
                   let png = normalized.pngData() {
                    customImageData = png
                    config.useCustomImage = true
                } else {
                    model.statusText = language.text("cfx.wallet.invalid_image_text")
                }
            }
        }
        .confirmationDialog(language.text("cfx.wallet.restore_confirm"), isPresented: $confirmRestore, titleVisibility: .visible) {
            Button(language.text("cfx.wallet.restore_one"), role: .destructive) {
                Task { await model.restore(cardIDs: targetCardIDs, language: language) }
            }
            Button(language.text("cfx.cancel"), role: .cancel) {}
        }
    }

    private func categoryChip(id: String, title: String) -> some View {
        Button {
            selectedCategory = id
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(selectedCategory == id ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
                .foregroundStyle(selectedCategory == id ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

struct CFXWalletPresetCell: View {
    let preset: CFXWalletDesignPreset
    let selected: Bool
    let onTap: () -> Void
    @State private var thumb: UIImage?

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                ZStack {
                    if let thumb {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.secondary.opacity(0.15))
                    }
                }
                .frame(height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2.5 : 1)
                )
                Text(preset.name)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
            }
        }
        .buttonStyle(.plain)
        .task(id: preset.id) {
            if thumb == nil {
                thumb = CFXWalletPresetThumbnailCache.thumbnail(for: preset.id)
            }
        }
    }
}

struct CFXWalletCropPreviewBox: View {
    @Binding var config: CFXWalletRenderConfig
    @Binding var customImageData: Data?
    @State private var interacting = false
    @State private var pinchBaselineZoom: Double = 1.0
    @State private var pinchActive = false
    @State private var dragStartOffset: CGSize?
    @State private var presetBackground: UIImage?

    private var customImage: UIImage? {
        customImageData.flatMap { UIImage(data: $0) }
    }

    private var displayImage: UIImage? {
        if config.useCustomImage, let image = customImage { return image }
        return presetBackground
    }

    var body: some View {
        GeometryReader { geo in
            let vpW = max(1, geo.size.width)
            let vpH = vpW * (969.0 / 1536.0)
            let sourceSize: CGSize = displayImage?.size ?? CGSize(width: 1536, height: 969)
            let crop = CFXWalletCore.computeCropRect(
                sourceWidth: Double(sourceSize.width), sourceHeight: Double(sourceSize.height),
                zoom: config.zoom, offsetX: config.offsetX, offsetY: config.offsetY,
                targetAspect: 1536.0 / 969.0
            )
            let scale = crop.width > 0 ? Double(vpW) / crop.width : 1.0

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.08)
                if let image = displayImage {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: CGFloat(Double(sourceSize.width) * scale),
                               height: CGFloat(Double(sourceSize.height) * scale))
                        .position(x: CGFloat((Double(sourceSize.width) / 2.0 - crop.x) * scale),
                                  y: CGFloat((Double(sourceSize.height) / 2.0 - crop.y) * scale))
                }
                textPreviewOverlay(width: vpW, height: vpH)
            }
            .frame(width: vpW, height: vpH)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(interacting ? 0.35 : 0.12)))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard config.useCustomImage else { return }
                        if dragStartOffset == nil {
                            dragStartOffset = CGSize(width: config.offsetX, height: config.offsetY)
                        }
                        interacting = true
                        let baseX = Double(dragStartOffset?.width ?? CGFloat(config.offsetX))
                        let baseY = Double(dragStartOffset?.height ?? CGFloat(config.offsetY))
                        let newOffsetX = baseX - Double(value.translation.width) / Double(vpW)
                        let newOffsetY = baseY - Double(value.translation.height) / Double(vpH)
                        let clamped = CFXWalletCore.clampedOffset(
                            sourceWidth: Double(sourceSize.width), sourceHeight: Double(sourceSize.height),
                            zoom: config.zoom, offsetX: newOffsetX, offsetY: newOffsetY,
                            targetAspect: 1536.0 / 969.0
                        )
                        config.offsetX = clamped.offsetX
                        config.offsetY = clamped.offsetY
                    }
                    .onEnded { _ in
                        dragStartOffset = nil
                        interacting = false
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        guard config.useCustomImage else { return }
                        if !pinchActive {
                            pinchActive = true
                            pinchBaselineZoom = config.zoom
                        }
                        interacting = true
                        let candidate = pinchBaselineZoom * Double(value)
                        let sourceW = Double(sourceSize.width)
                        let sourceH = Double(sourceSize.height)
                        config.zoom = min(max(candidate, 1.0), 6.0)
                        let clamped = CFXWalletCore.clampedOffset(
                            sourceWidth: sourceW, sourceHeight: sourceH,
                            zoom: config.zoom, offsetX: config.offsetX, offsetY: config.offsetY,
                            targetAspect: 1536.0 / 969.0
                        )
                        config.offsetX = clamped.offsetX
                        config.offsetY = clamped.offsetY
                    }
                    .onEnded { _ in
                        pinchActive = false
                        interacting = false
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .aspectRatio(1536.0 / 969.0, contentMode: .fit)
        .padding(.horizontal, 12)
        .task(id: config.presetID) {
            var bgConfig = config
            bgConfig.useCustomImage = false
            bgConfig.showTitle = false
            bgConfig.showSubtitle = false
            presetBackground = CFXWalletRenderer.renderImage(config: bgConfig, customImage: nil, size: CGSize(width: 600, height: 378))
        }
    }

    @ViewBuilder
    private func textPreviewOverlay(width: CGFloat, height: CGFloat) -> some View {
        if config.showTitle || config.showSubtitle {
            let preset = CFXWalletCore.presets.first { $0.id == config.presetID } ?? CFXWalletCore.presets.first
            let title = config.title.isEmpty ? (preset?.headline ?? "") : config.title
            let sub = config.subtitle.isEmpty ? (preset?.subline ?? "") : config.subtitle
            let fg: Color = {
                switch config.textColorMode {
                case "light": return .white
                case "dark": return Color(red: 0.08, green: 0.08, blue: 0.1)
                default:
                    if let t = preset?.text, t.count == 3 { return Color(red: t[0], green: t[1], blue: t[2]) }
                    return .white
                }
            }()
            VStack(spacing: 0) {
                if config.textPosition == "centre" { Spacer() }
                else if config.textPosition == "top" { Spacer().frame(height: 14) }
                else { Spacer() }
                VStack(spacing: 3) {
                    if config.showTitle, !title.isEmpty {
                        Text(title)
                            .font(.system(size: max(11, width * 0.066 * config.fontScale), weight: .heavy))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    if config.showSubtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: max(8, width * 0.03 * config.fontScale), weight: .semibold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
                .foregroundStyle(fg)
                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                .padding(.horizontal, 16)
                if config.textPosition == "bottom" { Spacer().frame(height: 14) }
                else if config.textPosition == "centre" { Spacer() }
                else { Spacer() }
            }
            .frame(width: width, height: height)
            .allowsHitTesting(false)
        }
    }
}
