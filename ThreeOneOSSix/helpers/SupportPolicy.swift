import Foundation

/// What a finished kernel-chain attempt actually proved.
///
/// `full` means the outside-sandbox write probe passed. `limited` means kernel
/// R/W is established but the probe did not — the 3.2.6 fallback, which the
/// 3.2.7 guard turned into a hard failure on devices such as iOS 17.5.1 whose
/// .../Data/System directory is unreachable even after the escape.
enum KernelChainVerdict: Equatable {
    case full
    case limited
    case failed
}

enum KernelChainPolicy {
    /// Pure: call only after `kexploit_opa334()` succeeded. Below iOS 26 the
    /// kernel chain remains useful without a confirmed escape, so a failed
    /// probe degrades to `limited` instead of `failed`.
    static func verdict(
        major: Int,
        sandboxEscapeReturn: Int32,
        reachable: Bool
    ) -> KernelChainVerdict {
        // The write-read-delete probe is the stronger evidence: when it passes
        // the sandbox is demonstrably out of the way, even if sandbox_escape()
        // returned -1 because its own trailing probe sampled at a bad moment.
        if reachable { return .full }
        if major < 26 { return .limited }
        return .failed
    }
}

enum ExploitRetryPolicy {
    /// A manual tap is an explicit retry: the old guard refused every tap
    /// after `.failed`, which made the orange banner's "tap to run" prompt
    /// permanently inert. Running and already-succeeded states stay blocked.
    static func canStart(isRunning: Bool, isSuccess: Bool) -> Bool {
        !isRunning && !isSuccess
    }

    /// Kernel chains additionally require a supported device and a clean
    /// (non-dirty) kernel. After `g_kernel_corruption_started` fires, closing
    /// sprayed sockets can panic the kernel, so a dirty run is never retried.
    static func canStartKernelExploit(
        isRunning: Bool,
        isSuccess: Bool,
        supported: Bool,
        dirtyLockout: Bool
    ) -> Bool {
        !isRunning && !isSuccess && supported && !dirtyLockout
    }

    /// Pure dirty-kernel lockout check. Persisted across App relaunches with
    /// `kern.boottime`: a reboot changes boottime and lifts the lock, whereas
    /// merely force-quitting and relaunching the App leaves boottime unchanged.
    static func shouldBlockRetryForDirtyKernel(
        flag: Bool,
        savedBootTime: TimeInterval,
        currentBootTime: TimeInterval
    ) -> Bool {
        flag && savedBootTime > 0 &&
            abs(savedBootTime - currentBootTime) < 1.0
    }

    /// Argument-order convenience overload for call sites that group boottimes first.
    static func shouldBlockRetryForDirtyKernel(
        savedBootTime: TimeInterval,
        currentBootTime: TimeInterval,
        flag: Bool
    ) -> Bool {
        shouldBlockRetryForDirtyKernel(
            flag: flag,
            savedBootTime: savedBootTime,
            currentBootTime: currentBootTime
        )
    }
}

enum ExploitSupportPolicy {
    static let verifiedIOS17Range = "17.0–17.7.x"
    static let verifiedIOS18Range = "18.0–18.7.1"

    /// The iOS 18 release that closed the kernel exploit window.
    ///
    /// Apple fixed CVE-2025-43510 and CVE-2025-43520 — the bugs this project's
    /// kernel chain (DarkSword lineage) depends on — in iOS 18.7.2. Every
    /// later 18.x build is therefore unsupported by design, not by an
    /// oversight in the version table. Kept as a constant so the explanation
    /// shown to users cannot drift from the boundary enforced above.
    static let ios18KernelPatchedAt = "18.7.2"
    static let verifiedIOS26BadQueryRange = "26.0–26.6.1"
    static let verifiedIOS26WorseQueryRange = "26.7–26.7.3"

    /// Every 27.0–27.2 build is accepted unconditionally, so the range must
    /// stop at the minor version — writing "27.2.1" here would claim a patch
    /// boundary that `supportsWorseQuery` does not enforce.
    static let verifiedIOS27Range = "27.0–27.2"

