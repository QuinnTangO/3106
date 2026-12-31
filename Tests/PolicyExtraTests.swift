import Foundation
import Darwin

// MARK: - Extra tests: kernel

func runExtraTests_kernel() {
    // ExploitRetryPolicy: legacy canStart semantics preserved, kernel-only gate added.
    expect(ExploitRetryPolicy.canStart(isRunning: false, isSuccess: false),
           "legacy retry policy still allows explicit manual retry when clean")
    expectFalse(ExploitRetryPolicy.canStart(isRunning: true, isSuccess: false),
                "legacy retry policy blocks running state")
    expect(ExploitRetryPolicy.canStartKernelExploit(
        isRunning: false, isSuccess: false, supported: true, dirtyLockout: false),
        "kernel chain may start when clean, supported, idle and not already succeeded")
    expectFalse(ExploitRetryPolicy.canStartKernelExploit(
        isRunning: true, isSuccess: false, supported: true, dirtyLockout: false),
        "kernel chain refuses concurrent start while running")
    expectFalse(ExploitRetryPolicy.canStartKernelExploit(
        isRunning: false, isSuccess: true, supported: true, dirtyLockout: false),
        "kernel chain refuses re-run after success")
    expectFalse(ExploitRetryPolicy.canStartKernelExploit(
        isRunning: false, isSuccess: false, supported: false, dirtyLockout: false),
        "kernel chain refuses unsupported runtime")
    expectFalse(ExploitRetryPolicy.canStartKernelExploit(
        isRunning: false, isSuccess: false, supported: true, dirtyLockout: true),
        "kernel chain refuses dirty-kernel lockout")

    // kern.boottime binding: only an actual physical reboot lifts dirty lockout.
    let boot: TimeInterval = 1_700_000_000
    expect(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        flag: true, savedBootTime: boot, currentBootTime: boot),
        "dirty kernel with unchanged boottime blocks retry after App relaunch")
    expect(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        flag: true, savedBootTime: boot, currentBootTime: boot + 0.5),
        "sub-second boottime jitter still counts as the same boot")
    expectFalse(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        flag: true, savedBootTime: boot, currentBootTime: boot + 1.0),
        "boottime differing by >=1s is treated as a reboot")
    expectFalse(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        flag: true, savedBootTime: boot, currentBootTime: boot + 3600),
        "dirty kernel lockout lifts after real device reboot")
    expectFalse(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        flag: false, savedBootTime: boot, currentBootTime: boot),
        "clean flag never blocks even with matching boottime")
    expectFalse(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        flag: true, savedBootTime: 0, currentBootTime: boot),
        "missing saved boottime is handled by caller fail-closed path, pure helper false")
    expect(ExploitRetryPolicy.shouldBlockRetryForDirtyKernel(
        savedBootTime: boot, currentBootTime: boot, flag: true),
        "argument-order overload agrees on dirty boottime block")

    // Kernel version boundaries and exact build allowlist.
    expect(ExploitSupportPolicy.supportsKernelExploit(major: 17, minor: 0, patch: 0),
           "17.0 inside kernel version policy")
    expect(ExploitSupportPolicy.supportsKernelExploit(major: 18, minor: 7, patch: 1),
           "18.7.1 inside kernel version policy")
    expectFalse(ExploitSupportPolicy.supportsKernelExploit(major: 18, minor: 7, patch: 2),
                "18.7.2+ explicitly rejected by version policy")
    expectFalse(ExploitSupportPolicy.supportsKernelExploit(major: 26, minor: 0, patch: 0),
                "iOS 26 never enters kernel offsets_init")
    expectFalse(ExploitSupportPolicy.supportsKernelExploit(
        major: 17, minor: 6, patch: 1, isA10: true),
        "A10 on iOS 17 rejected")
    expect(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "21G93", major: 17, minor: 6, patch: 1),
        "verified iPhone13,1 17.6.1 build 21G93 allowed")
    expect(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "21C66", major: 17, minor: 2, patch: 1),
        "verified 17.2.1 build 21C66 allowed")
    expect(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "22G100", major: 18, minor: 6, patch: 2),
        "verified 18.6.2 build 22G100 allowed")
    expect(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "22H31", major: 18, minor: 7, patch: 1),
        "verified 18.7.1 build 22H31 allowed")
    expectFalse(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "22H124", major: 18, minor: 7, patch: 2),
        "18.7.2 build rejected by exact build allowlist")
    expectFalse(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "22H20", major: 18, minor: 7, patch: 2),
        "version tuple must match build (18.7 build string on 18.7.2 refused)")
    expectFalse(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "21G999", major: 17, minor: 6, patch: 1),
        "unlisted 17.6.1 build fails closed")
    expectFalse(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "", major: 17, minor: 6, patch: 1),
        "empty build fails closed in isKernelBuildAllowed")
    expectFalse(ExploitSupportPolicy.isKernelBuildAllowed(
        build: "23A344", major: 26, minor: 0, patch: 0),
        "iOS 26 build fails closed in kernel build allowlist")

    // Positive SoC allowlist.
    expect(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0x07d34b9f, major: 17),
           "A12 Vortex/Tempest positive allowlist hit")
    expect(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0x8765edea, major: 17),
           "A16 positive allowlist hit")
    expect(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0x204526d0, major: 18),
           "A18 Tupai positive allowlist hit on 18")
    expect(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0x6f5129ac, major: 18),
           "M4 Donan positive allowlist hit on 18")
    expect(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0x67ceee93, major: 18),
           "A10 Hurricane allowed on iOS 18 offsets")
    expectFalse(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0x67ceee93, major: 17),
                "A10 Hurricane refused on iOS 17")
    expectFalse(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0, major: 17),
                "zero/failed sysctl cpufamily refused")
    expectFalse(ExploitSupportPolicy.isKernelSoCFamilyAllowed(0xDEADBEEF, major: 18),
                "unknown cpufamily refused (no A12 fallback)")

    // worse_query: 26.7.3 expansion, exact 26.6.2 build evidence, 27.x train guard.
    expect(ExploitSupportPolicy.supportsWorseQuery(major: 26, minor: 7, patch: 3),
           "iOS 26.7.3 supported by worse_query")
    expectFalse(ExploitSupportPolicy.supportsWorseQuery(major: 26, minor: 7, patch: 4),
                "iOS 26.7.4 still fails closed until evidence")
    expect(ExploitSupportPolicy.supportsWorseQuery(major: 26, minor: 6, patch: 2, build: "23G90"),
           "26.6.2 exact build 23G90 accepted as candidate")
    expectFalse(ExploitSupportPolicy.supportsWorseQuery(major: 26, minor: 6, patch: 2, build: "23G91"),
                "26.6.2 non-matching build rejected")
    expectFalse(ExploitSupportPolicy.supportsWorseQuery(major: 26, minor: 6, patch: 2),
                "26.6.2 with empty build fails closed")
    expect(ExploitSupportPolicy.verifiedIOS26WorseQueryRange == "26.7–26.7.3",
           "verified 26.7 worse_query range label matches 26.7.3 boundary")
    expect(ExploitSupportPolicy.supportsWorseQuery(major: 27, minor: 2, patch: 9),
           "27.2.x worse_query unchanged")
    expect(ExploitSupportPolicy.supportsWorseQuery(major: 27, minor: 3, patch: 0, build: "24C5037i"),
           "27.3 beta 1 24C5037i worse_query unchanged")
    expectFalse(ExploitSupportPolicy.supportsWorseQuery(major: 27, minor: 3, patch: 0, build: "24C5049d"),
                "27.3 beta 2 24C5049d worse_query rejected")
    expect(ExploitSupportPolicy.isWorseQueryPatchedBuild("24C5049d"),
           "24C5049d identified as 24C >=5049 patched train")
    expectFalse(ExploitSupportPolicy.isWorseQueryPatchedBuild("24C5037i"),
                "24C5037i not in patched >=5049 train")
    expectFalse(ExploitSupportPolicy.isWorseQueryPatchedBuild("24B156"),
                "24B train not treated as patched 27.3 train")
    expectFalse(ExploitSupportPolicy.isWorseQueryPatchedBuild("24C５０４９"),
                "full-width non-ASCII digits rejected in build parser")
    expectFalse(ExploitSupportPolicy.supportsWorseQuery(major: 27, minor: 2, patch: 0, build: "24C5049d"),
                "patched 24C build string cannot masquerade as 27.2")

    // hotd0g policy vs fallback candidates.
    expect(ExploitSupportPolicy.verifiedIOS27HotD0gBuilds == ["24C69"],
           "verified hotd0g build array stays pinned to [24C69]")
    expect(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24C69"),
           "27.3 RC 24C69 accepted by hotd0g")
    expect(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24C5049d"),
           "27.3 beta 2 24C5049d allowed to reach hotd0g runtime probe")
    expectFalse(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24C5037i"),
                "27.3 beta 1 24C5037i remains on worse_query route")
    expectFalse(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0),
                "empty build fails closed for 27.3 hotd0g")
    expectFalse(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24C"),
                "bare 24C prefix without numeric suffix rejected")
    expectFalse(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24Cxyz"),
                "24C without leading digits rejected")
    expectFalse(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24B156"),
                "non-24C build rejected for 27.3 hotd0g")
    expect(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 1, build: "24D125"),
           "above 27.3 beta 1 (27.3.1) uses hotd0g as primary")
    expect(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 4, patch: 0, build: "24E100"),
           "above 27.3 beta 1 (27.4) uses hotd0g as primary")
    expectFalse(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 1, build: ""),
                "27.3.1 empty build fails closed")
    expect(ExploitSupportPolicy.supportsHotD0g(major: 27, minor: 3, patch: 0, build: "24C5038a"),
           "24C build outside verified worse_query beta-1 whitelist uses hotd0g primary")
    expect(ExploitSupportPolicy.allowsHotD0gFallback(major: 26, minor: 7, patch: 2),
           "26.7.2 allowed as runtime hotd0g fallback candidate")
    expect(ExploitSupportPolicy.allowsHotD0gFallback(major: 27, minor: 2, patch: 1),
           "27.2.1 allowed as runtime hotd0g fallback candidate")
    expect(ExploitSupportPolicy.allowsHotD0gFallback(
        major: 27, minor: 3, patch: 0, build: "24C5037i"),
        "27.3 beta 1 (≤ boundary) also allowed to fall back to hotd0g when worse_query fails")
    expectFalse(ExploitSupportPolicy.allowsHotD0gFallback(major: 18, minor: 7, patch: 1),
                "iOS 18 kernel platform not in hotd0g fallback list")

    // RC / release build numbering (<1000) is patched on 27.3, betas are 5xxx.
    expect(ExploitSupportPolicy.isWorseQueryPatchedBuild("24C69"),
           "24C69 RC build recognized as patched (not a 5xxx beta)")
    expect(ExploitSupportPolicy.isWorseQueryPatchedBuild("24C73"),
           "24C73 release build recognized as patched")
    expectFalse(ExploitSupportPolicy.isWorseQueryPatchedBuild("24C5048z"),
                "pre-5049 24C beta still below beta-2 patch build")

    // Pure route split: Library/Media non-containers hotd0g-first; Containers
    // legacy worse_query first with hotd0g reachable for fallback.
    expect(ExploitSupportPolicy.prefersHotD0gOverWorseQuery(
        path: "/private/var/mobile/Library/Logs/CrashReporter"),
        "CrashReporter under mobile Library prefers hotd0g first")
    expect(ExploitSupportPolicy.prefersHotD0gOverWorseQuery(
        path: "/var/mobile/Library/Caches"),
        "/var Library path canonicalizes and prefers hotd0g first")
    expect(ExploitSupportPolicy.prefersHotD0gOverWorseQuery(
        path: "/private/var/mobile/Media/DCIM"),
        "Media subtree prefers hotd0g first")
    expectFalse(ExploitSupportPolicy.prefersHotD0gOverWorseQuery(
        path: "/private/var/mobile/Containers/Data/Application/E46FA3F2-F8CC-473D-B826-73662BCC8D81"),
        "app containers keep legacy worse_query first")
    expectFalse(ExploitSupportPolicy.prefersHotD0gOverWorseQuery(
        path: "/private/var/mobile/Library2"),
        "sibling prefix Library2 never matches Library root")

    // hotd0g route plan (Erosion-CN v1.0.19 aligned): Library must never go
    // through PhotosFileProvider; Containers/Media must use Photos only.
    expect(ExploitSupportPolicy.hotD0gRoutePlan(category: "library") == ["local-swap"],
           "Library route is local-swap only")
    expect(ExploitSupportPolicy.hotD0gRoutePlan(category: "containers") == ["photos"],
           "Containers route is photos only")
    expect(ExploitSupportPolicy.hotD0gRoutePlan(category: "media") == ["photos"],
           "Media route is photos only")
    expect(ExploitSupportPolicy.hotD0gRoutePlan(category: "none") == ["local-swap", "bookmark", "fid"],
           "other mobile paths keep local-swap with bookmark/fid fallback")

    expect(ExploitSupportPolicy.isHotD0gReachablePath(
        "/private/var/mobile/Containers/Data/Application/E46FA3F2-F8CC-473D-B826-73662BCC8D81"),
        "hotd0g reachable for app containers (worse_query fallback)")
    expect(ExploitSupportPolicy.isHotD0gReachablePath(
        "/var/mobile/Containers/Shared/AppGroup/group.x"),
        "hotd0g reachable for shared AppGroup containers")
    expectFalse(ExploitSupportPolicy.isHotD0gReachablePath(
        "/private/var/db/lsd"),
        "/var/db/lsd outside hotd0g roots skipped for fallback")
    expectFalse(ExploitSupportPolicy.isHotD0gReachablePath(
        "/private/var/containers/Data/System"),
        "system data root outside hotd0g roots skipped for fallback")

    // 4097 attribution rules.
    do {
        let mach = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "com.qingtang.3106", installedBundleID: "com.qingtang.3106",
            isWildcard: false, machLookupBlocked: true)
        expect(mach.key == "route.hotd0g.4097.mach_denied" && mach.args.isEmpty,
               "4097 mach-lookup denial classified as mach_denied")
        let noID = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "", installedBundleID: "com.qingtang.3106",
            isWildcard: false, machLookupBlocked: false)
        expect(noID.key == "route.hotd0g.4097.no_identity",
               "4097 missing application-identifier classified as no_identity")
        let wild = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "*", installedBundleID: "com.qingtang.3106",
            isWildcard: true, machLookupBlocked: false)
        expect(wild.key == "route.hotd0g.4097.identity_mismatch" &&
               wild.args == ["*", "com.qingtang.3106"],
               "wildcard application-identifier classified as identity_mismatch with args")
        let ok = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "com.qingtang.3106", installedBundleID: "com.qingtang.3106",
            isWildcard: false, machLookupBlocked: false)
        expect(ok.key == "route.hotd0g.4097.service",
               "matching identity with 4097 classified as service not answering")
        let unregistered = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "com.qingtang.3106", installedBundleID: "com.qingtang.3106",
            isWildcard: false, machLookupBlocked: false, launchServicesRecord: 0)
        expect(unregistered.key == "route.hotd0g.4097.not_registered" &&
               unregistered.args == ["com.qingtang.3106"],
               "missing LaunchServices record classified as not_registered with bundle arg")
        let noShortcuts = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "com.qingtang.3106", installedBundleID: "com.qingtang.3106",
            isWildcard: false, machLookupBlocked: false, launchServicesRecord: 1,
            shortcutsInstalled: 0)
        expect(noShortcuts.key == "route.hotd0g.4097.no_shortcuts",
               "missing Shortcuts app classified as no_shortcuts")
        let lsKnown = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "com.qingtang.3106", installedBundleID: "com.qingtang.3106",
            isWildcard: false, machLookupBlocked: false, launchServicesRecord: 1,
            shortcutsInstalled: 1)
        expect(lsKnown.key == "route.hotd0g.4097.service",
               "healthy LS record + Shortcuts app keeps service advice")
        let mismatchWins = ExploitSupportPolicy.hotD0gSignatureAdvice(
            clientBundleID: "*", installedBundleID: "com.qingtang.3106",
            isWildcard: true, machLookupBlocked: false, launchServicesRecord: 0,
            shortcutsInstalled: 0)
        expect(mismatchWins.key == "route.hotd0g.4097.identity_mismatch",
               "identity mismatch takes precedence over LS/Shortcuts hints")
    }

    // Optional locale-key contract check when Coordinator's JSON bundle exists.
    let locURL = URL(fileURLWithPath: "/tmp/3106-loc-kernel.json")
    if let data = try? Data(contentsOf: locURL),
       let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        for (_, value) in root {
            if let langs = value as? [String: String] {
                let expectedKeys = Set(["zh-Hans", "en", "vi", "ko"])
                expect(Set(langs.keys) == expectedKeys,
                       "localization bundle keys cover all four required languages")
                let formats = langs.values.map { value -> String in
                    let pattern = #"%[0-9$]*[@dsf]"#
                    return (try? NSRegularExpression(pattern: pattern))
                        .flatMap { regex in
                            let range = NSRange(value.startIndex..<value.endIndex, in: value)
                            return regex.matches(in: value, range: range)
                                .map { String(value[Range($0.range, in: value)!]) }
                                .joined(separator: "|")
                        } ?? ""
                }
                expect(formats.dropFirst().allSatisfy { $0 == formats.first },
                       "four-language format specifier order stays identical")
            }
        }
    }
}

