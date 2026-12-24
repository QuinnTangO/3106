import Foundation

/// Pure status model for the Apple Intelligence tri-channel verifier.
/// Foundation-only so the macOS policy harness can compile it directly.
enum DGZAICheckStatus: String, CaseIterable, Sendable {
    case pass
    case warn
    case fail
    case unknown

    var severity: Int {
        switch self {
        case .pass: return 0
        case .unknown: return 1
        case .warn: return 2
        case .fail: return 3
        }
    }

    static func worst(_ statuses: [DGZAICheckStatus]) -> DGZAICheckStatus {
        if statuses.contains(.fail) { return .fail }
        if statuses.contains(.warn) { return .warn }
        if statuses.contains(.pass) { return .pass }
        return .unknown
    }
}

enum DGZAIAction: String, CaseIterable, Sendable {
    case none
    case openRegionSettings
    case openSystemSettings
    case respring
    case runNetworkProbe
    case retryGrant
}

enum DGZAIChannelID: String, CaseIterable, Sendable {
    case baseline
    case network
    case runtime

    var titleKey: String {
        switch self {
        case .baseline: return "dgz.ai.ch.baseline.title"
        case .network: return "dgz.ai.ch.network.title"
        case .runtime: return "dgz.ai.ch.runtime.title"
        }
    }

    var subtitleKey: String {
        switch self {
        case .baseline: return "dgz.ai.ch.baseline.subtitle"
        case .network: return "dgz.ai.ch.network.subtitle"
        case .runtime: return "dgz.ai.ch.runtime.subtitle"
        }
    }
}

struct DGZAIItemResult: Equatable, Identifiable, Sendable {
    let id: String
    let channel: DGZAIChannelID
    let titleKey: String
    let status: DGZAICheckStatus
    let detailKey: String
    let detailArgs: [String]
    let action: DGZAIAction

    init(id: String, channel: DGZAIChannelID, titleKey: String, status: DGZAICheckStatus, detailKey: String, detailArgs: [String] = [], action: DGZAIAction = .none) {
        self.id = id
        self.channel = channel
        self.titleKey = titleKey
        self.status = status
        self.detailKey = detailKey
        self.detailArgs = detailArgs
        self.action = action
    }
}

struct DGZAIChannelResult: Equatable, Identifiable, Sendable {
    let id: DGZAIChannelID
    let status: DGZAICheckStatus
    let items: [DGZAIItemResult]
}

struct DGZAISummary: Equatable, Sendable {
    let overallStatus: DGZAICheckStatus
    let primaryBlockerItemID: String?
    let blockerChannel: DGZAIChannelID?

    var hasBlocker: Bool { primaryBlockerItemID != nil }
}

/// Pure rule engine: maps boolean observations collected by DGZAIService into
/// tri-channel item statuses, suggested actions and a prioritized blocker summary.
enum DGZAICore {
    static let observationKeys: [String] = [
        "ai_gate_enabled", "region_non_cn", "green_tea_locked", "siri_hub_conflict",
        "locale_region_cn", "locale_region_us",
        "gcc_probed", "tls_guzzoni_ok", "tls_mask_api_ok",
        "model_assets_readable", "model_assets_found", "storage_sufficient",
        "framework_generative_loadable", "framework_intelligence_loadable", "runtime_classes_present",
    ]

    static func evaluate(observations: [String: Bool?], values: [String: String] = [:]) -> [DGZAIChannelResult] {
        DGZAIChannelID.allCases.map { channel in
            let items = items(for: channel, observations: observations, values: values)
            return DGZAIChannelResult(id: channel, status: DGZAICheckStatus.worst(items.map(\.status)), items: items)
        }
    }

