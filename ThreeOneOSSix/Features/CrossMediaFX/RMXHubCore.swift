import Foundation

/// Pure templates and escaping for cross-container routing rules and Safari bookmarks.
/// Foundation-only so it can be verified by the macOS test harness.
enum RMXHubCore {
    static let defaultModuleName = "3106"
    static let defaultPolicyName = "PROXY"
    static let maxPolicyNameLength = 64

    /// Exact proxy App Group identifiers recognized by upstream AppGroupHubView.
    static let knownProxyGroupMap: [String: String] = [
        "group.com.nssurge.inc.surge-ios": "Surge",
        "group.com.nssurge.inc.surge-ios-tf": "Surge (TestFlight)",
        "group.com.liguangming.Shadowrocket": "Shadowrocket (小火箭)",
        "group.com.luo.quantumult-x": "Quantumult X (圈 X)",
        "group.com.loon.loon": "Loon",
        "group.com.loon0x00.loon": "Loon",
        "group.ws.stash.app": "Stash"
    ]

    static let knownProxyGroupIdentifiers: [String] = [
        "group.com.nssurge.inc.surge-ios",
        "group.com.nssurge.inc.surge-ios-tf",
        "group.com.liguangming.Shadowrocket",
        "group.com.luo.quantumult-x",
        "group.com.loon.loon",
        "group.com.loon0x00.loon",
        "group.ws.stash.app"
    ]

    /// Domain groups behind the built-in template (useful for previews and tests).
    static let directCallAndSiriDomains: [String] = [
        "guzzoni.apple.com", "siri.apple.com", "dejavu.apple.com",
        "sequoia.apple.com", "smoot.apple.com"
    ]

    static let appleIntelligenceDomains: [String] = [
        "gspe1-ssl.ls.apple.com", "api-siri-prod.apple.com", "smp-device-content.apple.com",
        "issuer.apple.com", "ropes.apple.com", "mask-api.icloud.com",
        "mask-api.fe2.apple-dns.net", "mask.icloud.com", "mask-h2.icloud.com",
        "app.apple.com", "apple-relay.apple.com", "apple-relay.mask.apple-dns.net",
        "apple-relay.cloudflare.com", "apple-carry-relay.cloudflare.com",
        "apple-relay.fastly-edge.com", "apple-relay.akamaized.net", "cp4.cloudflare.com"
    ]

    static let aiExtensionDomains: [String] = [
        "openai.com", "chatgpt.com", "sora.com", "oaistatic.com", "oaiusercontent.com",
        "chatgpt.livekit.cloud", "lens.google.com", "gemini.google.com",
        "gemini.gstatic.com", "generativelanguage.googleapis.com", "anthropic.com",
        "claude.ai", "claudeusercontent.com", "x.ai", "grok.com"
    ]

    static let builtInDomainGroups: [(name: String, domains: [String])] = [
        ("direct-siri-call", directCallAndSiriDomains),
        ("apple-intelligence", appleIntelligenceDomains),
        ("ai-extensions", aiExtensionDomains)
    ]