// MARK: - Extra tests: mg

// Extra MG / FileEditSafetyPolicy / VerifiedFileWriter / SQLite tests (T-003).

func runExtraTests_mg() {
    func expectThrowsAny(_ label: String, _ body: () throws -> Void) {
        do {
            try body()
            expect(false, label + " (expected throw)")
        } catch {
            expect(true, label)
        }
    }

    // 1. canonicalizedPath
    expect(FileEditSafetyPolicy.canonicalizedPath("/var/mobile/../mobile/Library/") == "/private/var/mobile/Library",
           "canonicalizedPath maps /var folds .. and strips trailing slash")
    expect(FileEditSafetyPolicy.canonicalizedPath("") == "/", "canonicalizedPath never returns empty")
    expect(FileEditSafetyPolicy.canonicalizedPath("/var") == "/private/var", "canonicalizedPath /var -> /private/var")

    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("t003-mg-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }

    let realSub = base.appendingPathComponent("real/sub", isDirectory: true)
    try! fm.createDirectory(at: realSub, withIntermediateDirectories: true)
    let linkDir = base.appendingPathComponent("link", isDirectory: true)
    try! fm.createSymbolicLink(atPath: linkDir.path, withDestinationPath: realSub.path)
    let viaSymlinkDotDot = FileEditSafetyPolicy.canonicalizedPath(linkDir.path + "/../created.plist")
    expect(viaSymlinkDotDot.hasPrefix("/"), "canonicalizedPath resolves symlink ancestor non-empty")
    let expectedVia = FileEditSafetyPolicy.canonicalizedPath(realSub.deletingLastPathComponent().path + "/created.plist")
    expect(viaSymlinkDotDot == expectedVia, "canonicalizedPath symlink ancestor + .. matches real root path")

    // Protected inode + symlink escape + hard link protection
    let protectedFile = realSub.appendingPathComponent("secret-target.plist")
    try! Data("secret".utf8).write(to: protectedFile)
    FileEditSafetyPolicy.registerAdditionalProtectedPaths([protectedFile.path])
    let aliasLink = base.appendingPathComponent("alias-to-sub")
    try! fm.createSymbolicLink(atPath: aliasLink.path, withDestinationPath: realSub.path)
    expect(FileEditSafetyPolicy.blockedReason(for: aliasLink.path + "/secret-target.plist") != nil,
           "symlink alias to registered protected file is blocked via canonical path")
    let hardLink = base.appendingPathComponent("hard-alias.plist")
    try! fm.linkItem(at: protectedFile, to: hardLink)
    expect(FileEditSafetyPolicy.blockedReason(for: hardLink.path) != nil,
           "hard link alias to registered inode is blocked")

    let mgPath = "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist"
    expect(FileEditSafetyPolicy.blockedReason(for: mgPath) == "filereplace.blocked.prefix", "MG cache blocked by prefix code")
    expect(FileEditSafetyPolicy.blockedReason(for: "/var/containers/Shared/SystemGroup/x/com.apple.MobileGestalt.plist") == "filereplace.blocked.prefix", "MG /var variant blocked")
    expect(FileEditSafetyPolicy.blockedReason(for: mgPath.uppercased()) == "filereplace.blocked.prefix", "MG uppercase variant blocked")
    expect(FileEditSafetyPolicy.blockedReason(for: "/private/var/mobile/Library/Preferences/IOMobileGraphicsFamily.plist") != nil, "IOMobileGraphicsFamily blocked")
    expect(FileEditSafetyPolicy.blockedReason(for: "/private/var/mobile/Library/Preferences/SharedDeviceConfiguration.plist") != nil, "SharedDeviceConfiguration blocked")
    expect(FileEditSafetyPolicy.blockedReason(for: "/private/var/db/anything") != nil, "/var/db blocked")
    let appDocFile = "/private/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/Documents/config.plist"
    expect(FileEditSafetyPolicy.blockedReason(for: appDocFile) == nil, "ordinary app Documents/config.plist allowed")

    // 2. protectedContainerFolderReason
    let uuidRoot = "/private/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555"
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: uuidRoot) != nil, "container UUID root refused")
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: uuidRoot + "/Documents") != nil, "container Documents refused")
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: uuidRoot + "/Library") != nil, "container Library refused")
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: uuidRoot + "/Library/Preferences") != nil, "container Preferences refused")
    let groupRoot = "/private/var/mobile/Containers/Shared/AppGroup/11111111-2222-3333-4444-555555555555"
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: groupRoot) != nil, "AppGroup UUID root refused")
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: "/private/var/mobile/Library") != nil, "system Library root refused")
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: "/Users/x/Library/Application Support/3106/Backups/Versions") != nil, "3106 backup dir refused")
    expect(FileEditSafetyPolicy.protectedContainerFolderReason(for: uuidRoot + "/Documents/config.plist") == nil, "normal user file inside Documents allowed")

    // 3. Key policy + decide dirty-true fix + physical identity rescue pure logic
    let P = GestaltBootSafetyPolicy.self
    for key in [P.CapabilityKey.internalBuild, P.siriModeKey, P.deviceClassKey, P.IdentityKey.productType] {
        let d = P.decideFieldEdit(key: key, exists: true, currentValue: false, requested: true, valueIsBoolean: true, machine: "iPhone15,2", osMajor: 18)
        if case .allow = d { expect(false, "field policy must deny \(key)") } else { expect(true, "field policy denies \(key)") }
    }
    expectFalse(P.canRemoveFieldKey(P.siriModeKey), "SiriMode remove denied")
    expectFalse(P.canRemoveFieldKey(P.CapabilityKey.dynamicIsland), "boot capability remove denied")
    expectFalse(P.canRemoveFieldKey("h63QSdBCiT/z0WU6rdQv6Q"), "region key remove denied")
    expect(P.canRemoveFieldKey("CustomRuntimeLeftoverKey"), "ordinary runtime leftover can be removed with confirmation")
    if case .deny = P.decide(key: P.CapabilityKey.aod, machine: "iPhone14,5", osMajor: 18, currentValue: true, requested: true) {
        expect(true, "dirty currentValue==true on unverified machine cannot enable/keep ON")
    } else { expect(false, "dirty currentValue==true must not bypass verified matrix") }
    expect(P.decide(key: P.CapabilityKey.aod, machine: "iPhone14,5", osMajor: 18, currentValue: true, requested: false) == .allow, "unverified capability OFF allowed")
    expect(P.decide(key: P.CapabilityKey.aod, machine: "iPhone16,1", osMajor: 18, currentValue: true, requested: true) == .allow, "verified native capability ON allowed")

    let baseline: [String: Any] = [
        "CacheUUID": "OLD-UUID", "CacheVersion": 2, "CacheData": Data([1,2,3]),
        "CacheExtra": [
            P.IdentityKey.productType: "iPhone14,5",
            P.IdentityKey.boardConfig: "D17AP",
            P.IdentityKey.cpuType: "t8110",
            P.IdentityKey.modelNumber: "A2634",
        ]
    ]
    let pollutedCurrent: [String: Any] = [
        "CacheUUID": "CURRENT-UUID", "CacheVersion": 9, "CacheData": Data([9,9,9]),
        "CacheExtra": [
            P.IdentityKey.productType: "iPhone15,1",
            P.IdentityKey.boardConfig: "D73AP",
            P.IdentityKey.cpuType: "t8120",
            "OtherSetting": "keep-me",
        ]
    ]
    if let prepared = GestaltPhysicalIdentityPolicy.prepareIdentityRestore(
        currentRoot: pollutedCurrent, physicalProduct: "iPhone14,5",
        physicalBoard: "D17AP", physicalCPU: "t8110", trustedBaselineRoot: baseline
    ) {
        let ex = prepared.root["CacheExtra"] as? [String: Any] ?? [:]
        expect(ex[P.IdentityKey.productType] as? String == "iPhone14,5"
            && ex[P.IdentityKey.boardConfig] as? String == "D17AP"
            && ex[P.IdentityKey.cpuType] as? String == "t8110"
            && ex[P.IdentityKey.modelNumber] as? String == "A2634"
            && ex["OtherSetting"] as? String == "keep-me", "physical rescue restores 4 keys and keeps other settings")
        expect(prepared.root["CacheUUID"] as? String == "CURRENT-UUID"
            && (prepared.root["CacheData"] as? Data) == Data([9,9,9]), "physical rescue preserves CacheUUID and CacheData")
    } else { expect(false, "physical rescue prepare must succeed") }

    // Merge filter
    let curRoot: [String: Any] = ["CacheUUID": "U1", "CacheExtra": [
        P.IdentityKey.productType: "iPhone14,5", "safe": "old", "LBJfwOEzExRxzlAnSuI7eg": false,
    ]]
    let impRoot: [String: Any] = ["CacheUUID": "U1", "CacheExtra": [
        P.IdentityKey.productType: "iPhone16,2", "safe": "new",
        "LBJfwOEzExRxzlAnSuI7eg": true, "brandNew": 1,
    ]]
    if let merged = try? GestaltPlistMerge.mergingFieldImport(current: curRoot, imported: impRoot, machine: "iPhone14,5", osMajor: 18) {
        let ex = merged.root["CacheExtra"] as? [String: Any] ?? [:]
        expect(ex[P.IdentityKey.productType] as? String == "iPhone14,5"
            && (ex["LBJfwOEzExRxzlAnSuI7eg"] as? NSNumber)?.boolValue == false
            && ex["brandNew"] == nil && ex["safe"] as? String == "new", "merge skips protected/new keys and merges safe existing keys")
        expect(merged.blocked.contains(P.IdentityKey.productType), "merge reports blocked identity key")
    } else { expect(false, "merge should return result") }

    // 4. VerifiedFileWriter safe in-place and strict atomic
    let root = base.appendingPathComponent("writer", isDirectory: true)
    let center = BackupCenter(rootURL: base.appendingPathComponent("center", isDirectory: true))
    let target = root.appendingPathComponent("file.bin")
    let originalBytes = Data((0..<4096).map { UInt8($0 % 251) })
    try! fm.createDirectory(at: root, withIntermediateDirectories: true)
    try! originalBytes.write(to: target)
    chmod(target.path, 0o640)
    let xattrName = "com.3106.t003test"
    let xv = [UInt8]([1,2,3,4]); _ = xv.withUnsafeBytes { setxattr(target.path, xattrName, $0.baseAddress, 4, 0, 0) }
    var beforeStat = stat(); lstat(target.path, &beforeStat)
    let shorter = Data("short-new-payload".utf8)
    let version = try? VerifiedFileWriter.write(shorter, to: target, feature: .file, reason: "test-short", center: center, atomicReplace: false)
    var afterStat = stat(); lstat(target.path, &afterStat)
    expect(version != nil && (try? Data(contentsOf: target)) == shorter, "VerifiedFileWriter writes shorter payload")
    expect(beforeStat.st_ino == afterStat.st_ino, "in-place write keeps inode")
    expect((afterStat.st_mode & 0o777) == 0o640, "in-place write keeps mode")
    var xbuf = [UInt8](repeating: 0, count: 16)
    let xlen = xattrName.withCString { getxattr(target.path, $0, &xbuf, 16, 0, 0) }
    expect(xlen == 4 && Array(xbuf.prefix(4)) == [1,2,3,4], "in-place write keeps xattrs")
    if let version {
        try! center.restore(version)
        expect((try? Data(contentsOf: target)) == originalBytes, "BackupCenter.restore restores pre-write bytes")
    }

    // Strict atomic rename keeps mode/xattr and succeeds with real inode swap.
    let atomicTarget = root.appendingPathComponent("atomic.bin")
    try! Data("atomic-old".utf8).write(to: atomicTarget)
    chmod(atomicTarget.path, 0o600)
    let av = [UInt8]([7,8]); _ = av.withUnsafeBytes { setxattr(atomicTarget.path, xattrName, $0.baseAddress, 2, 0, 0) }
    var atomBefore = stat(); lstat(atomicTarget.path, &atomBefore)
    _ = try? VerifiedFileWriter.write(Data("atomic-new".utf8), to: atomicTarget, feature: .file, reason: "atom", center: center, atomicReplace: true)
    var atomAfter = stat(); lstat(atomicTarget.path, &atomAfter)
    expect(atomBefore.st_ino != atomAfter.st_ino && (try? Data(contentsOf: atomicTarget)) == Data("atomic-new".utf8), "atomic write renames and writes content")
    expect((atomAfter.st_mode & 0o777) == 0o600, "atomic write keeps mode")

    // Missing target creation through VerifiedFileWriter
    let createdTarget = root.appendingPathComponent("created.bin")
    _ = try? VerifiedFileWriter.write(Data("created".utf8), to: createdTarget, feature: .file, reason: "create", center: center)
    expect((try? Data(contentsOf: createdTarget)) == Data("created".utf8), "VerifiedFileWriter creates missing file")

    // MG preRestoreValidator hook and fallback check + target immutability on refusal
    let mgDir = base.appendingPathComponent("mgcase", isDirectory: true)
    try! fm.createDirectory(at: mgDir, withIntermediateDirectories: true)
    let mgFile = mgDir.appendingPathComponent("com.apple.MobileGestalt.plist")
    func mgData(uuid: String) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: [
            "CacheUUID": uuid, "CacheVersion": 3, "CacheData": Data([1,2,3,4]),
            "CacheExtra": ["a": "b"],
        ], format: .binary, options: 0)
    }
    try! mgData(uuid: "UUID-A").write(to: mgFile)
    let mgRecord = try! center.recordOriginalIfNeeded(target: mgFile, feature: .gestalt, reason: "mg-orig")
    BackupCenter.preRestoreValidator = { _, _ in throw BackupError.restoreFailed("hook-blocked") }
    expectThrowsAny("preRestoreValidator blocks MG restore") { try center.restore(mgRecord) }
    expect((try? Data(contentsOf: mgFile)) == mgData(uuid: "UUID-A"), "failed MG restore leaves target unchanged")
    BackupCenter.preRestoreValidator = nil
    // Make disk UUID different from payload so basic fallback compatibility rejects.
    try! mgData(uuid: "UUID-B").write(to: mgFile)
    expectThrowsAny("fallback MG UUID mismatch blocks restore") { try center.restore(mgRecord) }
    let afterRefusalRoot = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: mgFile), options: [], format: nil)) as? [String: Any]
    expect(afterRefusalRoot?["CacheUUID"] as? String == "UUID-B", "rejected mismatched MG restore does not overwrite current cache")

    // 5. SQLite 4-file transaction + flock busy refusal
    let db = base.appendingPathComponent("data.sqlite3")
    let oldMain = SQLiteSidecarPolicy.header + Data("OLD-MAIN".utf8)
    let newMain = SQLiteSidecarPolicy.header + Data("NEW-RESTORED".utf8)
    try! newMain.write(to: db)
    let dbRecord = try! center.recordOriginalIfNeeded(target: db, feature: .file, reason: "db-orig") // captures newMain
    // Now simulate live DB state with different main and non-empty old sidecars:
    try! oldMain.write(to: db)
    try! Data("STALE-WAL".utf8).write(to: URL(fileURLWithPath: db.path + "-wal"))
    try! Data("STALE-SHM".utf8).write(to: URL(fileURLWithPath: db.path + "-shm"))
    try! Data("JOURNAL".utf8).write(to: URL(fileURLWithPath: db.path + "-journal"))
    try! center.restore(dbRecord)
    expect((try? Data(contentsOf: db)) == newMain, "sqlite main restored exactly")
    expect(!fm.fileExists(atPath: db.path + "-wal") && !fm.fileExists(atPath: db.path + "-shm") && !fm.fileExists(atPath: db.path + "-journal"),
           "old sqlite sidecars are moved away, never left mixed with new main")

    // Hold an exclusive flock on a separate open file description and verify refusal.
    try! Data("LIVE-SENTINEL".utf8).write(to: URL(fileURLWithPath: db.path + "-wal"))
    let fd = open(db.path, O_RDWR | O_CLOEXEC)
    expect(fd >= 0, "opened sqlite file for external flock")
    if fd >= 0 {
        let locked = flock(fd, LOCK_EX | LOCK_NB) == 0
        expect(locked, "external flock acquired")
        expectThrowsAny("locked sqlite refuses restore") { try center.restore(dbRecord) }
        expect((try? Data(contentsOf: URL(fileURLWithPath: db.path + "-wal"))) == Data("LIVE-SENTINEL".utf8), "locked refusal leaves live sidecars untouched")
        flock(fd, LOCK_UN)
        close(fd)
    }
}

