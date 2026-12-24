// SPDX-License-Identifier: GPL-3.0-only
// CarPlay wallpaper UI: dark/light wallpaper list, thumbnails, PhotosPicker crop and restore.

import SwiftUI
import UIKit
import PhotosUI

@MainActor
final class CFXCarPlayWallpaperModel: ObservableObject {
    @Published var items: [CFXCarPlayItem] = []
    @Published var isLoading = false
    @Published var isWorking = false
    @Published var errorKey: String?
    @Published var errorRaw: String?
    @Published var statusText: String?
    @Published var channelOrder: CFXCPChannelOrder = .bgra

    func refresh(language: AppLanguage) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            items = try await CFXCarPlayWallpaperStore.listWallpapers(channelOrder: channelOrder)
            errorKey = nil
            errorRaw = nil
        } catch {
            items = []
            let desc = error.localizedDescription
            if language.hasText(desc) {
                errorKey = desc
                errorRaw = nil
            } else {
                errorKey = "cfx.carplay.grant_failed"
                errorRaw = desc
            }
        }
    }

    func setChannelOrder(_ order: CFXCPChannelOrder, language: AppLanguage) async {
        guard channelOrder != order else { return }
        channelOrder = order
        isLoading = false
        await refresh(language: language)
    }

    func apply(imageData: Data, fileNames: [String]?, zoom: Double = 1, offsetX: Double = 0, offsetY: Double = 0,
               language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXCarPlayWallpaperStore.apply(
                imageData: imageData, fileNames: fileNames,
                zoom: zoom, offsetX: offsetX, offsetY: offsetY,
                channelOrder: channelOrder
            )
            if result.failures.isEmpty {
                statusText = language.text("cfx.carplay.apply_ok_fmt", String(result.writtenFiles))
            } else {
                statusText = language.text("cfx.carplay.apply_partial_fmt", String(result.writtenFiles), String(result.failures.count))
                    + "\n" + result.failures.prefix(3).joined(separator: "\n")
            }
            items = (try? await CFXCarPlayWallpaperStore.listWallpapers(channelOrder: channelOrder)) ?? items
            errorKey = nil
        } catch {
            let desc = error.localizedDescription
            errorKey = language.hasText(desc) ? desc : "cfx.carplay.operation_failed"
            errorRaw = language.hasText(desc) ? nil : desc
        }
    }

    func restore(fileNames: [String]?, language: AppLanguage) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await CFXCarPlayWallpaperStore.restore(fileNames: fileNames)
            if result.failures.isEmpty {
                statusText = language.text("cfx.carplay.restore_ok_fmt", String(result.restoredFiles))
            } else {
                statusText = result.failures.prefix(3).joined(separator: "\n")
            }
            items = (try? await CFXCarPlayWallpaperStore.listWallpapers(channelOrder: channelOrder)) ?? items
            errorKey = nil
        } catch {
            let desc = error.localizedDescription
            errorKey = language.hasText(desc) ? desc : "cfx.wallet.no_backup"
            errorRaw = nil
        }
    }
}

struct CFXCarPlayWallpaperView: View {
    @Environment(\.appLanguage) private var language
    @StateObject private var model = CFXCarPlayWallpaperModel()
    @State private var pickerItem: PhotosPickerItem?
    @State private var pickedImageData: Data?
    @State private var confirmApplyAll = false
    @State private var confirmRestoreAll = false

    init() {}

    private var darkItems: [CFXCarPlayItem] { model.items.filter { $0.appearance == .dark } }
    private var lightItems: [CFXCarPlayItem] { model.items.filter { $0.appearance == .light } }
    private var otherItems: [CFXCarPlayItem] { model.items.filter { $0.appearance == .unknown } }