    static func summarize(_ channels: [DGZAIChannelResult]) -> DGZAISummary {
        let allItems = channels.flatMap(\.items)
        let overall = DGZAICheckStatus.worst(allItems.map(\.status))
        // Actionable failures/warnings win first; unknown items never mask a real fail/warn blocker.
        let pool = allItems.filter { $0.status == .fail || $0.status == .warn }
        let channelOrder = DGZAIChannelID.allCases
        let best = pool.min { lhs, rhs in
            if lhs.status.severity != rhs.status.severity {
                return lhs.status.severity > rhs.status.severity
            }
            let lIdx = channelOrder.firstIndex(of: lhs.channel) ?? 0
            let rIdx = channelOrder.firstIndex(of: rhs.channel) ?? 0
            if lIdx != rIdx { return lIdx < rIdx }
            let lItem = itemOrder(lhs.id)
            let rItem = itemOrder(rhs.id)
            if lItem != rItem { return lItem < rItem }
            return lhs.id < rhs.id
        }
        return DGZAISummary(overallStatus: overall, primaryBlockerItemID: best?.id, blockerChannel: best?.channel)
    }

    static func items(for channel: DGZAIChannelID, observations: [String: Bool?], values: [String: String] = [:]) -> [DGZAIItemResult] {
        switch channel {
        case .baseline: return baselineItems(observations)
        case .network: return networkItems(observations, values: values)
        case .runtime: return runtimeItems(observations, values: values)
        }
    }

    private static func itemOrder(_ itemID: String) -> Int {
        let keys = ["ai_gate", "region_code", "green_tea", "locale_region", "siri_hub",
                    "gcc_verdict", "pcc_guzzoni_tls", "pcc_relay_tls",
                    "model_assets", "free_storage", "framework_generative", "framework_intelligence", "inference_class"]
        return keys.firstIndex(of: itemID) ?? keys.count
    }

    private static func baselineItems(_ o: [String: Bool?]) -> [DGZAIItemResult] {
        var result: [DGZAIItemResult] = []

        let gate: DGZAIItemResult
        switch o["ai_gate_enabled"] ?? nil {
        case .some(true):
            gate = DGZAIItemResult(id: "ai_gate", channel: .baseline, titleKey: "dgz.ai.item.ai_gate.title", status: .pass, detailKey: "dgz.ai.item.ai_gate.pass")
        case .some(false):
            gate = DGZAIItemResult(id: "ai_gate", channel: .baseline, titleKey: "dgz.ai.item.ai_gate.title", status: .fail, detailKey: "dgz.ai.item.ai_gate.fail", action: .openRegionSettings)
        case .none:
            gate = DGZAIItemResult(id: "ai_gate", channel: .baseline, titleKey: "dgz.ai.item.ai_gate.title", status: .unknown, detailKey: "dgz.ai.item.unknown")
        }
        result.append(gate)

        let region: DGZAIItemResult
        switch o["region_non_cn"] ?? nil {
        case .some(true):
            region = DGZAIItemResult(id: "region_code", channel: .baseline, titleKey: "dgz.ai.item.region.title", status: .pass, detailKey: "dgz.ai.item.region.pass")
        case .some(false):
            region = DGZAIItemResult(id: "region_code", channel: .baseline, titleKey: "dgz.ai.item.region.title", status: .fail, detailKey: "dgz.ai.item.region.fail", action: .openRegionSettings)
        case .none:
            region = DGZAIItemResult(id: "region_code", channel: .baseline, titleKey: "dgz.ai.item.region.title", status: .warn, detailKey: "dgz.ai.item.region.unreadable", action: .retryGrant)
        }
        result.append(region)

        let greenTea: DGZAIItemResult
        switch o["green_tea_locked"] ?? nil {
        case .some(false):
            greenTea = DGZAIItemResult(id: "green_tea", channel: .baseline, titleKey: "dgz.ai.item.green_tea.title", status: .pass, detailKey: "dgz.ai.item.green_tea.pass")
        case .some(true):
            greenTea = DGZAIItemResult(id: "green_tea", channel: .baseline, titleKey: "dgz.ai.item.green_tea.title", status: .warn, detailKey: "dgz.ai.item.green_tea.warn", action: .openRegionSettings)
        case .none:
            greenTea = DGZAIItemResult(id: "green_tea", channel: .baseline, titleKey: "dgz.ai.item.green_tea.title", status: .unknown, detailKey: "dgz.ai.item.unknown")
        }
        result.append(greenTea)

        if (o["locale_region_cn"] ?? nil) == true {
            result.append(DGZAIItemResult(id: "locale_region", channel: .baseline, titleKey: "dgz.ai.item.locale.title", status: .warn, detailKey: "dgz.ai.item.locale.cn", action: .openSystemSettings))
        } else if (o["locale_region_us"] ?? nil) == true {
            result.append(DGZAIItemResult(id: "locale_region", channel: .baseline, titleKey: "dgz.ai.item.locale.title", status: .warn, detailKey: "dgz.ai.item.locale.us", action: .openSystemSettings))
        } else if (o["locale_region_cn"] ?? nil) != nil || (o["locale_region_us"] ?? nil) != nil {
            result.append(DGZAIItemResult(id: "locale_region", channel: .baseline, titleKey: "dgz.ai.item.locale.title", status: .pass, detailKey: "dgz.ai.item.locale.pass"))
        } else {
            result.append(DGZAIItemResult(id: "locale_region", channel: .baseline, titleKey: "dgz.ai.item.locale.title", status: .unknown, detailKey: "dgz.ai.item.unknown"))
        }

        let siriHub: DGZAIItemResult
        switch o["siri_hub_conflict"] ?? nil {
        case .some(true):
            siriHub = DGZAIItemResult(id: "siri_hub", channel: .baseline, titleKey: "dgz.ai.item.siri_hub.title", status: .fail, detailKey: "dgz.ai.item.siri_hub.fail", action: .openSystemSettings)
        case .some(false):
            siriHub = DGZAIItemResult(id: "siri_hub", channel: .baseline, titleKey: "dgz.ai.item.siri_hub.title", status: .pass, detailKey: "dgz.ai.item.siri_hub.pass")
        case .none:
            siriHub = DGZAIItemResult(id: "siri_hub", channel: .baseline, titleKey: "dgz.ai.item.siri_hub.title", status: .unknown, detailKey: "dgz.ai.item.unknown")
        }
        result.append(siriHub)
        return result
    }