// MARK: - Extra tests: fs

// MARK: - T-004 FS / Cleaner / AdLock extra tests

func runExtraTests_fs() {
    expect(SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: "/a/Main.db"), "main .db is SQLite database file")
    expect(SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: "/a/Main.SQLITE3"), "case-insensitive .sqlite3")
    expect(SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: "/a/x.sqlite"), ".sqlite main")
    expectFalse(SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: "/a/x.db-wal"), "-wal is not main DB")
    expectFalse(SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: "/a/x.sqlite3-journal"), "-journal is not main DB")
    expectFalse(SQLiteSidecarPolicy.isSQLiteDatabaseFile(path: "/a/x.db-shm"), "-shm is not main DB")
    expect(SQLiteSidecarPolicy.sqliteFamilyMembers(mainPath: "/a/x.db") == [
        "/a/x.db", "/a/x.db-wal", "/a/x.db-shm", "/a/x.db-journal"
    ], "family members main + 3 sidecars in order")
    expect(SQLiteSidecarPolicy.sqliteFamilyMembers(mainPath: "/a/x.db-wal") == [
        "/a/x.db", "/a/x.db-wal", "/a/x.db-shm", "/a/x.db-journal"
    ], "family members normalize sidecar input without -wal-wal")
    expect(SQLiteSidecarPolicy.groupRootPath(for: "/a/x.sqlite-wal") == "/a/x.sqlite", "strip -wal")
    expect(SQLiteSidecarPolicy.groupRootPath(for: "/a/x.sqlite3-shm") == "/a/x.sqlite3", "strip -shm")
    expect(SQLiteSidecarPolicy.groupRootPath(for: "/a/x.db-journal") == "/a/x.db", "strip -journal")
    expect(SQLiteSidecarPolicy.groupRootPath(for: "/a/x.db") == nil, "main db has no group root")
    expect(SQLiteSidecarPolicy.groupRootPath(for: "/a/x.db-shm-extra") == nil, "non-suffix not matched")
    expect(SQLiteSidecarPolicy.standaloneSidecarReason(for: ["/a/x.db-wal"]) != nil, "lone sidecar rejected")
    expect(SQLiteSidecarPolicy.standaloneSidecarReason(for: ["/a/x.db", "/a/x.db-wal"]) == nil, "sidecar with main allowed")
    let pairs = SQLiteSidecarPolicy.mappedFamilyRenames(
        from: "/a/x.db", to: "/b/y.db",
        existingMembers: ["/a/x.db", "/a/x.db-shm", "/a/unrelated"]
    )
    expect(pairs.map(\.from) == ["/a/x.db", "/a/x.db-shm"] && pairs.map(\.to) == ["/b/y.db", "/b/y.db-shm"],
           "family rename maps only present members")

    expect(CleanerSafetyPolicy.isProtectedBundle("com.apple.springboard"), "SpringBoard protected")
    expect(CleanerSafetyPolicy.isProtectedBundle("com.apple.SpringBoard"), "protected case-insensitive")
    expect(CleanerCatalog.selectingAllVisible(
        ["com.apple.springboard", "com.example.good"],
        preserving: ["com.apple.Preferences"]
    ) == Set(["com.example.good"]), "selectingAllVisible excludes protected bundles")

    var scannedSet = Set<String>()
    let catalogRes = CleanerCatalog.scanNewApplications(
        [
            CleanerResolvedApplication(bundleID: "com.apple.springboard", name: "SB", containerPath: "/private/var/mobile/Containers/Data/Application/A", version: "1"),
            CleanerResolvedApplication(bundleID: "com.qingtang.3106", name: "Self", containerPath: "/private/var/mobile/Containers/Data/Application/B", version: "1"),
            CleanerResolvedApplication(bundleID: "com.example.good", name: "Good", containerPath: "/private/var/mobile/Containers/Data/Application/C", version: "1"),
        ],
        scannedBundleIDs: &scannedSet,
        shouldIncludeBundleID: { _ in true },
        activateContainer: { $0.containerPath },
        isValidContainerPath: { _ in true },
        usageForContainer: { _ in LimitedCleanerUsage(cacheBytes: 10, temporaryBytes: 0, removableItemCount: 1) }
    )
    expect(catalogRes.map(\.bundleID) == ["com.example.good"], "catalog filters protected and system bundles")

    let uuidRoot = "/private/var/mobile/Containers/Data/Application/12345678-1234-1234-1234-123456789012"
    let allowedRoots = [uuidRoot + "/Library/Caches", uuidRoot + "/tmp"]
    expect(CleanerSafetyPolicy.isAllowedCleanerTargetPath(
        "/var/mobile/Containers/Data/Application/12345678-1234-1234-1234-123456789012/Library/Caches",
        allowedRootPrefixes: allowedRoots
    ), "user app Caches allowed via /var alias")
    expectFalse(CleanerSafetyPolicy.isAllowedCleanerTargetPath(
        uuidRoot + "/Library/CachesOther", allowedRootPrefixes: allowedRoots
    ), "sibling prefix CachesOther rejected")
    expectFalse(CleanerSafetyPolicy.isAllowedCleanerTargetPath(
        uuidRoot + "/Library/Caches/../../Documents/file", allowedRootPrefixes: allowedRoots
    ), "traversal out of Caches rejected")
    expectFalse(CleanerSafetyPolicy.isAllowedCleanerTargetPath(
        "/private/var/mobile/Library/Caches/com.apple.SpringBoard", allowedRootPrefixes: allowedRoots
    ), "SpringBoard global caches rejected")
    expectFalse(CleanerSafetyPolicy.isAllowedCleanerTargetPath(
        uuidRoot + "/Documents/file.db", allowedRootPrefixes: allowedRoots
    ), "Documents outside allowed cache subroots rejected")

    expect(CleanerSafetyPolicy.canCleanTarget(
        bundleID: "com.example.app", isRunning: false,
        targetPath: uuidRoot + "/Library/Caches", allowedRootPrefixes: allowedRoots
    ), "third-party idle app Caches can clean")
    expectFalse(CleanerSafetyPolicy.canCleanTarget(
        bundleID: "com.example.app", isRunning: true,
        targetPath: uuidRoot + "/Library/Caches", allowedRootPrefixes: allowedRoots
    ), "running app cannot be cleaned")
    expectFalse(CleanerSafetyPolicy.canCleanTarget(
        bundleID: "com.apple.Preferences", isRunning: false,
        targetPath: uuidRoot + "/Library/Caches", allowedRootPrefixes: allowedRoots
    ), "system app bundle cannot be cleaned")

    expect(CleanerSafetyPolicy.isUserApplicationContainerRoot(uuidRoot), "user app root recognized")
    expectFalse(CleanerSafetyPolicy.isUserApplicationContainerRoot(
        "/private/var/mobile/Containers/Data/PluginKitPlugin/UUID1"
    ), "extension PluginKitPlugin container not user app root")

    // Canonical single-source root check shared by scan / clean / validator:
    // /var spelling and trailing slash both land on the exact same canonical
    // string that isUserApplicationContainerRoot and UUID container checks pass.
    do {
        let uuid = "E46FA3F2-F8CC-473D-B826-73662BCC8D81"
        let expected = "/private/var/mobile/Containers/Data/Application/\(uuid)"
        for raw in [
            expected,
            "/var/mobile/Containers/Data/Application/\(uuid)",
            expected + "/",
            "/var/mobile/Containers/Data/Application/\(uuid)/"
        ] {
            let canonical = CleanerSafetyPolicy.canonicalApplicationContainerRoot(raw)
            expect(canonical == expected,
                   "canonicalApplicationContainerRoot normalizes \(raw) to canonical root")
            if let canonical {
                let last = (canonical as NSString).lastPathComponent
                expect(UUID(uuidString: last) != nil &&
                       CleanerSafetyPolicy.isUserApplicationContainerRoot(canonical),
                       "canonical root passes both UUID container and cleaner root checks")
            }
        }
        expect(CleanerSafetyPolicy.canonicalApplicationContainerRoot(
            "/private/var/mobile/Containers/Data/Application/\(uuid)/../../.."
        ) == nil, "raw .. traversal rejected before canonicalization")
        expect(CleanerSafetyPolicy.canonicalApplicationContainerRoot(
            "/private/var/mobile/Containers/Data/PluginKitPlugin/\(uuid)"
        ) == nil, "PluginKitPlugin root refused by canonicalApplicationContainerRoot")
    }

    let ptProtected = CleanerSafetyPolicy.PlannedTarget.build(
        containerRoot: uuidRoot, relativePath: "Library/Caches", bundleID: "com.apple.springboard"
    )
    expect(ptProtected == nil, "PlannedTarget.build refuses protected bundleID")
    let plainPT = CleanerSafetyPolicy.PlannedTarget.build(
        containerRoot: uuidRoot, relativePath: "Library/Caches", bundleID: "com.example.app"
    )
    expect(plainPT != nil, "PlannedTarget.build accepts user bundle")
    expect(Set(CleanerSafetyPolicy.normalizedNonOverlappingSubroots([
        uuidRoot + "/Library/Caches", uuidRoot + "/Library/Caches/sub", uuidRoot + "/tmp"
    ])) == Set([uuidRoot + "/Library/Caches", uuidRoot + "/tmp"]) &&
    CleanerSafetyPolicy.normalizedNonOverlappingSubroots([uuidRoot + "/Library/Caches", uuidRoot + "/Library/Caches/sub"]).count == 1,
    "overlapping subroots deduplicated")

    for mode: UInt32 in [0o644, 0o755, 0o600, 0o700, 0o444, 0o400, 0o640] {
        expect(AdLockReceiptPolicy.sanitizedPOSIXMode(storedMode: mode) == mode_t(mode),
               "AdLock mode round trip \(String(mode, radix: 8))")
    }
    expect(AdLockReceiptPolicy.sanitizedPOSIXMode(storedMode: 0o100644) == mode_t(0o644), "full st_mode masked to permissions")
    expect(AdLockReceiptPolicy.sanitizedPOSIXMode(storedMode: 0) == mode_t(0o755), "zero mode fallback safe default")

}