    /// 27.3 is the only 27.x line that is build-gated, so it gets its own
    /// label. Rendering it inside `verifiedIOS27Range` would hide the fact
    /// that the boundary is a build number, not a version number.
    static let verifiedIOS27BuildGatedRange = "27.3 beta 1"

    static func supportsKernelExploit(
        major: Int,
        minor: Int,
        patch: Int,
        isA10: Bool = false
    ) -> Bool {
        guard minor >= 0, patch >= 0 else { return false }

        // A10 Fusion hangs inside the kernel chain on iOS 17. Refusing costs a
        // device that otherwise looks supported one capability; running it
        // costs a device-level hang that reboots the phone.
        if isA10 && major == 17 { return false }

        if major == 17 {
            return minor <= 7
        }

        if major == 18 {
            return minor < 7 || (minor == 7 && patch <= 1)
        }

        return false
    }

    /// Exact public release `(major, minor, patch, build)` combinations whose
    /// XNU layout matches the offsets selected in `offsets.m`. Beta, unlisted
    /// or out-of-branch builds fail closed before `offsets_init` writes any
    /// kernel memory. Kept in sync with `kAllowedKernelBuilds` in offsets.m.
    private static let kernelBuildAllowlist: [String: Set<String>] = [
        "17.0.0": ["21A329", "21A331"],
        "17.0.1": ["21A340"],
        "17.0.2": ["21A351"],
        "17.0.3": ["21A360"],
        "17.1.0": ["21B74"],
        "17.1.1": ["21B91"],
        "17.1.2": ["21B101"],
        "17.2.0": ["21C62"],
        "17.2.1": ["21C66"],
        "17.3.0": ["21D50"],
        "17.3.1": ["21D61"],
        "17.4.0": ["21E219"],
        "17.4.1": ["21E236", "21E237"],
        "17.5.0": ["21F79"],
        "17.5.1": ["21F90"],
        "17.6.0": ["21G80"],
        "17.6.1": ["21G93", "21G101"],
        "17.7.0": ["21H16"],
        "17.7.1": ["21H216"],
        "17.7.2": ["21H221"],
        "18.0.0": ["22A3354"],
        "18.0.1": ["22A3370"],
        "18.1.0": ["22B83"],
        "18.1.1": ["22B91"],
        "18.2.0": ["22C152", "22C154"],
        "18.2.1": ["22C161"],
        "18.3.0": ["22D63"],
        "18.3.1": ["22D72"],
        "18.3.2": ["22D82"],
        "18.4.0": ["22E240"],
        "18.4.1": ["22E252"],
        "18.5.0": ["22F76"],
        "18.6.0": ["22G86"],
        "18.6.1": ["22G90"],
        "18.6.2": ["22G100"],
        "18.7.0": ["22H20"],
        "18.7.1": ["22H31"]
    ]

    static func isKernelBuildAllowed(
        build: String,
        major: Int,
        minor: Int,
        patch: Int
    ) -> Bool {
        guard !build.isEmpty,
              supportsKernelExploit(major: major, minor: minor, patch: patch) else {
            return false
        }
        return kernelBuildAllowlist["\(major).\(minor).\(patch)"]?.contains(build) ?? false
    }

    /// Positive `hw.cpufamily` allowlist matching the SoC-specific branches in
    /// `offsets.m` (A12–A18, M1–M4, and A10 on iOS 18 only). Unknown families
    /// never fall back to the A12 baseline offsets.
    static func isKernelSoCFamilyAllowed(_ cpufamily: UInt32, major: Int) -> Bool {
        switch cpufamily {
        case 0x07d34b9f, // CPUFAMILY_ARM_VORTEX_TEMPEST (A12)
             0x462504d2, // CPUFAMILY_ARM_LIGHTNING_THUNDER (A13)
             0x1b588bb3, // CPUFAMILY_ARM_FIRESTORM_ICESTORM (A14/M1)
             0xda33d83d, // CPUFAMILY_ARM_BLIZZARD_AVALANCHE (A15/M2)
             0x8765edea, // CPUFAMILY_ARM_EVEREST_SAWTOOTH (A16)
             0x2876f5b5, // CPUFAMILY_ARM_COLL (A17)
             0x204526d0, // CPUFAMILY_ARM_TUPAI (A18)
             0x75d4acb9, // CPUFAMILY_ARM_TAHITI (A18 Pro)
             0xfa33415e, // CPUFAMILY_ARM_IBIZA (M3)
             0x6f5129ac: // CPUFAMILY_ARM_DONAN (M4)
            return major == 17 || major == 18
        case 0x67ceee93: // CPUFAMILY_ARM_HURRICANE (A10; iOS 17 hangs)
            return major == 18
        default:
            return false
        }
    }