    private static func networkItems(_ o: [String: Bool?], values: [String: String]) -> [DGZAIItemResult] {
        var result: [DGZAIItemResult] = []
        let gcc: DGZAIItemResult
        if (o["gcc_probed"] ?? nil) == true {
            let code = (values["gcc_country"] ?? "").uppercased()
            if code == "US" {
                gcc = DGZAIItemResult(id: "gcc_verdict", channel: .network, titleKey: "dgz.ai.item.gcc.title", status: .pass, detailKey: "dgz.ai.item.gcc.pass")
            } else if ["CN", "HK", "MO"].contains(code) {
                gcc = DGZAIItemResult(id: "gcc_verdict", channel: .network, titleKey: "dgz.ai.item.gcc.title", status: .fail, detailKey: "dgz.ai.item.gcc.fail", detailArgs: [code], action: .runNetworkProbe)
            } else {
                gcc = DGZAIItemResult(id: "gcc_verdict", channel: .network, titleKey: "dgz.ai.item.gcc.title", status: .warn, detailKey: "dgz.ai.item.gcc.other", detailArgs: [code.isEmpty ? "—" : code], action: .runNetworkProbe)
            }
        } else {
            gcc = DGZAIItemResult(id: "gcc_verdict", channel: .network, titleKey: "dgz.ai.item.gcc.title", status: .unknown, detailKey: "dgz.ai.item.gcc.not_probed", action: .runNetworkProbe)
        }
        result.append(gcc)

        result.append(DGZAIItemResult(
            id: "pcc_guzzoni_tls",
            channel: .network,
            titleKey: "dgz.ai.item.tls_guzzoni.title",
            status: triBool(o["tls_guzzoni_ok"] ?? nil),
            detailKey: triKey(o["tls_guzzoni_ok"] ?? nil, pass: "dgz.ai.item.tls.pass", fail: "dgz.ai.item.tls.warn", unknown: "dgz.ai.item.gcc.not_probed"),
            action: (o["tls_guzzoni_ok"] ?? nil) == false ? .runNetworkProbe : .none
        ))
        result.append(DGZAIItemResult(
            id: "pcc_relay_tls",
            channel: .network,
            titleKey: "dgz.ai.item.tls_mask.title",
            status: triBool(o["tls_mask_api_ok"] ?? nil),
            detailKey: triKey(o["tls_mask_api_ok"] ?? nil, pass: "dgz.ai.item.tls.pass", fail: "dgz.ai.item.tls.warn", unknown: "dgz.ai.item.gcc.not_probed"),
            action: (o["tls_mask_api_ok"] ?? nil) == false ? .runNetworkProbe : .none
        ))
        return result
    }

