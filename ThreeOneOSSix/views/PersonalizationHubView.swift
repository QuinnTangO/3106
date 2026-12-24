import SwiftUI

/// Shared catalog of searchable items and navigation destinations.
/// Pure metadata lives in `HubSearchItem`; destination views are built in
/// `HubDestinationView` so both the hub page and global search link to the
/// exact same destination without duplicating `NavigationLink` bodies.
enum HubCatalog {
    struct SectionGroup {
        let headerKey: String
        let items: [HubSearchItem]
    }

    static func personalizationSections() -> [SectionGroup] {
        [
            SectionGroup(headerKey: "hub.sec.appearance", items: [
                HubSearchItem(
                    id: "p_wallet",
                    titleKey: "hub.card.wallet",
                    detailKey: "hub.card.wallet_d",
                    icon: "creditcard.fill",
                    keywords: "wallet card face passbook 钱包 卡面 银行卡 pass skin"
                ),
                HubSearchItem(
                    id: "p_statusbar",
                    titleKey: "hub.card.statusbar",
                    detailKey: "hub.card.statusbar_d",
                    icon: "iphone",
                    keywords: "status bar carrier 5g signal battery 状态栏 运营商 信号 电量 5ga"
                ),
                HubSearchItem(
                    id: "p_liquidglass",
                    titleKey: "hub.card.liquidglass",
                    detailKey: "hub.card.liquidglass_d",
                    icon: "sparkles",
                    keywords: "liquid glass glass effect 液态玻璃 玻璃 材质 透明 灵动岛 高光"
                ),
                HubSearchItem(
                    id: "p_icons",
                    titleKey: "hub.card.icons",
                    detailKey: "hub.card.icons_d",
                    icon: "square.grid.2x2.fill",
                    keywords: "icon custom theme webclip 自定义图标 换图标 图标 桌面图标"
                ),
                HubSearchItem(
                    id: "p_layout",
                    titleKey: "hub.card.layout",
                    detailKey: "hub.card.layout_d",
                    icon: "square.grid.3x3.fill",
                    keywords: "home layout snapshot organizer sort group 布局 快照 桌面整理 排序 分组"
                ),
                HubSearchItem(
                    id: "p_carplay",
                    titleKey: "hub.card.carplay",
                    detailKey: "hub.card.carplay_d",
                    icon: "car.fill",
                    keywords: "carplay wallpaper 车载 壁纸"
                ),
            ]),
            SectionGroup(headerKey: "hub.sec.system", items: [
                HubSearchItem(
                    id: "p_systemtweaks",
                    titleKey: "hub.card.systemtweaks",
                    detailKey: "hub.card.systemtweaks_d",
                    icon: "slider.horizontal.3",
                    keywords: "metal hud seconds clock build version 秒数 hud 性能 构建号 时钟 视差"
                ),
                HubSearchItem(
                    id: "p_camera",
                    titleKey: "hub.card.camera",
                    detailKey: "hub.card.camera_d",
                    icon: "camera.fill",
                    keywords: "camera histogram 相机 直方图 录像 双摄 白平衡"
                ),
                HubSearchItem(
                    id: "p_keypad",
                    titleKey: "hub.card.keypad_all",
                    detailKey: "hub.card.keypad_all_d",
                    icon: "keyboard",
                    keywords: "keypad passcode dialer lockscreen 键盘 密码 密码主题 锁屏密码 拨号 按键"
                ),
            ]),
            SectionGroup(headerKey: "hub.sec.connectivity", items: [
                HubSearchItem(
                    id: "p_badge",
                    titleKey: "hub.card.badge",
                    detailKey: "hub.card.badge_d",
                    icon: "app.badge.fill",
                    keywords: "badge notification red dot 角标 红点 数字 提醒 shortcuts 快捷指令"
                ),
                HubSearchItem(
                    id: "p_airdrop",
                    titleKey: "hub.card.airdrop",
                    detailKey: "hub.card.airdrop_d",
                    icon: "dot.radiowaves.left.and.right",
                    keywords: "airdrop everyone 隔空投送 所有人 传送"
                ),
                HubSearchItem(
                    id: "p_watch",
                    titleKey: "hub.card.watch",
                    detailKey: "hub.card.watch_d",
                    icon: "applewatch",
                    keywords: "watch pairing apple watch 手表 配对 跨版本"
                ),
            ]),
            SectionGroup(headerKey: "hub.sec.soundConfig", items: [
                HubSearchItem(
                    id: "p_calltone",
                    titleKey: "hub.card.calltone",
                    detailKey: "hub.card.calltone_d",
                    icon: "phone.fill",
                    keywords: "call recording tone silence 通话录音 提示音 静音"
                ),
                HubSearchItem(
                    id: "p_transfer",
                    titleKey: "hub.card.transfer",
                    detailKey: "hub.card.transfer_d",
                    icon: "square.and.arrow.up.fill",
                    keywords: "settings import export transfer 配置 导入 导出 迁移 备份"
                ),
                HubSearchItem(
                    id: "p_refresh",
                    titleKey: "hub.card.refresh",
                    detailKey: "hub.card.refresh_d",
                    icon: "arrow.clockwise.circle.fill",
                    keywords: "respring refresh springboard 刷新 桌面 重启说明"
                ),
            ]),
        ]
    }