    /// bad_query still works on the builds it was verified for; it is kept as
    /// the primary backend there because it also reaches System Data.
    static func supportsBadQuery(major: Int, minor: Int, patch: Int) -> Bool {
        guard major == 26, minor >= 0, patch >= 0 else { return false }
        return minor < 6 || (minor == 6 && patch <= 1)
    }

    /// Builds where worse_query was verified working on 27.3.
    ///
    /// The upstream 3105 line gated every 27.x build through a table like this.
    /// 3106 replaced it with a bare `minor <= 3`, which let 27.3 beta 2 and
    /// later through even though Apple patched worse_query there — WQ Files
    /// reports the patch landing in 27.3 beta 2 (24C5049d) and recommends
    /// staying on beta 1 (24C5037i). A version range alone cannot express
    /// "this specific build was verified"; an unlisted build must be refused,
    /// otherwise the UI shows "activated" while every grant fails.
    static let verifiedIOS27Builds: [String] = [
        "24C5037i"   // iOS 27.3 beta 1 — operator-verified on hardware
    ]

    /// iOS 27.3 builds where the `hotd0g` sandbox backend is the verified
    /// path. worse_query was patched in 27.3 beta 2 (24C5049d); 24C69 is the
    /// 27.3 RC release build (ipsw.me, 2026-12-14). hotd0g covers iOS
    /// 15.0–27.3 RC, but same as worse_query an unlisted build is refused —
    /// only builds that were verified are allowed to claim support.
    static let verifiedIOS27HotD0gRange = "27.3 RC"
    static let verifiedIOS27HotD0gBuilds: [String] = [
        "24C69"   // iOS 27.3 RC — hotd0g backend (issue #3)
    ]

    /// One-line label for the build-gated 27.3 row: beta 1 goes through
    /// worse_query, RC through hotd0g. Shared by Settings and Onboarding so
    /// the two hand-written copies cannot drift.
    static var ios27BuildGatedDisplayValue: String {
        "\(verifiedIOS27BuildGatedRange) · \(verifiedIOS27Builds.joined(separator: ", ")) / \(verifiedIOS27HotD0gRange) · \(verifiedIOS27HotD0gBuilds.joined(separator: ", "))"
    }

    /// Route policy (boundary confirmed by operator): iOS ≤ 27.3 beta 1 uses
    /// legacy worse_query as primary with hotd0g as automatic fallback; above
    /// 27.3 beta 1 (27.3 beta 2 / RC / final and later 27.x) hotd0g is primary
    /// because Apple patched worse_query mid-cycle. hotd0g's own runtime
    /// open/write probe still decides real usability and fails closed; empty
    /// or malformed build strings always return false.
    static func supportsHotD0g(major: Int, minor: Int, patch: Int, build: String = "") -> Bool {
        guard major == 27, minor >= 3, minor >= 0, patch >= 0 else { return false }
        // Beta 1 (24C5037i) stays on its verified worse_query route.
        guard !verifiedIOS27Builds.contains(build) else { return false }
        if minor == 3, patch == 0 {
            // 27.3.0 train uses 24C builds (24C5049d beta 2, 24C69 RC, 24C73, …).
            return isValidHotD0g27BuildString(build)
        }
        return isValidHotD0gBuildString(build)
    }