    private static func runtimeItems(_ o: [String: Bool?], values: [String: String]) -> [DGZAIItemResult] {
        var result: [DGZAIItemResult] = []

        let assets: DGZAIItemResult
        if (o["model_assets_readable"] ?? nil) == false {
            assets = DGZAIItemResult(id: "model_assets", channel: .runtime, titleKey: "dgz.ai.item.assets.title", status: .warn, detailKey: "dgz.common.channel_unavailable", action: .retryGrant)
        } else if (o["model_assets_found"] ?? nil) == true {
            assets = DGZAIItemResult(id: "model_assets", channel: .runtime, titleKey: "dgz.ai.item.assets.title", status: .pass, detailKey: "dgz.ai.item.assets.pass", detailArgs: [values["asset_summary"] ?? "—"])
        } else if (o["model_assets_found"] ?? nil) == false {
            assets = DGZAIItemResult(id: "model_assets", channel: .runtime, titleKey: "dgz.ai.item.assets.title", status: .warn, detailKey: "dgz.ai.item.assets.missing")
        } else {
            assets = DGZAIItemResult(id: "model_assets", channel: .runtime, titleKey: "dgz.ai.item.assets.title", status: .unknown, detailKey: "dgz.ai.item.unknown")
        }
        result.append(assets)

        let storageArgs = [values["free_gb"] ?? "—"]
        switch o["storage_sufficient"] ?? nil {
        case .some(true):
            result.append(DGZAIItemResult(id: "free_storage", channel: .runtime, titleKey: "dgz.ai.item.storage.title", status: .pass, detailKey: "dgz.ai.item.storage.pass", detailArgs: storageArgs))
        case .some(false):
            result.append(DGZAIItemResult(id: "free_storage", channel: .runtime, titleKey: "dgz.ai.item.storage.title", status: .warn, detailKey: "dgz.ai.item.storage.warn", detailArgs: storageArgs))
        case .none:
            result.append(DGZAIItemResult(id: "free_storage", channel: .runtime, titleKey: "dgz.ai.item.storage.title", status: .unknown, detailKey: "dgz.ai.item.unknown"))
        }

        if let fw = o["framework_generative_loadable"] ?? nil {
            result.append(DGZAIItemResult(id: "framework_generative", channel: .runtime, titleKey: "dgz.ai.item.fw_generative.title", status: fw ? .pass : .warn, detailKey: fw ? "dgz.ai.item.fw.pass" : "dgz.ai.item.fw.warn"))
        }
        if let fw = o["framework_intelligence_loadable"] ?? nil {
            result.append(DGZAIItemResult(id: "framework_intelligence", channel: .runtime, titleKey: "dgz.ai.item.fw_intelligence.title", status: fw ? .pass : .warn, detailKey: fw ? "dgz.ai.item.fw.pass" : "dgz.ai.item.fw.warn"))
        }
        if let cls = o["runtime_classes_present"] ?? nil {
            result.append(DGZAIItemResult(id: "inference_class", channel: .runtime, titleKey: "dgz.ai.item.runtime_cls.title", status: cls ? .pass : .warn, detailKey: cls ? "dgz.ai.item.runtime_cls.pass" : "dgz.ai.item.runtime_cls.warn"))
        }
        return result
    }

    private static func triBool(_ value: Bool?) -> DGZAICheckStatus {
        switch value {
        case .some(true): return .pass
        case .some(false): return .warn
        case .none: return .unknown
        }
    }

    private static func triKey(_ value: Bool?, pass: String, fail: String, unknown: String) -> String {
        switch value {
        case .some(true): return pass
        case .some(false): return fail
        case .none: return unknown
        }
    }
}