    static func newToolboxItems() -> [HubSearchItem] {
        [
            HubSearchItem(
                id: "t_sniffer",
                titleKey: "hub.tool.sniffer",
                detailKey: "hub.tool.sniffer_d",
                icon: "magnifyingglass",
                keywords: "ad sniffer cache 广告 嗅探 开屏 素材 缓存"
            ),
            HubSearchItem(
                id: "t_slim",
                titleKey: "hub.tool.slim",
                detailKey: "hub.tool.slim_d",
                icon: "arrow.down.right.and.arrow.up.left",
                keywords: "slim clean storage space 瘦身 清理 空间 垃圾 日志"
            ),
            HubSearchItem(
                id: "t_ringtone",
                titleKey: "hub.tool.ringtone",
                detailKey: "hub.tool.ringtone_d",
                icon: "bell.fill",
                keywords: "ringtone m4r tone music 铃声 来电 提示音 音乐"
            ),
            HubSearchItem(
                id: "t_vault",
                titleKey: "hub.tool.vault",
                detailKey: "hub.tool.vault_d",
                icon: "archivebox.fill",
                keywords: "apfs vault backup snapshot 暂存 快照 克隆 备份 还原"
            ),
            HubSearchItem(
                id: "t_hub",
                titleKey: "hub.tool.hub",
                detailKey: "hub.tool.hub_d",
                icon: "link.circle.fill",
                keywords: "appgroup surge stash rules safari bookmark 分流 规则 书签 代理"
            ),
            HubSearchItem(
                id: "t_voice",
                titleKey: "hub.tool.voice",
                detailKey: "hub.tool.voice_d",
                icon: "waveform",
                keywords: "voice memos recording export 语音备忘录 录音 导出"
            ),
            HubSearchItem(
                id: "t_aidiag",
                titleKey: "hub.tool.aidiag",
                detailKey: "hub.tool.aidiag_d",
                icon: "brain.head.profile",
                keywords: "apple intelligence ai diagnosis 苹果智能 诊断 智能"
            ),
            HubSearchItem(
                id: "t_power",
                titleKey: "hub.tool.power",
                detailKey: "hub.tool.power_d",
                icon: "battery.100.bolt",
                keywords: "battery powerlog telemetry drain 电池 功耗 耗电 遥测"
            ),
            HubSearchItem(
                id: "t_crash",
                titleKey: "hub.tool.crash",
                detailKey: "hub.tool.crash_d",
                icon: "exclamationmark.triangle.fill",
                keywords: "panic crash ips reboot kernel 重启 白苹果 panic 崩溃 内核"
            ),
        ]
    }

