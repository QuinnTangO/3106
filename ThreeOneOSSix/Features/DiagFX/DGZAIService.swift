import CoreFoundation
import Darwin
import Foundation

struct DGZAIObservationSnapshot {
    var observations: [String: Bool?]
    var values: [String: String]
    var xpcInterrupted: Bool
    var interruptedBackend: String
}

struct DGZAINetworkProbeResult {
    var gccProbed: Bool = false
    var gccCountry: String = ""
    var gccLatencyMs: Int? = nil
    var tlsGuzzoniOK: Bool? = nil
    var tlsMaskAPIOK: Bool? = nil
}

enum DGZAIService {
    private typealias MGCopyAnswerFn = @convention(c) (CFString) -> Unmanaged<CFTypeRef>?

    private static let mgCopyAnswer: MGCopyAnswerFn? = {
        guard let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY | RTLD_LOCAL) else {
            return nil
        }
        guard let sym = dlsym(handle, "MGCopyAnswer") else {
            dlclose(handle)
            return nil
        }
        return unsafeBitCast(sym, to: MGCopyAnswerFn.self)
    }()

    private static func mgBool(_ key: String) -> Bool? {
        guard let fn = mgCopyAnswer else { return nil }
        guard let raw = fn(key as CFString)?.takeRetainedValue() else { return nil }
        let typeID = CFGetTypeID(raw)
        if typeID == CFBooleanGetTypeID() {
            return CFBooleanGetValue((raw as! CFBoolean))
        }
        if let num = raw as? NSNumber { return num.boolValue }
        return nil
    }

    private static func mgString(_ key: String) -> String? {
        guard let fn = mgCopyAnswer else { return nil }
        guard let raw = fn(key as CFString)?.takeRetainedValue() else { return nil }
        return raw as? String
    }

    static func isXPCInterrupted(_ error: Error) -> Bool {
        if let gf = error as? GrantFailure {
            if case .denied(let code, _, _) = gf, code == -4097 { return true }
            return error.localizedDescription == "sandbox.error.xpc_interrupted_4097"
        }
        let desc = error.localizedDescription
        return desc == "sandbox.error.xpc_interrupted_4097" || desc.contains("4097")
    }

    static func collectLocal() -> DGZAIObservationSnapshot {
        var obs: [String: Bool?] = [:]
        var values: [String: String] = [:]
        var xpcInterrupted = false
        let backend = SandboxAccess.backend.displayName

        // 1. Live MobileGestalt baseline (same keys as Erosion AppleIntelligenceDiagView).
        obs["ai_gate_enabled"] = mgBool("A62OafQ85EJAiiqKn4agtg")
        let regionCode = mgString("h63QSdBCiT/z0WU6rdQv6Q")
        if let rc = regionCode, !rc.isEmpty {
            values["region_code"] = rc
            obs["region_non_cn"] = (rc != "CH")
        } else {
            obs["region_non_cn"] = nil
        }
        if let gt = mgBool("iyfxmLogGVIaH7aEgqwcIA") {
            obs["green_tea_locked"] = gt
        } else {
            obs["green_tea_locked"] = nil
        }
        obs["siri_hub_conflict"] = mgBool("waGD2UTpntjbDXD1r3oALQ")
        if let prod = mgString("h9jDsbgj7xIVeIQ8S3/X3Q"), !prod.isEmpty {
            values["product_type"] = prod
        }

        let localeRegion = Locale.current.region?.identifier
        obs["locale_region_cn"] = localeRegion == "CN"
        obs["locale_region_us"] = localeRegion == "US"
        if let localeRegion { values["locale_region"] = localeRegion }

        // 2. Model & asset directory probes via read-only sandbox grants.
        // Each directory is independent: a denied grant marks that channel grey/unreadable
        // without aborting the remaining probes.
        let assetDirs = [
            (label: "translationd", path: "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.translationd"),
            (label: "mediaanalysisd", path: "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mediaanalysisd"),
            (label: "AssetsV2", path: "/private/var/MobileAsset/AssetsV2"),
        ]
        var readableDirs = 0
        var nonEmptyDirs: [String] = []
        for entry in assetDirs {
            if xpcInterrupted { break }
            do {
                let count: Int? = try SandboxAccess.withGrant(directory: entry.path, writable: false) {
                    var st = stat()
                    guard lstat(entry.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
                    guard let items = try? FileManager.default.contentsOfDirectory(atPath: entry.path) else { return nil }
                    return items.count
                }
                if let count {
                    readableDirs += 1
                    values["asset_\(entry.label)"] = "\(count)"
                    if count > 0 { nonEmptyDirs.append("\(entry.label)(\(count))") }
                }
            } catch {
                if isXPCInterrupted(error) {
                    xpcInterrupted = true
                    break
                }
                // Ordinary grant denial / unreadable under current backend: skip this lane.
            }
        }
        if !xpcInterrupted {
            obs["model_assets_readable"] = readableDirs > 0
            obs["model_assets_found"] = readableDirs > 0 ? !nonEmptyDirs.isEmpty : nil
            values["asset_summary"] = nonEmptyDirs.isEmpty ? "0" : nonEmptyDirs.joined(separator: ", ")
        }

        // 3. Free storage space (always readable inside our own sandbox container).
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let freeNum = attrs[.systemFreeSize] as? NSNumber {
            let freeGB = Double(truncating: freeNum) / 1_073_741_824.0
            values["free_gb"] = String(format: "%.1f", freeGB)
            obs["storage_sufficient"] = freeGB >= 8.0
        }

        // 4. Private frameworks loadability (dlopen + dlclose only; no private selector calls).
        let generativePath = "/System/Library/PrivateFrameworks/GenerativeModels.framework/GenerativeModels"
        if let h = dlopen(generativePath, RTLD_LAZY | RTLD_LOCAL) {
            dlclose(h)
            obs["framework_generative_loadable"] = true
        } else {
            obs["framework_generative_loadable"] = false
        }
        let intelPath = "/System/Library/PrivateFrameworks/IntelligenceKit.framework/IntelligenceKit"
        if let h = dlopen(intelPath, RTLD_LAZY | RTLD_LOCAL) {
            dlclose(h)
            obs["framework_intelligence_loadable"] = true
        } else {
            obs["framework_intelligence_loadable"] = false
        }

        return DGZAIObservationSnapshot(
            observations: obs,
            values: values,
            xpcInterrupted: xpcInterrupted,
            interruptedBackend: backend
        )
    }

    /// On-demand network probe — never runs silently in the background.
    /// Mirrors Erosion's gspe1-ssl.ls.apple.com/pep/gcc verdict and PCC endpoint checks.
    static func probeNetwork() async -> DGZAINetworkProbeResult {
        var result = DGZAINetworkProbeResult()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)

        let stamp = Int(Date().timeIntervalSince1970)
        if let gccURL = URL(string: "https://gspe1-ssl.ls.apple.com/pep/gcc?_af=\(stamp)") {
            var req = URLRequest(url: gccURL)
            req.httpMethod = "GET"
            let t0 = Date().timeIntervalSince1970
            if let (data, resp) = try? await session.data(for: req), resp is HTTPURLResponse {
                let ms = Int(((Date().timeIntervalSince1970 - t0) * 1000).rounded())
                let raw = (String(data: data, encoding: .utf8) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                result.gccProbed = true
                result.gccCountry = raw.isEmpty ? "EMPTY" : String(raw.prefix(8))
                result.gccLatencyMs = ms
            }
        }

        result.tlsGuzzoniOK = await canHandshake(urlString: "https://guzzoni.apple.com/", session: session)
        result.tlsMaskAPIOK = await canHandshake(urlString: "https://mask-api.icloud.com/", session: session)
        session.invalidateAndCancel()
        return result
    }

    private static func canHandshake(urlString: String, session: URLSession) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        do {
            let (_, resp) = try await session.data(for: req)
            return resp is HTTPURLResponse
        } catch {
            return false
        }
    }
}