    /// Cleans a Surge/Stash policy group name: removes CR/LF, control characters,
    /// quotes, brackets, commas and YAML `#` comment starters; max length 64.
    static func sanitizePolicyName(_ raw: String) -> String {
        let disallowed = CharacterSet(charactersIn: "\"'`()[]{},#")
        let filtered = String(raw.unicodeScalars.filter { scalar in
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            return !disallowed.contains(scalar)
        })
        let trimmed = String(filtered.prefix(maxPolicyNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultPolicyName : trimmed
    }

    /// Cleans a module display name so YAML double-quoted strings and Surge header
    /// lines stay on a single line and never break out of the template.
    static func sanitizeModuleName(_ raw: String, maxLength: Int = 60) -> String {
        let disallowed = CharacterSet(charactersIn: "\"`")
        let filtered = String(raw.unicodeScalars.filter { scalar in
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            return !disallowed.contains(scalar) && scalar != "/" && scalar != "\\"
        })
        let trimmed = String(filtered.prefix(max(1, maxLength)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultModuleName : trimmed
    }

    /// Normalizes one user-supplied extra domain. Returns nil for invalid input.
    static func sanitizeDomain(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
        }
        if text.hasPrefix("*.") {
            text = String(text.dropFirst(2))
        }
        if let slashIndex = text.firstIndex(where: { $0 == "/" || $0 == ":" }) {
            text = String(text[..<slashIndex])
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !text.isEmpty, text.count <= 253 else { return nil }
        guard text.range(of: "..", options: .literal) == nil else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return text
    }

    private static func extraSurgeRuleLines(domains: [String], policy: String) -> [String] {
        let builtIn = Set(directCallAndSiriDomains + appleIntelligenceDomains + aiExtensionDomains)
        var seen = builtIn
        var lines: [String] = []
        for raw in domains {
            guard let domain = sanitizeDomain(raw), !seen.contains(domain) else { continue }
            seen.insert(domain)
            lines.append("DOMAIN-SUFFIX,\(domain),\(policy)")
        }
        return lines
    }

    /// Surge `.sgmodule` template ported from upstream HEAD `buildSGModuleContent`.
    /// Only the module name, policy group and category branding change; no upstream
    /// product name remains in generated output.
    static func buildSurgeModule(
        name: String = defaultModuleName,
        domains: [String] = [],
        policy: String = defaultPolicyName
    ) -> String {
        let cleanName = sanitizeModuleName(name)
        let cleanPolicy = sanitizePolicyName(policy)
        let extraLines = extraSurgeRuleLines(domains: domains, policy: cleanPolicy)
        let extraBlock = extraLines.isEmpty ? "" : "\n\n# Extra domains\n" + extraLines.joined(separator: "\n")

        return """
        #!name=\(cleanName)
        #!desc=由 3106 生成：保持国行 Siri 与普通话询问来电原因 (guzzoni) 真实 IP 直连，同时将 Apple Intelligence 隐私云计算、区域定位校验与视觉智能置顶分流至 \(cleanPolicy)。
        #!category=3106

        [General]
        skip-proxy = %APPEND% guzzoni.apple.com
        always-real-ip = %APPEND% guzzoni.apple.com, *.guzzoni.apple.com, *.siri.apple.com

        [Rule]
        # 1. 国行 Siri 语音主网关与普通话来电询问必须真实 IP 直连（严禁走代理）
        DOMAIN-SUFFIX,guzzoni.apple.com,DIRECT
        DOMAIN-SUFFIX,siri.apple.com,DIRECT
        DOMAIN,dejavu.apple.com,DIRECT
        DOMAIN,sequoia.apple.com,DIRECT
        DOMAIN-SUFFIX,smoot.apple.com,DIRECT

        # 2. Apple Intelligence 区域定位校验、PCC 隐私计算中继与匿名令牌签发（请使用支持 UDP/QUIC 的低并发干净美区节点）
        DOMAIN,gspe1-ssl.ls.apple.com,\(cleanPolicy)
        DOMAIN,api-siri-prod.apple.com,\(cleanPolicy)
        DOMAIN-SUFFIX,smp-device-content.apple.com,\(cleanPolicy)
        DOMAIN-SUFFIX,issuer.apple.com,\(cleanPolicy)
        DOMAIN-SUFFIX,ropes.apple.com,\(cleanPolicy)
        DOMAIN,mask-api.icloud.com,\(cleanPolicy)
        DOMAIN,mask-api.fe2.apple-dns.net,\(cleanPolicy)
        DOMAIN,mask.icloud.com,\(cleanPolicy)
        DOMAIN,mask-h2.icloud.com,\(cleanPolicy)
        DOMAIN-SUFFIX,app.apple.com,\(cleanPolicy)
        DOMAIN-SUFFIX,apple-relay.apple.com,\(cleanPolicy)
        DOMAIN,apple-relay.mask.apple-dns.net,\(cleanPolicy)
        DOMAIN-SUFFIX,apple-relay.cloudflare.com,\(cleanPolicy)
        DOMAIN,apple-carry-relay.cloudflare.com,\(cleanPolicy)
        DOMAIN-SUFFIX,apple-relay.fastly-edge.com,\(cleanPolicy)
        DOMAIN-SUFFIX,apple-relay.akamaized.net,\(cleanPolicy)
        DOMAIN-SUFFIX,cp4.cloudflare.com,\(cleanPolicy)

        # 3. Siri ChatGPT 扩展与视觉智能（提问 + Google 识图）
        DOMAIN-SUFFIX,openai.com,\(cleanPolicy)
        DOMAIN-SUFFIX,chatgpt.com,\(cleanPolicy)
        DOMAIN-SUFFIX,sora.com,\(cleanPolicy)
        DOMAIN-SUFFIX,oaistatic.com,\(cleanPolicy)
        DOMAIN-SUFFIX,oaiusercontent.com,\(cleanPolicy)
        DOMAIN-SUFFIX,chatgpt.livekit.cloud,\(cleanPolicy)
        DOMAIN,lens.google.com,\(cleanPolicy)
        DOMAIN-SUFFIX,gemini.google.com,\(cleanPolicy)
        DOMAIN,gemini.gstatic.com,\(cleanPolicy)
        DOMAIN,generativelanguage.googleapis.com,\(cleanPolicy)
        DOMAIN-SUFFIX,anthropic.com,\(cleanPolicy)
        DOMAIN-SUFFIX,claude.ai,\(cleanPolicy)
        DOMAIN-SUFFIX,claudeusercontent.com,\(cleanPolicy)
        DOMAIN-SUFFIX,x.ai,\(cleanPolicy)
        DOMAIN-SUFFIX,grok.com,\(cleanPolicy)\(extraBlock)
        """
    }

    /// Stash `.stoverride` YAML template ported from upstream HEAD `buildStashOverrideContent`.
    static func buildStashOverride(
        name: String = defaultModuleName,
        domains: [String] = [],
        policy: String = defaultPolicyName
    ) -> String {
        let cleanName = sanitizeModuleName(name)
        let cleanPolicy = sanitizePolicyName(policy)
        let extraLines = extraSurgeRuleLines(domains: domains, policy: cleanPolicy)
            .map { "  - \($0)" }
        let extraBlock = extraLines.isEmpty ? "" : "\n\n  # Extra domains\n" + extraLines.joined(separator: "\n")

        return """
        name: "\(cleanName)"
        desc: "保持国行 Siri 与普通话询问来电原因 (guzzoni) 真实 IP 直连，同时将 Apple Intelligence 隐私云计算、定位准入与视觉智能置顶分流至 \(cleanPolicy)（请确保所选美区节点已开启 udp: true）。"

        dns:
          fake-ip-filter:
            - "guzzoni.apple.com"
            - "+.guzzoni.apple.com"
            - "+.siri.apple.com"
            - "dejavu.apple.com"
            - "sequoia.apple.com"
            - "+.smoot.apple.com"
            - "+.push.apple.com"
            - "gspe1-ssl.ls.apple.com"
            - "api-siri-prod.apple.com"
            - "+.issuer.apple.com"
            - "+.ropes.apple.com"
            - "mask-api.icloud.com"
            - "mask-api.fe2.apple-dns.net"
            - "mask.icloud.com"
            - "mask-h2.icloud.com"
            - "+.app.apple.com"
            - "+.apple-relay.apple.com"
            - "apple-relay.mask.apple-dns.net"
            - "+.apple-relay.cloudflare.com"
            - "apple-carry-relay.cloudflare.com"
            - "+.apple-relay.fastly-edge.com"
            - "+.apple-relay.akamaized.net"

        rules:
          # 1. 国行 Siri 语音主网关与普通话来电询问必须真实 IP 直连（严禁走代理）
          - DOMAIN-SUFFIX,guzzoni.apple.com,DIRECT
          - DOMAIN-SUFFIX,siri.apple.com,DIRECT
          - DOMAIN,dejavu.apple.com,DIRECT
          - DOMAIN,sequoia.apple.com,DIRECT
          - DOMAIN-SUFFIX,smoot.apple.com,DIRECT

          # 2. Apple Intelligence 区域定位校验、PCC 隐私计算中继与匿名令牌签发（置顶防 GEOSITE,apple,DIRECT 抢行）
          - DOMAIN,gspe1-ssl.ls.apple.com,\(cleanPolicy)
          - DOMAIN,api-siri-prod.apple.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,smp-device-content.apple.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,issuer.apple.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,ropes.apple.com,\(cleanPolicy)
          - DOMAIN,mask-api.icloud.com,\(cleanPolicy)
          - DOMAIN,mask-api.fe2.apple-dns.net,\(cleanPolicy)
          - DOMAIN,mask.icloud.com,\(cleanPolicy)
          - DOMAIN,mask-h2.icloud.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,app.apple.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,apple-relay.apple.com,\(cleanPolicy)
          - DOMAIN,apple-relay.mask.apple-dns.net,\(cleanPolicy)
          - DOMAIN-SUFFIX,apple-relay.cloudflare.com,\(cleanPolicy)
          - DOMAIN,apple-carry-relay.cloudflare.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,apple-relay.fastly-edge.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,apple-relay.akamaized.net,\(cleanPolicy)
          - DOMAIN-SUFFIX,cp4.cloudflare.com,\(cleanPolicy)

          # 3. Siri ChatGPT 扩展与视觉智能（提问 + Google 识图）
          - DOMAIN-SUFFIX,openai.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,chatgpt.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,sora.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,oaistatic.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,oaiusercontent.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,chatgpt.livekit.cloud,\(cleanPolicy)
          - DOMAIN,lens.google.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,gemini.google.com,\(cleanPolicy)
          - DOMAIN,gemini.gstatic.com,\(cleanPolicy)
          - DOMAIN,generativelanguage.googleapis.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,anthropic.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,claude.ai,\(cleanPolicy)
          - DOMAIN-SUFFIX,claudeusercontent.com,\(cleanPolicy)
          - DOMAIN-SUFFIX,x.ai,\(cleanPolicy)
          - DOMAIN-SUFFIX,grok.com,\(cleanPolicy)\(extraBlock)
        """
    }

    /// Escapes `&`, `<`, `>`, `"`, `'` for safe HTML text and attribute contexts.
    static func escapeHTML(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Standard Netscape bookmark file HTML (`NETSCAPE-Bookmark-file-1`).
    static func buildBookmarksHTML(items: [(title: String, url: String)]) -> String {
        var lines = [
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
            "<!-- This is an automatically generated file. -->",
            "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
            "<TITLE>Bookmarks</TITLE>",
            "<H1>Bookmarks</H1>",
            "<DL><p>"
        ]
        for item in items {
            let cleanURL = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanURL.isEmpty else { continue }
            let title = item.title.isEmpty ? cleanURL : item.title
            lines.append("    <DT><A HREF=\"\(escapeHTML(cleanURL))\">\(escapeHTML(title))</A>")
        }
        lines.append("</DL><p>")
        return lines.joined(separator: "\n") + "\n"
    }
}