    static func existingSearchItems() -> [HubSearchItem] {
        [
            HubSearchItem(id: "e_personalization", titleKey: "home.card.personalization", detailKey: "home.card.personalization_detail", icon: "paintpalette.fill", keywords: "personalization studio 定制 美化"),
            HubSearchItem(id: "e_gestalt", titleKey: "home.card.gestalt", detailKey: "home.card.gestalt_detail", icon: "cpu.fill", keywords: "mobilegestalt mg 开关 灵动岛"),
            HubSearchItem(id: "e_keypad", titleKey: "home.card.keypad", detailKey: "home.card.keypad_detail", icon: "keyboard", keywords: "keyboard keypad 键盘 密码主题"),
            HubSearchItem(id: "e_supervised", titleKey: "home.card.supervised", detailKey: "home.card.supervised_detail", icon: "checkmark.shield", keywords: "supervised mdm 监管 监督"),
            HubSearchItem(id: "e_syssettings", titleKey: "home.card.systemsettings", detailKey: "home.card.systemsettings_detail", icon: "text.bubble", keywords: "system settings 系统设置 文字"),
            HubSearchItem(id: "e_launch", titleKey: "home.card.launchartwork", detailKey: "home.card.launchartwork_detail", icon: "photo.on.rectangle.angled", keywords: "launch artwork 启动图 开屏"),
            HubSearchItem(id: "e_wallpaper", titleKey: "home.card.wallpapers", detailKey: "home.card.wallpapers_detail", icon: "photo.on.rectangle.angled", keywords: "wallpaper poster 壁纸"),
            HubSearchItem(id: "e_patches", titleKey: "home.card.patches", detailKey: "home.card.patches_detail", icon: "square.stack.3d.up.fill", keywords: "patch project 补丁 项目"),
            HubSearchItem(id: "e_market", titleKey: "home.card.market", detailKey: "home.card.market_detail", icon: "sparkles", keywords: "repository market 源 软件源 市场"),
            HubSearchItem(id: "e_sources", titleKey: "home.card.sources", detailKey: "home.card.sources_detail", icon: "shippingbox.fill", keywords: "sources 源 列表"),
            HubSearchItem(id: "e_files", titleKey: "home.card.files", detailKey: "home.card.files_detail", icon: "folder.fill", keywords: "files browser tab 文件 浏览"),
            HubSearchItem(id: "e_search", titleKey: "home.card.search", detailKey: "home.card.search_detail", icon: "magnifyingglass", keywords: "search file tab 搜索"),
            HubSearchItem(id: "e_cleaner", titleKey: "home.card.cleaner", detailKey: "home.card.cleaner_detail", icon: "sparkles", keywords: "cleaner cache tab 清理 垃圾 缓存"),
            HubSearchItem(id: "e_sounds", titleKey: "home.card.sounds", detailKey: "home.card.sounds_detail", icon: "speaker.wave.2.fill", keywords: "notification sound app 通知音 铃声"),
            HubSearchItem(id: "e_backups", titleKey: "home.card.backups", detailKey: "home.card.backups_detail", icon: "externaldrive.fill", keywords: "backup center snapshot 备份中心 快照"),
            HubSearchItem(id: "e_wifishare", titleKey: "home.card.wifishare", detailKey: "home.card.wifishare_detail", icon: "wifi", keywords: "wifi transfer share 互传 局域网"),
            HubSearchItem(id: "e_adlock", titleKey: "home.card.adlock", detailKey: "home.card.adlock_detail", icon: "megaphone.fill", keywords: "adblock splash 广告 锁 开屏"),
            HubSearchItem(id: "e_savebackups", titleKey: "home.card.savebackups", detailKey: "home.card.savebackups_detail", icon: "arrow.down.doc.fill", keywords: "save data app backup 存档 备份"),
            HubSearchItem(id: "e_filereplace", titleKey: "home.card.filereplace", detailKey: "home.card.filereplace_detail", icon: "arrow.triangle.2.circlepath", keywords: "replace file 替换 文件"),
            HubSearchItem(id: "e_migration", titleKey: "home.card.migration", detailKey: "home.card.migration_detail", icon: "arrow.left.arrow.right.square.fill", keywords: "migrate transfer 迁移 微信"),
            HubSearchItem(id: "e_logs", titleKey: "home.card.logs", detailKey: "home.card.logs_detail", icon: "apple.terminal.fill", keywords: "logs 日志"),
            HubSearchItem(id: "e_ack", titleKey: "home.card.ack", detailKey: "home.card.ack_detail", icon: "heart.text.square.fill", keywords: "acknowledgements 致谢 开源"),
            HubSearchItem(id: "e_settings", titleKey: "home.card.settings", detailKey: "home.card.settings_detail", icon: "gear", keywords: "settings 设置"),
        ]
    }

    static func allGlobalSearchItems() -> [HubSearchItem] {
        existingSearchItems() + personalizationSections().flatMap { $0.items } + newToolboxItems()
    }

    /// For existing tab-switch cards in the hub: tapping from global search
    /// switches bottom tab directly instead of pushing a duplicate page.
    static func tabForExistingItem(_ id: String, onSelectTab: @escaping (AppSection) -> Void) -> (() -> Void)? {
        switch id {
        case "e_files": return { onSelectTab(.files) }
        case "e_search": return { onSelectTab(.search) }
        case "e_cleaner": return { onSelectTab(.cleaner) }
        default: return nil
        }
    }
}