    /// Validates `24C` build syntax (24C + digits + optional letters, e.g.
    /// 24C69, 24C5049d) before delegating to hotd0g's runtime open/write probe.
    static func isValidHotD0g27BuildString(_ build: String) -> Bool {
        guard build.hasPrefix("24C") else { return false }
        return isValidHotD0gBuildString(build)
    }

    /// General 27-train build syntax: `24` + uppercase train letter + digits +
    /// optional lowercase beta suffix (e.g. 24C69, 24C5049d, 24D125).
    static func isValidHotD0gBuildString(_ build: String) -> Bool {
        guard build.hasPrefix("24"), build.count >= 4, build.count <= 12 else {
            return false
        }
        let suffix = build.dropFirst(2)
        guard let letter = suffix.first, letter.isASCII, letter.isUppercase else {
            return false
        }
        let afterLetter = suffix.dropFirst()
        let digits = afterLetter.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty else { return false }
        let tail = afterLetter.dropFirst(digits.count)
        return tail.allSatisfy { $0.isASCII && $0.isLetter && $0.isLowercase }
    }

    /// Runtime fallback candidates for legacy worse_query paths that can
    /// automatically fall back to hotd0g when worse_query refuses the path.
    static func allowsHotD0gFallback(
        major: Int,
        minor: Int,
        patch: Int,
        build: String = ""
    ) -> Bool {
        if supportsHotD0g(major: major, minor: minor, patch: patch, build: build) {
            return true
        }
        guard minor >= 0, patch >= 0 else { return false }
        if major == 26 {
            if supportsBadQuery(major: major, minor: minor, patch: patch) {
                return false
            }
            return supportsWorseQuery(major: major, minor: minor, patch: patch, build: build)
        }
        if major == 27 {
            return supportsWorseQuery(
                major: major, minor: minor, patch: patch, build: build
            ) || isWorseQueryPatchedBuild(build)
        }
        return false
    }

