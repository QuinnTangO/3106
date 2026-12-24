import Foundation

enum DGZCrashCategory: String, CaseIterable, Identifiable, Sendable {
    case kernelPanic
    case jetsam
    case appCrash
    case other

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .kernelPanic: return "dgz.crash.cat.panic"
        case .jetsam: return "dgz.crash.cat.jetsam"
        case .appCrash: return "dgz.crash.cat.crash"
        case .other: return "dgz.crash.cat.other"
        }
    }
}

enum DGZCrashFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case kernelPanic
    case jetsam
    case appCrash

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .all: return "dgz.crash.filter.all"
        case .kernelPanic: return "dgz.crash.cat.panic"
        case .jetsam: return "dgz.crash.cat.jetsam"
        case .appCrash: return "dgz.crash.cat.crash"
        }
    }

    func matches(_ category: DGZCrashCategory) -> Bool {
        switch self {
        case .all: return true
        case .kernelPanic: return category == .kernelPanic
        case .jetsam: return category == .jetsam
        case .appCrash: return category == .appCrash
        }
    }
}

struct DGZIPSReport: Equatable, Sendable {
    let name: String
    let bugType: String
    let timestamp: String
    let osVersion: String
    let reasonText: String
    let terminationReason: String
    let exceptionSummary: String
    let exceptionCodes: String
    let isJetsam: Bool
    let isKernelPanic: Bool
    let category: DGZCrashCategory
    let topFrames: [String]
}

enum DGZCrashCore {
    /// Parses Apple's two-part `.ips` format: first line JSON metadata, remainder JSON body.
    /// Invalid metadata line returns nil; missing or damaged body degrades to metadata-only
    /// (or plain-text panic body when it clearly contains panic output).
    static func parseIPS(_ data: Data, fileName: String = "", fromPanicsDirectory: Bool = false) -> DGZIPSReport? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let header: [String: Any]
        var body: [String: Any] = [:]

