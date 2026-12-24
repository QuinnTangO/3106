import AppIntents
import Foundation

@available(iOS 16.0, *)
struct SBXBadgeAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "App")
    static var defaultQuery = SBXBadgeAppEntityQuery()

    let id: String
    let displayName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(displayName)", subtitle: "\(id)")
    }
}

@available(iOS 16.0, *)
struct SBXBadgeAppEntityQuery: EntityStringQuery {
    private func loadAll() async -> [SBXBadgeAppEntity] {
        await Task.detached(priority: .userInitiated) { () -> [SBXBadgeAppEntity] in
            let raw = installedAppInfo()
            let dict = raw as? [String: [String: Any]] ?? [:]
            var entities: [SBXBadgeAppEntity] = dict.map { bundleID, info in
                let name = (info["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (bundleID.split(separator: ".").last.map(String.init) ?? bundleID)
                return SBXBadgeAppEntity(id: bundleID, displayName: name)
            }
            if entities.isEmpty {
                // Fallback to badge-bearing DB identifiers if LaunchServices lookup failed.
                let badgeItems = (try? SBXBadgeStore.shared.loadBadges().badges) ?? []
                entities = badgeItems.map { SBXBadgeAppEntity(id: $0.bundleID, displayName: $0.displayName) }
            }
            return entities.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }.value
    }

    func entities(for identifiers: [String]) async throws -> [SBXBadgeAppEntity] {
        let all = await loadAll()
        let map = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.map { id in
            map[id] ?? SBXBadgeAppEntity(
                id: id,
                displayName: id.split(separator: ".").last.map(String.init) ?? id
            )
        }
    }

    func entities(matching string: String) async throws -> [SBXBadgeAppEntity] {
        let all = await loadAll()
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    func suggestedEntities() async throws -> [SBXBadgeAppEntity] {
        await loadAll()
    }
}

@available(iOS 16.0, *)
struct SBXClearAppBadgeIntent: AppIntent {
    static var title: LocalizedStringResource = "Clear App Badge"
    static var description = IntentDescription("Clears the Home Screen red notification badge for a single app.")
    static let openAppWhenRun = false

    @Parameter(title: "App")
    var app: SBXBadgeAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Clear badge for \(\.$app)")
    }

    init() {}

    init(app: SBXBadgeAppEntity) {
        self.app = app
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let bundleID = app.id
        try SBXBadgeStore.shared.setBadge(input: "", for: bundleID)
        return .result(dialog: IntentDialog(stringLiteral: "Badge data cleared. Refresh the Home Screen to apply."))
    }
}

@available(iOS 16.0, *)
struct SBXClearAllBadgesIntent: AppIntent {
    static var title: LocalizedStringResource = "Clear All App Badges"
    static var description = IntentDescription("Clears all Home Screen red notification badges.")
    static let openAppWhenRun = false

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try SBXBadgeStore.shared.clearAllBadges()
        return .result(dialog: IntentDialog(stringLiteral: "All badge data cleared. Refresh the Home Screen to apply."))
    }
}

@available(iOS 16.0, *)
struct SBXBadgeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SBXClearAppBadgeIntent(),
            phrases: [
                "Clear app badge in \(.applicationName)",
                "Clear an icon badge with \(.applicationName)",
            ],
            shortTitle: "Clear App Badge",
            systemImageName: "app.badge"
        )
        AppShortcut(
            intent: SBXClearAllBadgesIntent(),
            phrases: [
                "Clear all app badges in \(.applicationName)",
                "Clear all badges with \(.applicationName)",
            ],
            shortTitle: "Clear All App Badges",
            systemImageName: "bell.slash"
        )
    }
}