    /// Pure lexical path canonicalizer shared by route rules: `/var` →
    /// `/private/var`, folds `.` and `..`, strips trailing slashes. No disk IO.
    static func canonicalHotD0gRoutePath(_ raw: String) -> String {
        guard raw.hasPrefix("/") else { return "" }
        var parts: [String] = []
        for segment in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(segment))
        }
        var p = "/" + parts.joined(separator: "/")
        if p == "/var" || p.hasPrefix("/var/") {
            p = "/private" + p
        }
        return p
    }

    /// Pure rule for paths hotd0g's runtime routes can reach: subtrees of
    /// `/private/var/mobile/{Containers,Media,Library}`.
    static func isHotD0gReachablePath(_ raw: String) -> Bool {
        let p = canonicalHotD0gRoutePath(raw)
        guard !p.isEmpty else { return false }
        let roots = [
            "/private/var/mobile/Containers",
            "/private/var/mobile/Media",
            "/private/var/mobile/Library"
        ]
        return roots.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// Pure rule: `/private/var/mobile/Library` and `/private/var/mobile/Media`
    /// are non-container paths for worse_query's class-7 group Caches query —
    /// worse_query reliably refuses them with `-6`, so where hotd0g is allowed
    /// on this OS these paths try hotd0g FIRST (same split used by reference
    /// implementations).
    static func prefersHotD0gOverWorseQuery(path raw: String) -> Bool {
        let p = canonicalHotD0gRoutePath(raw)
        guard !p.isEmpty else { return false }
        return p == "/private/var/mobile/Library" || p.hasPrefix("/private/var/mobile/Library/")
            || p == "/private/var/mobile/Media" || p.hasPrefix("/private/var/mobile/Media/")
    }

    /// Pure hotd0g route plan (Erosion-CN v1.0.19 aligned). Kept in
    /// SupportPolicy so the policy test target can compile and assert it
    /// without the device-only Hotd0gAccess.swift shim bridge.
    /// - library: local-swap only (LocalStorage fid=<inode> first inside shim)
    /// - containers/media: PhotosFileProvider traversal only
    /// - other mobile paths: local-swap, then bookmark, then fid
    static func hotD0gRoutePlan(category: String) -> [String] {
        switch category {
        case "library": return ["local-swap"]
        case "containers": return ["photos"]
        case "media": return ["photos"]
        default: return ["local-swap", "bookmark", "fid"]
        }
    }

    /// Pure classifier for VoiceShortcuts 4097 failures. Maps signature /
    /// sandbox facts to a localized advice key + format arguments so every
    /// screen shows one consistent explanation instead of a bare `-4097`.
    static func hotD0gSignatureAdvice(
        clientBundleID: String,
        installedBundleID: String,
        isWildcard: Bool,
        machLookupBlocked: Bool,
        launchServicesRecord: Int = -1,
        shortcutsInstalled: Int = -1
    ) -> (key: String, args: [String]) {
        if machLookupBlocked {
            return ("route.hotd0g.4097.mach_denied", [])
        }
        let client = clientBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let installed = installedBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if client.isEmpty {
            return ("route.hotd0g.4097.no_identity", [])
        }
        if isWildcard || (!installed.isEmpty && client != installed) {
            let shownClient = isWildcard && client != "*" ? client : (isWildcard ? "*" : client)
            return (
                "route.hotd0g.4097.identity_mismatch",
                [shownClient, installed.isEmpty ? "—" : installed]
            )
        }
        // Identity matches, so the service looked up our bundle ID. A missing
        // LaunchServices record or a missing Shortcuts app explains a 4097
        // that a restart / reinstall fixes; otherwise the service is stuck.
        if launchServicesRecord == 0 {
            return ("route.hotd0g.4097.not_registered", [installed.isEmpty ? "—" : installed])
        }
        if shortcutsInstalled == 0 {
            return ("route.hotd0g.4097.no_shortcuts", [])
        }
        return ("route.hotd0g.4097.service", [])
    }

    /// worse_query targets iOS 26.7.0–26.7.3 and 27.0–27.2 (plus verified 26.6.2).
    /// 27.3 is gated by `verifiedIOS27Builds` because the technique was
    /// patched mid-cycle.
    ///
    /// Returns true for 27.3 test builds at or after beta 2 (`24C` train with
    /// numeric suffix >= 5049), where upstream reports worse_query patched.
    static func isWorseQueryPatchedBuild(_ build: String) -> Bool {
        guard build.hasPrefix("24C") else { return false }
        let digits = build.dropFirst(3).prefix(while: { $0.isASCII && $0.isNumber })
        guard let number = Int(digits) else { return false }
        // 24C betas are numbered 5xxx (beta 1 = 24C5037i < 5049 is unpatched;
        // beta 2 = 24C5049d is patched), whereas 27.3 RC / release builds are
        // numbered <1000 (e.g. 24C69) and are patched too.
        return !(number >= 5000 && number < 5049)
    }

    /// `build` defaults to an empty string on purpose: an empty build is not
    /// in the 27.3 whitelist, so any call site that forgets to pass one fails
    /// closed on 27.3 instead of silently approving an unverified build.
    static func supportsWorseQuery(major: Int, minor: Int, patch: Int, build: String = "") -> Bool {
        guard minor >= 0, patch >= 0 else { return false }
        if major == 26 {
            if minor == 7 {
                // 26.7.3 has upstream device confirmation (WQFiles #91, 23H131).
                // 26.7.4+ remains unverified until evidence lands.
                return patch <= 3
            }
            // 26.6.2 (23G90) has medium-confidence upstream evidence; exact
            // build match plus the runtime grant probe keeps it fail-safe.
            if minor == 6, patch == 2 {
                return build == "23G90"
            }
            return false
        }
        if major == 27 {
            if minor <= 2 {
                // A 24C >=5049 build belongs to patched 27.3, never 27.0–27.2.
                return !isWorseQueryPatchedBuild(build)
            }
            if minor == 3 {
                // 27.3.0 only: beta 1 is a 27.3.0 build. Without the patch
                // check, a hypothetical 27.3.1 that reused a whitelisted
                // build string would slip through. Build numbers are unique
                // in practice, but the boundary should not depend on that.
                return patch == 0 &&
                    verifiedIOS27Builds.contains(build) &&
                    !isWorseQueryPatchedBuild(build)
            }
        }
        return false
    }

    /// True for iOS 18 builds at or past the patch that closed the kernel
    /// exploit window (18.7.2+). Those are unsupported permanently, so the UI
    /// explains the reason instead of showing a bare "unsupported".
    static func isIOS18KernelPatched(major: Int, minor: Int, patch: Int) -> Bool {
        guard major == 18 else { return false }
        if minor > 7 { return true }
        return minor == 7 && patch >= 2
    }

    /// Every supported combination is enumerated explicitly by the three
    /// probes above. A fourth "experimental tier" used to short-circuit here
    /// but always returned false, which made it read as a live escape hatch
    /// while being dead code. Anything not listed is unsupported, full stop.
    /// Whether this launch needs the user to press Unlock before container
    /// access exists.
    ///
    /// Only the kernel backend qualifies. `bad_query` and `worse_query` obtain
    /// access from system APIs and are effectively always on, so a banner there
    /// would ask the user to confirm a step that does nothing. Pure so the rule
    /// can be tested without a device.
    static func requiresExplicitUnlock(isKernelBackend: Bool, hasAccess: Bool) -> Bool {
        isKernelBackend && !hasAccess
    }

    static func isSupported(
        major: Int,
        minor: Int,
        patch: Int,
        build: String,
        isA10: Bool = false
    ) -> Bool {
        if supportsKernelExploit(major: major, minor: minor, patch: patch, isA10: isA10) {
            return true
        }
        if supportsBadQuery(major: major, minor: minor, patch: patch) { return true }
        if supportsWorseQuery(major: major, minor: minor, patch: patch, build: build) { return true }
        if supportsHotD0g(major: major, minor: minor, patch: patch, build: build) { return true }
        return false
    }
}