    var body: some View {
        List {
            Section {
                FXNoticeCard(text: language.text("cfx.carplay.intro"), systemImage: "car.side.fill", tint: .accentColor)
            }
            .listRowBackground(Color.clear)

            Section {
                Picker(language.text("cfx.carplay.channel_order"), selection: Binding(
                    get: { model.channelOrder },
                    set: { order in Task { await model.setChannelOrder(order, language: language) } }
                )) {
                    Text("BGRA").tag(CFXCPChannelOrder.bgra)
                    Text("RGBA").tag(CFXCPChannelOrder.rgba)
                }
            } header: {
                Text(language.text("cfx.carplay.pixel_section"))
            }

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
                        Text(language.text("cfx.loading")).foregroundStyle(.secondary)
                    }
                }
            } else if let key = model.errorKey {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        FXNoticeCard(
                            text: language.text(key),
                            systemImage: key == "cfx.carplay.no_templates" ? "doc.badge.ellipsis" : "exclamationmark.triangle",
                            tint: .orange
                        )
                        if let raw = model.errorRaw, !raw.isEmpty {
                            Text(raw)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if key != "cfx.carplay.no_templates" {
                            Text(language.text("cfx.unlock_guide"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button(language.text("cfx.retry")) {
                            Task { await model.refresh(language: language) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Section {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        FXRowLabel(
                            title: language.text("cfx.carplay.pick_photo"),
                            subtitle: language.text("cfx.carplay.pick_photo_sub"),
                            systemImage: "photo.on.rectangle.angled",
                            tint: .accentColor
                        )
                    }
                    Button {
                        confirmApplyAll = true
                    } label: {
                        Label(language.text("cfx.carplay.apply_all"), systemImage: "paintbrush.fill")
                    }
                    .disabled(pickedImageData == nil || model.isWorking)

                    if model.items.contains(where: { $0.isModified }) || !model.items.isEmpty {
                        Button(role: .destructive) {
                            confirmRestoreAll = true
                        } label: {
                            Label(language.text("cfx.carplay.restore_all"), systemImage: "arrow.counterclockwise.circle")
                        }
                        .disabled(model.isWorking)
                    }
                }

                if !darkItems.isEmpty {
                    Section(language.text("cfx.carplay.dark_group")) {
                        ForEach(darkItems) { item in itemRow(item) }
                    }
                }
                if !lightItems.isEmpty {
                    Section(language.text("cfx.carplay.light_group")) {
                        ForEach(lightItems) { item in itemRow(item) }
                    }
                }
                if !otherItems.isEmpty {
                    Section(language.text("cfx.carplay.other_group")) {
                        ForEach(otherItems) { item in itemRow(item) }
                    }
                }
            }
        }
        .navigationTitle(language.text("cfx.carplay.title"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if model.isWorking {
                ZStack {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(language.text("cfx.working"))
                            .font(.subheadline)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .task {
            if model.items.isEmpty && model.errorKey == nil {
                await model.refresh(language: language)
            }
        }
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), UIImage(data: data) != nil {
                    pickedImageData = data
                } else {
                    model.statusText = language.text("cfx.carplay.invalid_image")
                }
            }
        }
        .confirmationDialog(language.text("cfx.carplay.apply_all_confirm"), isPresented: $confirmApplyAll, titleVisibility: .visible) {
            Button(language.text("cfx.carplay.apply_all")) {
                if let data = pickedImageData {
                    Task { await model.apply(imageData: data, fileNames: nil, language: language) }
                }
            }
            Button(language.text("cfx.cancel"), role: .cancel) {}
        } message: {
            Text(language.text("cfx.carplay.apply_all_footer"))
        }
        .confirmationDialog(language.text("cfx.carplay.restore_confirm"), isPresented: $confirmRestoreAll, titleVisibility: .visible) {
            Button(language.text("cfx.carplay.restore_all"), role: .destructive) {
                Task { await model.restore(fileNames: nil, language: language) }
            }
            Button(language.text("cfx.cancel"), role: .cancel) {}
        }
    }

    private func itemRow(_ item: CFXCarPlayItem) -> some View {
        NavigationLink {
            CFXCarPlayDetailView(itemID: item.id, model: model)
        } label: {
            HStack(spacing: 12) {
                if let data = item.thumbnailPNG, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 110, height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.secondary.opacity(0.15))
                        .frame(width: 110, height: 62)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fileName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("\(item.width)×\(item.height) · format \(item.format)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if item.isModified {
                        Text(language.text("cfx.wallet.modified"))
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }
            }
        }
    }
}

struct CFXCarPlayDetailView: View {
    @Environment(\.appLanguage) private var language
    let itemID: String
    @ObservedObject var model: CFXCarPlayWallpaperModel

    @State private var pickerItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var zoom: Double = 1.0
    @State private var offsetX: Double = 0.0
    @State private var offsetY: Double = 0.0

    private var item: CFXCarPlayItem? {
        model.items.first { $0.id == itemID }
    }

    var body: some View {
        List {
            if let item {
                Section {
                    if let imageData, let uiImage = UIImage(data: imageData) {
                        CFXCarPlayCropPreviewBox(
                            image: uiImage, zoom: $zoom, offsetX: $offsetX, offsetY: $offsetY,
                            targetAspect: Double(item.width) / Double(item.height)
                        )
                        HStack {
                            Text(language.text("cfx.wallet.zoom"))
                            Slider(value: $zoom, in: 1...4)
                            Button(language.text("cfx.wallet.reset_crop")) {
                                zoom = 1; offsetX = 0; offsetY = 0
                            }
                            .font(.caption)
                        }
                    } else if let data = item.thumbnailPNG, let thumb = UIImage(data: data) {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label(language.text("cfx.carplay.pick_photo"), systemImage: "photo")
                    }
                } header: {
                    Text("\(item.width)×\(item.height) · \(item.fileName)")
                }

                Section {
                    Button {
                        if let imageData {
                            Task {
                                await model.apply(
                                    imageData: imageData, fileNames: [item.fileName],
                                    zoom: zoom, offsetX: offsetX, offsetY: offsetY, language: language
                                )
                            }
                        }
                    } label: {
                        Text(language.text("cfx.carplay.apply_one"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(imageData == nil || model.isWorking)

                    Button {
                        if let imageData {
                            Task {
                                await model.apply(
                                    imageData: imageData, fileNames: nil,
                                    zoom: zoom, offsetX: offsetX, offsetY: offsetY, language: language
                                )
                            }
                        }
                    } label: {
                        Text(language.text("cfx.carplay.apply_same_to_all"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(imageData == nil || model.isWorking)

                    if item.isModified {
                        Button(role: .destructive) {
                            Task { await model.restore(fileNames: [item.fileName], language: language) }
                        } label: {
                            Text(language.text("cfx.carplay.restore_one"))
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(model.isWorking)
                    }
                } footer: {
                    Text(language.text("cfx.carplay.apply_footer"))
                }

                if let status = model.statusText {
                    Section {
                        FXNoticeCard(text: status, systemImage: "checkmark.circle", tint: .green)
                    }
                }
            }
        }
        .navigationTitle(item?.fileName ?? "CarPlay")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickerItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self), UIImage(data: data) != nil {
                    imageData = data
                    zoom = 1; offsetX = 0; offsetY = 0
                }
            }
        }
    }
}

struct CFXCarPlayCropPreviewBox: View {
    let image: UIImage
    @Binding var zoom: Double
    @Binding var offsetX: Double
    @Binding var offsetY: Double
    let targetAspect: Double
    @State private var dragStart: CGSize?
    @State private var pinchBase: Double = 1.0
    @State private var pinchActive = false

    var body: some View {
        GeometryReader { geo in
            let vpW = max(1, geo.size.width)
            let vpH = vpW / max(targetAspect, 0.2)
            let sw = Double(image.size.width), sh = Double(image.size.height)
            let crop = CFXWalletCore.computeCropRect(
                sourceWidth: sw, sourceHeight: sh, zoom: zoom, offsetX: offsetX, offsetY: offsetY,
                targetAspect: targetAspect
            )
            let scale = crop.width > 0 ? Double(vpW) / crop.width : 1.0
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.1)
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: CGFloat(sw * scale), height: CGFloat(sh * scale))
                    .position(x: CGFloat((sw / 2 - crop.x) * scale), y: CGFloat((sh / 2 - crop.y) * scale))
            }
            .frame(width: vpW, height: vpH)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragStart == nil { dragStart = CGSize(width: offsetX, height: offsetY) }
                        let bx = Double(dragStart?.width ?? CGFloat(offsetX))
                        let by = Double(dragStart?.height ?? CGFloat(offsetY))
                        let ox = bx - Double(value.translation.width) / Double(vpW)
                        let oy = by - Double(value.translation.height) / Double(vpH)
                        let c = CFXWalletCore.clampedOffset(sourceWidth: sw, sourceHeight: sh, zoom: zoom, offsetX: ox, offsetY: oy, targetAspect: targetAspect)
                        offsetX = c.offsetX; offsetY = c.offsetY
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if !pinchActive { pinchActive = true; pinchBase = zoom }
                        zoom = min(max(pinchBase * Double(value), 1), 4)
                        let c = CFXWalletCore.clampedOffset(sourceWidth: sw, sourceHeight: sh, zoom: zoom, offsetX: offsetX, offsetY: offsetY, targetAspect: targetAspect)
                        offsetX = c.offsetX; offsetY = c.offsetY
                    }
                    .onEnded { _ in pinchActive = false }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .aspectRatio(targetAspect, contentMode: .fit)
    }
}