// MARK: - Extra tests: container

func runExtraTests_container() {
    print("CONTAINER_EXTRA_BEGIN")
    let beforeFailures = failures

    // 1. iOS 27.2 com.apple.containermanager.identity parsing
    let validText = "v: 01\nschema: 002\nuuid: 11111111-2222-3333-4444-555555555555\nidentifier: com.example.app\n"
    expect(parseContainerManagerIdentity(xattrData: Data(validText.utf8)) == "com.example.app",
           "identity xattr parses identifier line")
    let crlf = Data("v: 01\r\nidentifier: group.com.example.group\r\n".utf8)
    expect(parseContainerManagerIdentity(xattrData: crlf) == "group.com.example.group",
           "identity xattr parses CRLF group identifier")
    expect(parseContainerManagerIdentity(xattrData: Data()) == nil, "empty identity xattr returns nil")
    expect(parseContainerManagerIdentity(xattrData: Data([0xff, 0xfe, 0x00, 0x80])) == nil,
           "corrupt non-UTF8 identity xattr returns nil")
    expect(parseContainerManagerIdentity(xattrData: Data("identifier: a\nidentifier: b\n".utf8)) == nil,
           "duplicate identifier lines rejected")
    expect(parseContainerManagerIdentity(xattrData: Data("identifier: bad value\n".utf8)) == nil,
           "identifier with whitespace rejected")
    expect(parseContainerManagerIdentity(xattrData: Data("v: 01\nschema: 002\n".utf8)) == nil,
           "identity without identifier returns nil")
    expect(parseContainerManagerIdentity(xattrData: Data("v: \(String(repeating: "x", count: 4100))".utf8)) == nil,
           "oversized identity xattr rejected")
    expect(ContainerIdentityAttribute.parse(xattrData: Data(" identifier: com.trimmed.ok \n".utf8)) == "com.trimmed.ok",
           "identity parser wrapper and trimming agree")

    // 2. LS existence-aware preference
    expect(LaunchServicesStore.preferredExistingPath(among: ["/dead", "/live"], fileExists: { $0 == "/live" }) == "/live",
           "preferredExistingPath skips nonexistent first candidate")
    expect(LaunchServicesStore.preferredExistingPath(among: ["/dead1", "/dead2"], fileExists: { _ in false }) == nil,
           "preferredExistingPath returns nil when all dead")
    expect(LaunchServicesStore.preferredExistingPath(among: ["", "/live"], fileExists: { !$0.isEmpty }) == "/live",
           "preferredExistingPath ignores empty strings")
    expect(LaunchServicesStore.preferredExistingBundlePath(
        among: ["/old/missing.app", "/new/Current.app", "/new/NotBundle"],
        fileExists: { $0 == "/new/Current.app" || $0 == "/new/NotBundle" }
    ) == "/new/Current.app", "bundle path prefers existing .app directory")

    // 3. Relative path normalization and collisions
    let normA = MigrationTargetSafetyPolicy.normalizeRelativePath("Library//Caches/")
    let normB = MigrationTargetSafetyPolicy.normalizeRelativePath("Library/Caches")
    expect(normA != nil && normA == normB, "normalizeRelativePath folds double slashes and trailing slash")
    expect(MigrationTargetSafetyPolicy.normalizeRelativePath("../evil") == nil, "normalize rejects ..")
    expect(MigrationTargetSafetyPolicy.normalizeRelativePath("/etc/passwd") == nil, "normalize rejects absolute")
    expect(MigrationTargetSafetyPolicy.normalizeRelativePath("") == nil, "normalize rejects empty")
    expect(MigrationTargetSafetyPolicy.normalizeRelativePath(".") == nil, "normalize rejects dot-only")
    expect(MigrationTargetSafetyPolicy.normalizeRelativePath("./a.txt") == "a.txt", "normalize drops ./ prefix")

    let dupCollisions = MigrationTargetSafetyPolicy.targetPathCollisions([
        (relativePath: "a.txt", isDirectory: false), (relativePath: "./a.txt", isDirectory: false)
    ])
    expect(dupCollisions == ["a.txt"], "collision check flags a.txt vs ./a.txt")
    let treeCollisions = MigrationTargetSafetyPolicy.targetPathCollisions([
        (relativePath: "file", isDirectory: false), (relativePath: "file/sub", isDirectory: false)
    ])
    expect(treeCollisions.contains("file"), "collision check flags file vs file/sub")
    expect(MigrationTargetSafetyPolicy.targetPathCollisions([
        (relativePath: "a", isDirectory: true), (relativePath: "b", isDirectory: false)
    ]).isEmpty, "distinct targets have no collision")

    // 4. Direct symlink-escape proof against write/remove helpers (zero outside side effects)
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("3106-symlink-proof-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("targetRoot", isDirectory: true)
    let outside = base.appendingPathComponent("outsideSystemDir", isDirectory: true)
    try! fm.createDirectory(at: root.appendingPathComponent("Library/Real"), withIntermediateDirectories: true)
    try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
    let sentinel = outside.appendingPathComponent("sentinel.txt")
    try! Data("ORIGINAL_SENTINEL".utf8).write(to: sentinel)
    try! fm.createSymbolicLink(atPath: root.appendingPathComponent("Library/Link").path,
                              withDestinationPath: outside.path)
    try! fm.createSymbolicLink(atPath: root.appendingPathComponent("Library/LeafLink").path,
                              withDestinationPath: sentinel.path)

    do {
        try MigrationTargetSafetyPolicy.writeFileNoFollow(
            targetRoot: root.path, relativePath: "Library/Link/sentinel.txt",
            data: Data("OVERWRITTEN".utf8))
        expect(false, "symlink ancestor write must throw")
    } catch { expect(true, "symlink ancestor overwrite threw") }

    do {
        try MigrationTargetSafetyPolicy.writeFileNoFollow(
            targetRoot: root.path, relativePath: "Library/Link/created.txt",
            data: Data("ESCAPE".utf8))
        expect(false, "symlink ancestor create must throw")
    } catch { expect(true, "symlink ancestor create threw") }

    do {
        try MigrationTargetSafetyPolicy.removeFileNoFollow(
            targetRoot: root.path, relativePath: "Library/Link/sentinel.txt")
        expect(false, "symlink ancestor delete must throw")
    } catch { expect(true, "symlink ancestor delete threw") }

    do {
        try MigrationTargetSafetyPolicy.writeFileNoFollow(
            targetRoot: root.path, relativePath: "Library/LeafLink",
            data: Data("THROUGH_LEAF".utf8))
        expect(false, "leaf symlink write must throw")
    } catch { expect(true, "leaf symlink write threw") }

    do {
        try MigrationTargetSafetyPolicy.removeFileNoFollow(
            targetRoot: root.path, relativePath: "Library/LeafLink")
        expect(false, "leaf symlink remove via helper must throw")
    } catch { expect(true, "leaf symlink remove refused") }

    let sentinelAfter = try? String(contentsOf: sentinel, encoding: .utf8)
    expect(sentinelAfter == "ORIGINAL_SENTINEL", "outside sentinel content byte-identical after all attacks")
    expect(!fm.fileExists(atPath: outside.appendingPathComponent("created.txt").path),
           "outside directory gained zero files from symlink escape attempts")
    var linkStat = stat()
    expect(lstat(root.appendingPathComponent("Library/Link").path, &linkStat) == 0
           && (linkStat.st_mode & S_IFMT) == S_IFLNK, "target symlink itself was not deleted")

    // Real path inside root still works
    try? MigrationTargetSafetyPolicy.writeFileNoFollow(
        targetRoot: root.path, relativePath: "Library//Real/./ok.bin",
        data: Data("ok".utf8))
    expect(fm.fileExists(atPath: root.appendingPathComponent("Library/Real/ok.bin").path),
           "safe real path write succeeds inside root")
    try? MigrationTargetSafetyPolicy.removeFileNoFollow(targetRoot: root.path, relativePath: "Library/Real/ok.bin")
    expect(!fm.fileExists(atPath: root.appendingPathComponent("Library/Real/ok.bin").path),
           "safe real path remove succeeds inside root")

    try? fm.removeItem(at: base)
    print("CONTAINER_EXTRA_END checksAdded=\(checks) extraFailures=\(failures - beforeFailures)")
}


// MARK: - Cross-backend failure-code mapping separation (spec 09)

func runExtraTests_errorCodes() {
    expect(GrantRetry.failureKey(for: -8) == "sandbox.error.token_unopenable", "-8 stays token_unopenable")
    expect(GrantRetry.failureKey(for: -9) == "sandbox.error.token_read_only", "-9 stays token_read_only")
    expect(GrantRetry.failureKey(for: -12) == "sandbox.error.swap_busy", "-12 maps to swap_busy")
    expect(GrantRetry.failureKey(for: -13) == "sandbox.error.swap_recovery_failed", "-13 maps to swap_recovery_failed")
    expect(GrantRetry.failureKey(for: -4097) == "sandbox.error.xpc_interrupted_4097", "-4097 maps to xpc_interrupted_4097")
}