/// Why a device is unsupported, as a localization key plus its arguments.
///
/// Pure on purpose: onboarding and `AppState.detectSupport()` both need this
/// explanation, and two hand-written copies would drift the moment one of the
/// version boundaries changes. Returns `nil` when the device *is* supported.
enum RejectionReason {
    struct Reason: Equatable {
        let key: String
        let arguments: [String]
    }

    static func make(
        major: Int,
        minor: Int,
        patch: Int,
        build: String,
        osVersion: String,
        isA10: Bool = false
    ) -> Reason? {
        let supported = ExploitSupportPolicy.isSupported(
            major: major, minor: minor, patch: patch, build: build, isA10: isA10
        )
        if supported { return nil }

        // A10 + iOS 17 is refused by chip, not by OS version. Without its own
        // branch the user would read "unsupported: iOS 17.7.9 (21H…)" — which
        // implies the OS is too new when the OS is in fact supported on every
        // other chip. The action is different too: stay put, don't update.
        if isA10 && major == 17 {
            return Reason(key: "status.unsupported_a10_ios17", arguments: [])
        }

        // iOS 18.7.2+ has a permanent, explainable cause: Apple patched the
        // kernel bugs this project depends on, so no future build of 3106 can
        // support them. A bare version string would leave the user with
        // nothing to act on.
        if ExploitSupportPolicy.isIOS18KernelPatched(major: major, minor: minor, patch: patch) {
            return Reason(key: "status.unsupported_ios18_patched",
                          arguments: [ExploitSupportPolicy.ios18KernelPatchedAt])
        }

        // 27.3 is build-gated: worse_query was patched mid-cycle (beta 1 is
        // the only worse_query build) and hotd0g covers the RC build, so the
        // user needs to know which builds are allowed.
        if major == 27 && minor == 3 {
            let builds = ExploitSupportPolicy.verifiedIOS27Builds
                + ExploitSupportPolicy.verifiedIOS27HotD0gBuilds
            return Reason(key: "status.unsupported_ios27_build",
                          arguments: [builds.joined(separator: ", ")])
        }

        return Reason(key: "status.unsupported_reason", arguments: [osVersion])
    }
}