/// Builds the target view for a `HubSearchItem.id` so hub cards and global
/// search rows always navigate to the exact same destination.
struct HubDestinationView: View {
    let itemID: String
    var onSelectTab: (AppSection) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}
    var onOpenLogs: () -> Void = {}

    var body: some View {
        switch itemID {
        case "p_wallet": CFXWalletCardView()
        case "p_statusbar": SBXStatusBarView()
        case "p_liquidglass": PFXLiquidGlassView()
        case "p_icons": SBXIconThemeView()
        case "p_layout": HLXHomeOrganizerView()
        case "p_carplay": CFXCarPlayWallpaperView()
        case "p_systemtweaks": PFXSystemTweaksView()
        case "p_camera": PFXCameraSwitchesView()
        case "p_keypad": KeypadThemeView()
        case "p_badge": SBXBadgeView()
        case "p_airdrop": PFXAirDropSettingsView()
        case "p_watch": PFXWatchPairingView()
        case "p_calltone": CFXCallToneView()
        case "p_transfer": PFXSettingsTransferView()
        case "p_refresh": DGZSystemRefreshView()
        case "t_sniffer": ASXAdSnifferView()
        case "t_slim": ASXDeepSlimmingView()
        case "t_ringtone": RMXRingtoneMakerView()
        case "t_vault": AVXAPFSVaultView()
        case "t_hub": RMXAppGroupHubView()
        case "t_voice": RMXVoiceMemosView()
        case "t_aidiag": DGZAppleIntelligenceDiagView()
        case "t_power": DGZPowerTelemetryView()
        case "t_crash": DGZCrashReportDiagView()
        case "e_personalization": PersonalizationHubView()
        case "e_gestalt": GestaltCardsView()
        case "e_keypad": KeypadThemeView()
        case "e_supervised": SupervisedModeView()
        case "e_syssettings": SystemSettingsView()
        case "e_launch": LaunchArtworkView()
        case "e_wallpaper": WallpaperLabView(onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
        case "e_patches": PatchProjectsView(onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
        case "e_market": RepositoryNewView(onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
        case "e_sources": RepositorySourcesView(onOpenSettings: onOpenSettings, onOpenLogs: onOpenLogs)
        case "e_sounds": NotificationSoundView()
        case "e_backups": BackupCenterView()
        case "e_wifishare": WiFiShareView()
        case "e_adlock": AdCacheBlockerView()
        case "e_savebackups": AppSaveBackupView()
        case "e_filereplace": FileReplaceView()
        case "e_migration": MigrationView()
        case "e_logs": LogView()
        case "e_ack": AcknowledgementsView()
        default: Text("Not found")
        }
    }
}

struct HubItemRowLabel: View {
    let title: String
    let detail: String
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            AppRowIcon(systemName: icon)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Personalization studio pushed from FeatureHub. Does not wrap its own
/// `NavigationStack` because FeatureHub already provides one.
struct PersonalizationHubView: View {
    @Environment(\.appLanguage) private var language
    @State private var searchText = ""

    init() {}

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        List {
            if isSearching {
                let results = HubSearchCore.search(
                    HubCatalog.personalizationSections().flatMap { $0.items },
                    query: searchText,
                    textForKey: { language.text($0) }
                )
                Section {
                    if results.isEmpty {
                        Text(language.text("hub.search_empty"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(results) { item in
                            NavigationLink {
                                HubDestinationView(itemID: item.id)
                            } label: {
                                row(item)
                            }
                        }
                    }
                } header: {
                    Text(language.text("hub.search_results"))
                }
            } else {
                Section {
                    FXNoticeCard(
                        text: language.text("hub.sec.note"),
                        systemImage: "checkmark.shield",
                        tint: .blue
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                ForEach(HubCatalog.personalizationSections(), id: \.headerKey) { group in
                    Section {
                        ForEach(group.items) { item in
                            NavigationLink {
                                HubDestinationView(itemID: item.id)
                            } label: {
                                row(item)
                            }
                        }
                    } header: {
                        Text(language.text(group.headerKey))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(language.text("hub.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(language.text("hub.search_prompt"))
        )
    }

    private func row(_ item: HubSearchItem) -> some View {
        HubItemRowLabel(
            title: language.text(item.titleKey),
            detail: language.text(item.detailKey),
            icon: item.icon
        )
    }
}
