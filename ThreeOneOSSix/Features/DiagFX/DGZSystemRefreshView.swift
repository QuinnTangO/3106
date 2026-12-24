import SwiftUI

struct DGZSystemRefreshView: View {
    @Environment(\.appLanguage) private var language
    @State private var showConfirm = false
    @State private var isRunning = false
    @State private var showRebootInfo = false
    @State private var showCacheHintOption = false
    @State private var completedRefresh = false

    init() {}

    var body: some View {
        Group {
            Form {
                Section {
                    FXNoticeCard(
                        text: language.text("dgz.refresh.notice_card"),
                        systemImage: "info.circle.fill",
                        tint: .blue
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    FXNoticeCard(
                        text: language.text("dgz.refresh.save_draft_notice"),
                        systemImage: "square.and.arrow.down.on.square",
                        tint: .orange
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section(header: Text(language.text("dgz.refresh.modes_header"))) {
                    ForEach(DGZRefreshModeKind.allCases) { mode in
                        FXRowLabel(
                            title: language.text(mode.titleKey),
                            subtitle: language.text(mode.detailKey),
                            systemImage: icon(for: mode),
                            tint: tint(for: mode)
                        )
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    FXCapsuleToggle(
                        title: language.text("dgz.refresh.cache.toggle_title"),
                        subtitle: language.text("dgz.refresh.cache.toggle_subtitle"),
                        systemImage: "square.stack.3d.up",
                        isOn: showCacheHintOption,
                        tint: .accentColor
                    ) { newValue in
                        showCacheHintOption = newValue
                    }

                    if let hintKey = DGZSpringRefreshHelper.postRefreshHintKey(shouldShowCacheHint: showCacheHintOption, completedRefresh: completedRefresh) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(language.text(hintKey))
                                .font(.subheadline.weight(.semibold))
                            ForEach(DGZSpringRefreshHelper.cacheHintKeys(), id: \.self) { key in
                                Text("• " + language.text(key))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    Button {
                        showConfirm = true
                    } label: {
                        Label(language.text("dgz.refresh.action.now"), systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        showRebootInfo = true
                    } label: {
                        Label(language.text("dgz.refresh.reboot.info_btn"), systemImage: "power")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } footer: {
                    Text(language.text("dgz.refresh.reboot.note_footer"))
                }
            }
            .navigationTitle(language.text("dgz.refresh.title"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(language.text("dgz.refresh.confirm_title"), isPresented: $showConfirm) {
                Button(language.text("dgz.refresh.action.now"), role: .destructive) {
                    completedRefresh = false
                    isRunning = true
                }
                Button(language.text("common.cancel"), role: .cancel) {}
            } message: {
                Text(language.text("dgz.refresh.confirm_msg"))
            }
            .alert(language.text("dgz.refresh.reboot.info_title"), isPresented: $showRebootInfo) {
                Button(language.text("common.ok"), role: .cancel) {}
            } message: {
                Text(language.text("dgz.refresh.reboot.info_msg"))
            }
            .fullScreenCover(isPresented: $isRunning, onDismiss: {
                completedRefresh = true
            }) {
                ZStack {
                    RespringHTMLView()
                        .ignoresSafeArea()
                        .opacity(0.02)
                        .contentShape(Rectangle())
                    VStack {
                        HStack {
                            Spacer()
                            Button(language.text("common.cancel")) {
                                isRunning = false
                            }
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding()
                        }
                        Spacer()
                    }
                }
                .onTapGesture {
                    isRunning = false
                }
                .onAppear {
                    // Same 8-second safety fallback as local RespringButton: if the
                    // OS build ignores the WebKit method, never trap the user here.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                        isRunning = false
                    }
                }
            }
        }
    }

    private func icon(for mode: DGZRefreshModeKind) -> String {
        switch mode {
        case .lightUI: return "rectangle.on.rectangle"
        case .neoSpring: return "arrow.triangle.2.circlepath.circle"
        case .rebootDevice: return "power.circle"
        }
    }

    private func tint(for mode: DGZRefreshModeKind) -> Color {
        switch mode.impactLevel {
        case 1: return .green
        case 2: return .orange
        default: return .red
        }
    }
}
