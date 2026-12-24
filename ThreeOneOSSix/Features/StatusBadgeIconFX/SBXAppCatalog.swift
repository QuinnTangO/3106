import UIKit

struct SBXInstalledApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let icon: UIImage?

    var id: String { bundleID }

    static func == (lhs: SBXInstalledApp, rhs: SBXInstalledApp) -> Bool {
        lhs.bundleID == rhs.bundleID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(bundleID)
    }
}

enum SBXAppCatalog {
    static func loadInstalledApps() -> [SBXInstalledApp] {
        let raw = installedAppInfo()
        let dict = raw as? [String: [String: Any]] ?? [:]
        var apps: [SBXInstalledApp] = []
        for (bundleID, info) in dict {
            guard SBXBadgeCore.validBundleID(bundleID) else { continue }
            let name = (info["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (bundleID.split(separator: ".").last.map(String.init) ?? bundleID)
            apps.append(SBXInstalledApp(bundleID: bundleID, name: name, icon: info["icon"] as? UIImage))
        }
        if apps.isEmpty {
            let fallback = (try? SBXBadgeStore.shared.loadBadges().badges) ?? []
            for item in fallback {
                apps.append(SBXInstalledApp(
                    bundleID: item.bundleID,
                    name: item.displayName,
                    icon: iconForBundleID(item.bundleID)
                ))
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func loadIcon(for bundleID: String, fallback: UIImage?) -> UIImage? {
        if let fallback { return fallback }
        return iconForBundleID(bundleID)
    }
}
