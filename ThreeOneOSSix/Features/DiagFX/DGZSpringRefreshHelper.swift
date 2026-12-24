import Foundation

enum DGZRefreshModeKind: String, CaseIterable, Identifiable {
    case lightUI
    case neoSpring
    case rebootDevice

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .lightUI: return "dgz.refresh.mode.light.title"
        case .neoSpring: return "dgz.refresh.mode.neospring.title"
        case .rebootDevice: return "dgz.refresh.mode.reboot.title"
        }
    }

    var detailKey: String {
        switch self {
        case .lightUI: return "dgz.refresh.mode.light.detail"
        case .neoSpring: return "dgz.refresh.mode.neospring.detail"
        case .rebootDevice: return "dgz.refresh.mode.reboot.detail"
        }
    }

    /// 1 = mildest, 3 = full device power cycle.
    var impactLevel: Int {
        switch self {
        case .lightUI: return 1
        case .neoSpring: return 2
        case .rebootDevice: return 3
        }
    }
}

enum DGZSpringRefreshHelper {
    /// Pure user-level suggestions shown after refresh when the user enables
    /// the icon/badge cache hint option. Never touches system files.
    static func cacheHintKeys() -> [String] {
        [
            "dgz.refresh.cache.tip1",
            "dgz.refresh.cache.tip2",
            "dgz.refresh.cache.tip3",
        ]
    }

    static func postRefreshHintKey(shouldShowCacheHint: Bool, completedRefresh: Bool) -> String? {
        guard shouldShowCacheHint, completedRefresh else { return nil }
        return "dgz.refresh.cache.hint_box"
    }
}