        if let nl = text.firstIndex(of: "\n") {
            let headerLine = text[..<nl].trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard let hData = headerLine.data(using: .utf8),
                  let hObj = try? JSONSerialization.jsonObject(with: hData),
                  let hDict = hObj as? [String: Any] else {
                return nil
            }
            header = hDict
            let rest = String(text[text.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty, let bData = rest.data(using: .utf8),
               let bObj = try? JSONSerialization.jsonObject(with: bData),
               let bDict = bObj as? [String: Any] {
                body = bDict
            } else if fromPanicsDirectory || rest.lowercased().contains("panic") {
                body = ["panicString": rest]
            }
        } else {
            // Single-line JSON object (metadata-only report) — degrade gracefully; non-JSON fails.
            guard let hObj = try? JSONSerialization.jsonObject(with: data), let hDict = hObj as? [String: Any] else {
                return nil
            }
            header = hDict
        }

        let name = stringValue(header["app_name"]) ?? stringValue(header["name"])
            ?? stringValue(body["name"]) ?? stringValue(body["procName"]) ?? stringValue(header["procName"]) ?? ""
        let bugType = stringValue(header["bug_type"]) ?? stringValue(body["bug_type"]) ?? ""
        let timestamp = stringValue(header["timestamp"]) ?? stringValue(body["captureTime"]) ?? stringValue(body["timestamp"]) ?? ""
        let osVersion = stringValue(header["os_version"]) ?? stringValue(body["os_version"]) ?? stringValue(body["productVersion"]) ?? ""

        let category = classify(
            bugType: bugType,
            metadata: header,
            body: body,
            fileName: fileName,
            fromPanicsDirectory: fromPanicsDirectory
        )
        let terminationReason = extractTerminationReason(body: body)
        let exceptionSummary = extractExceptionSummary(body: body)
        let exceptionCodes = extractExceptionCodes(body: body)
        let reasonText = extractReasonText(body: body, terminationReason: terminationReason, exceptionSummary: exceptionSummary)
        let frames = extractTopFrames(body: body, metadata: header)

        return DGZIPSReport(
            name: name,
            bugType: bugType,
            timestamp: timestamp,
            osVersion: osVersion,
            reasonText: reasonText,
            terminationReason: terminationReason,
            exceptionSummary: exceptionSummary,
            exceptionCodes: exceptionCodes,
            isJetsam: category == .jetsam,
            isKernelPanic: category == .kernelPanic,
            category: category,
            topFrames: frames
        )
    }

    /// Two-arg convenience form matching the upstream rule contract.
    static func classify(bugType: String, body: [String: Any]) -> DGZCrashCategory {
        classify(bugType: bugType, metadata: [:], body: body, fileName: "", fromPanicsDirectory: false)
    }

    static func classify(bugType: String, metadata: [String: Any], body: [String: Any], fileName: String = "", fromPanicsDirectory: Bool = false) -> DGZCrashCategory {
        let panicString = stringValue(body["panicString"]) ?? ""
        let osHeader = (stringValue(metadata["os_version"]) ?? "").lowercased()

        let lowerFile = fileName.lowercased()

        // 1. Kernel panic / watchdog restart signals.
        // Upstream Erosion: bug_type 210 or fileName contains "panic" => 内核 Panic / 看门狗重启.
        if fromPanicsDirectory || !panicString.isEmpty || bugType == "115" || bugType == "210"
            || osHeader.contains("kernel panic") || lowerFile.contains("panic") {
            return .kernelPanic
        }

        // 2. Jetsam OOM / memory-pressure kill signals.
        // Note: Erosion maps bug_type 298 (JetsamEvent) to jetsam (CrashDiagnosticsView.swift:331).
        // Explicit JETSAM namespace/reasons take precedence over generic numeric panic buckets.
        let term = body["termination"] as? [String: Any]
        let ns = (stringValue(term?["namespace"]) ?? stringValue(body["namespace"]) ?? "").uppercased()
        let reasonsJoined = terminationReasonsText(term)
        let reasonsLower = reasonsJoined.lowercased()
        let lowerName = fileName.lowercased()
        let looksJetsam = ns.contains("JETSAM")
            || bugType == "298"
            || lowerName.contains("jetsam")
            || reasonsLower.contains("jetsam")
            || reasonsLower.contains("per-process-limit")
            || reasonsLower.contains("vm-pageshortage")
            || reasonsLower.contains("memory-pressure")
            || reasonsLower.contains("low-memory")
            || reasonsLower.contains("memory")
            || (stringValue(body["largestProcess"]) != nil && body["processes"] is [Any])
        if looksJetsam { return .jetsam }

        // 3. Application crash: Erosion CrashDiagnosticsView maps bug_type 309 and 109 to crash
        // (modern iOS app .ips crash reports use bug_type 309). Kernel 109 panics carrying
        // panicString were already caught by step 1 above.
        let exc = body["exception"] as? [String: Any]
        let excType = stringValue(exc?["type"]) ?? stringValue(body["exceptionType"]) ?? ""
        let excSignal = stringValue(exc?["signal"]) ?? stringValue(body["signal"]) ?? ""
        let codesText = extractExceptionCodes(body: body)
        let upperCodes = codesText.uppercased()
        if bugType == "309" || bugType == "109" || ns == "SIGNAL"
            || excType.uppercased().contains("EXC_")
            || ["SIGABRT", "SIGSEGV", "SIGBUS", "SIGILL", "SIGTRAP"].contains(excSignal.uppercased())
            || upperCodes.contains("EXC_CRASH") || upperCodes.contains("EXC_BAD_ACCESS")
            || upperCodes.contains("SIGABRT") || upperCodes.contains("SIGSEGV") || upperCodes.contains("SIGBUS") {
            return .appCrash
        }

        return .other
    }

    static func extractTopFrames(body: [String: Any], metadata: [String: Any] = [:]) -> [String] {
        var images: [String] = []
        if let arr = body["usedImages"] as? [[String: Any]] {
            for item in arr {
                if let nm = stringValue(item["name"]), !nm.isEmpty {
                    images.append(nm)
                } else if let p = stringValue(item["path"]), !p.isEmpty {
                    images.append((p as NSString).lastPathComponent)
                } else {
                    images.append("?")
                }
            }
        }

        let threads = body["threads"] as? [[String: Any]] ?? []
        let faultIndex = intValue(metadata["faultingThread"]) ?? intValue(body["faultingThread"])
        var rawFrames: [[String: Any]] = []
        if let fi = faultIndex, fi >= 0, fi < threads.count,
           let frames = threads[fi]["frames"] as? [[String: Any]], !frames.isEmpty {
            rawFrames = frames
        } else {
            for t in threads {
                if let frames = t["frames"] as? [[String: Any]], !frames.isEmpty {
                    rawFrames = frames
                    break
                }
            }
        }
        if rawFrames.isEmpty, let excFrames = body["lastExceptionBacktrace"] as? [[String: Any]] {
            rawFrames = excFrames
        }

        var result: [String] = []
        for f in rawFrames {
            if result.count >= 5 { break }
            let symbol = stringValue(f["symbol"]) ?? ""
            var image = stringValue(f["image_name"]) ?? stringValue(f["image"]) ?? ""
            if image.isEmpty, let idx = intValue(f["imageIndex"]), idx >= 0, idx < images.count {
                image = images[idx]
            }
            let offset = f["imageOffset"] ?? f["image_offset"]
            let line: String
            if !symbol.isEmpty {
                line = image.isEmpty ? symbol : "\(symbol) (\(image))"
            } else if !image.isEmpty {
                if let off = intValue(offset) {
                    line = "\(image) + 0x" + String(off, radix: 16)
                } else {
                    line = image
                }
            } else {
                continue
            }
            result.append(line)
        }
        return result
    }

    private static func terminationReasonsText(_ term: [String: Any]?) -> String {
        guard let term else { return "" }
        var parts: [String] = []
        if let arr = term["reasons"] as? [Any] {
            for r in arr {
                if let s = stringValue(r), !s.isEmpty { parts.append(s) }
            }
        }
        if let reason = stringValue(term["reason"]), !reason.isEmpty { parts.append(reason) }
        return parts.joined(separator: "; ")
    }

    private static func extractTerminationReason(body: [String: Any]) -> String {
        let term = body["termination"] as? [String: Any]
        let joined = terminationReasonsText(term)
        if !joined.isEmpty { return joined }
        if let ind = stringValue(term?["indicator"]), !ind.isEmpty {
            let ns = stringValue(term?["namespace"]) ?? ""
            return ns.isEmpty ? ind : "\(ns) \(ind)"
        }
        return stringValue(term?["namespace"]) ?? ""
    }

    private static func extractExceptionSummary(body: [String: Any]) -> String {
        guard let exc = body["exception"] as? [String: Any] else {
            return stringValue(body["exceptionCodes"]) ?? ""
        }
        var parts: [String] = []
        for k in ["type", "signal", "subtype"] {
            if let v = stringValue(exc[k]), !v.isEmpty { parts.append(v) }
        }
        if let codes = stringValue(exc["codes"] ?? exc["code"]), !codes.isEmpty {
            parts.append(codes)
        }
        return parts.joined(separator: " · ")
    }

    private static func extractExceptionCodes(body: [String: Any]) -> String {
        if let s = stringValue(body["exceptionCodes"]), !s.isEmpty { return s }
        if let exc = body["exception"] as? [String: Any], let s = stringValue(exc["codes"] ?? exc["code"]), !s.isEmpty {
            return s
        }
        return ""
    }

    private static func extractReasonText(body: [String: Any], terminationReason: String, exceptionSummary: String) -> String {
        if let p = stringValue(body["panicString"]), !p.isEmpty {
            let firstLine = p.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? p
            let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
            return String(trimmed.prefix(180))
        }
        if let r = stringValue(body["reason"]), !r.isEmpty { return String(r.prefix(240)) }
        if !terminationReason.isEmpty { return String(terminationReason.prefix(240)) }
        if !exceptionSummary.isEmpty { return exceptionSummary }
        return ""
    }

    private static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }
}
