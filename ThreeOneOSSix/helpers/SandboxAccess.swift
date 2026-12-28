import Foundation

/// The container-access backend selected for the running OS.
///
/// - `kernel`: iOS 17/18 kernel exploit chain (unchanged from 3105).
/// - `badQuery`: the original bad_query grant for iOS 26.0–26.6.1.
/// - `worseQuery`: worse_query sandbox escape for iOS 26.7+ and 27.x.
/// - `hotd0g`: hotd0g sandbox escape for iOS 27.3 builds past the worse_query
///   patch (build-gated, spec 08-00-hotd0g-backend).
enum SandboxBackend: String {
    case kernel
    case badQuery
    case worseQuery
    case hotd0g
    case unsupported

    var displayName: String {
        switch self {
        case .kernel: return "kernel"
        case .badQuery: return "bad_query"
        case .worseQuery: return "worse_query"
        case .hotd0g: return "hotd0g"
        case .unsupported: return "unsupported"
        }
    }
}

/// One place for every sandbox grant. Callers keep treating the return value as
/// an opaque `Int64` handle, so the rest of the app did not need to change.
enum SandboxAccess {
    static var backend: SandboxBackend {
        let v = AppInfo.versionTuple
        if ExploitSupportPolicy.supportsKernelExploit(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            isA10: DeviceCPU.isA10
        ) {
            return .kernel
        }
        if ExploitSupportPolicy.supportsWorseQuery(major: v.major, minor: v.minor, patch: v.patch, build: AppInfo.cachedOSBuild) {
            return .worseQuery
        }
        if ExploitSupportPolicy.supportsHotD0g(major: v.major, minor: v.minor, patch: v.patch, build: AppInfo.cachedOSBuild) {
            return .hotd0g
        }
        if ExploitSupportPolicy.supportsBadQuery(major: v.major, minor: v.minor, patch: v.patch) {
            return .badQuery
        }
        return .unsupported
    }

    static var appGroup: String? {
        worse_query_app_group()
    }

    static var hasAppGroup: Bool { appGroup != nil }

    static var needsWorseQuery: Bool { backend == .worseQuery }

    /// System Data and System Groups are only reachable through worse_query on
    /// iOS 27; iOS 26 (either backend) and the kernel path keep their old
    /// visibility rules.
    static var systemAreasReachable: Bool {
        switch backend {
        case .kernel, .badQuery:
            return true
        case .worseQuery:
            return AppInfo.versionTuple.major >= 27
        case .hotd0g:
            // hotd0g only covers /private/var/mobile/{Containers,Media,Library};
            // System Data and System Groups live outside that tree.
            return false
        case .unsupported:
            return false
        }
    }

    /// True when the current backend can reach Shared/SystemGroup containers
    /// (MobileGestalt cache, ConfigurationProfiles → Supervised Mode, …).
    /// Only worse_query grants those on iOS 26.7+; the bad_query backend
    /// (iOS 26.0–26.6.1) covers app/daemon/group containers only, and the
    /// kernel backend reaches whatever the kernel permits but historically
    /// the 3105 lineage used it without SystemGroup writes.
    static var systemGroupWritable: Bool {
        // kernel (iOS 17/18) escapes the sandbox entirely and reaches system
        // groups; worse_query grants them on 26.7+/27. Only bad_query
        // (26.0-26.6.1) cannot.
        backend == .worseQuery || backend == .kernel
    }

    /// True when worse_query's App-Group technique is REQUIRED but the
    /// device cannot run it (e.g. iOS 26.0–26.6.1 on bad_query, or a
    /// missing App Group entitlement).
    static var systemGroupFeaturesUnavailable: Bool {
        !systemGroupWritable
    }

    /// System Groups' parent cannot be listed on 27.0.1; callers fall back to
    /// probing known container names.
    static var systemGroupParentListable: Bool {
        let v = AppInfo.versionTuple
        return !(v.major == 27 && v.minor == 0 && v.patch == 1)
    }

    /// Heals an interrupted Caches swap. Called once at launch.
    static func prepare() {
        guard backend == .worseQuery else { return }
        if worse_query_recover() {
            invalidateProbeCache()
        } else {
            log("sandbox: worse_query recovery failed even after reset — "
                + "open Settings → Reset Access Cache")
        }
    }

    /// A lightweight activation probe used by the UI. It verifies the App Group
    /// exists for worse_query, and that the previous grant path is usable for
    /// bad_query.
    static func probe() -> Bool {
        switch backend {
        case .kernel:
            return KernelExploit.hasKernelSandboxAccess()
        case .badQuery:
            let handle = grant(path: ContainerStore.appDataRoot)
            if handle >= 0 {
                release(handle)
                return true
            }
            return false
        case .worseQuery:
            // Probe worse_query itself first (no fallback inside raw helper).
            if probeWorseQueryRaw() {
                setHotd0gFallback(active: false, reason: "worse_query probe ok")
                return true
            }
            // worse_query unavailable (unlocked/not run) or failing: try hotd0g
            // with its own real connect + verified grant probe before calling
            // the backend usable (spec D-04 multi-backend fallback).
            if Hotd0gAccess.connect(), Hotd0gAccess.probe() {
                setHotd0gFallback(
                    active: true,
                    reason: "worse_query probe failed; hotd0g connect+probe verified"
                )
                log("sandbox: worse_query probe failed — hotd0g fallback verified and active")
                return true
            }
            setHotd0gFallback(active: false, reason: "worse_query probe failed and hotd0g probe failed")
            log("sandbox: worse_query probe failed and hotd0g fallback probe failed")
            return false
        case .hotd0g:
            return Hotd0gAccess.probe()
        case .unsupported:
            return false
        }
    }

    // MARK: - Cached probe (T-006)

    private static let probeCacheLock = NSLock()
    private static var probeCache: (value: Bool, at: Date)?
    private static let probeCacheTTL: TimeInterval = 30

    /// `probe()` with a 30-second TTL cache. `hasSandboxAccess()` runs on
    /// every listFiles refresh (ContainerStore), so the real grant chain must
    /// not re-run per refresh. `invalidateWorseQueryCache()` clears this so a
    /// retry never trusts a stale probe result.
    static func probeCached() -> Bool {
        probeCacheLock.lock()
        if let cached = probeCache, Date().timeIntervalSince(cached.at) < probeCacheTTL {
            probeCacheLock.unlock()
            return cached.value
        }
        probeCacheLock.unlock()

        let value = probe()
        probeCacheLock.lock()
        probeCache = (value, Date())
        probeCacheLock.unlock()
        return value
    }

    /// Drops the 30s probe result. Must run after a repair, otherwise probe
    /// keeps reporting the pre-repair failure and every caller stays blocked.
    static func invalidateProbeCache() {
        probeCacheLock.lock()
        probeCache = nil
        probeCacheLock.unlock()
        worse_query_invalidate_caches()
    }

    private static let repairLock = NSLock()
    private static var lastRepairAt: Date = .distantPast
    private static let repairInterval: TimeInterval = 60

    /// Repairs the App Group's access cache at most once a minute. Returns
    /// true when it was reset, so the caller can retry the grant immediately.
    @discardableResult
    static func repairAccessCacheIfNeeded() -> Bool {
        repairLock.lock()
        defer { repairLock.unlock() }
        guard Date().timeIntervalSince(lastRepairAt) >= repairInterval else { return false }
        lastRepairAt = Date()
        let ok = worse_query_reset_access_cache()
        if ok {
            setHotd0gFallback(active: false, reason: "access cache repaired; retrying worse_query")
            invalidateProbeCache()
            log("sandbox: access cache reset — retrying the grant chain")
        } else {
            log("sandbox: access cache reset failed — Settings → Reset Access Cache")
        }
        return ok
    }

    // MARK: - hotd0g fallback & handle provenance tracking

    private static let fallbackLock = NSLock()
    private static var hotd0gFallbackActive = false
    private static var fallbackReason = "none"
    private static var trackedHotd0gHandles = Set<Int64>()
    private static var automaticFallbackNoticeText: String? = nil

    private static func setHotd0gFallback(active: Bool, reason: String) {
        fallbackLock.lock()
        hotd0gFallbackActive = active
        fallbackReason = reason
        if !active { automaticFallbackNoticeText = nil }
        fallbackLock.unlock()
    }

    private static func isHotd0gFallbackActive() -> Bool {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        return hotd0gFallbackActive
    }

    private static func noteHotd0gHandle(_ handle: Int64, reason: String) {
        fallbackLock.lock()
        trackedHotd0gHandles.insert(handle)
        fallbackReason = reason
        fallbackLock.unlock()
    }

    static var fallbackDiagnosticSummary: String {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        return "active=\(hotd0gFallbackActive ? "yes" : "no"), hotd0gHandles=\(trackedHotd0gHandles.count), reason=\(fallbackReason)"
    }

    private static func markAutomaticFallback(reason: String) {
        fallbackLock.lock()
        automaticFallbackNoticeText = reason
        fallbackLock.unlock()
    }

    /// Non-nil when a grant in this session had to fall back from worse_query
    /// to hotd0g — drives the user-visible route notice in Cleaner / Unlock UI.
    static var automaticFallbackNotice: String? {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        return automaticFallbackNoticeText
    }

    /// Raw worse_query grant with:
    /// - `-12` (swap lock busy): up to 3 short backoff retries (0.15s/0.3s/0.45s),
    ///   never repair/reset on lock contention. `grant` callers run on service
    ///   queues (blocking POSIX grant API already); sleeps are bounded (<1s).
    /// - `-5` (access cache needs repair): 60s-rate-limited explicit repair once.
    /// - `-13` (Recover failure): NEVER triggers Reset/repair.
    private static func worseQueryGrantRaw(path clean: String, writable: Bool) -> Int64 {
        var pathC = clean.utf8CString.map { Int8($0) }
        var handle: Int64 = writable ? worse_query_grant_ex(&pathC, 1) : worse_query_grant(&pathC)
        for delay in [0.15, 0.3, 0.45] where handle == -12 {
            Thread.sleep(forTimeInterval: delay)
            pathC = clean.utf8CString.map { Int8($0) }
            handle = writable ? worse_query_grant_ex(&pathC, 1) : worse_query_grant(&pathC)
        }
        // -5 = the App Group's Library/Caches is in a state the swap
        // cannot start from (or non-regular lock). Repair once (throttled)
        // and ask again; -13 and -12 intentionally never enter here.
        if handle == -5, repairAccessCacheIfNeeded() {
            pathC = clean.utf8CString.map { Int8($0) }
            handle = writable ? worse_query_grant_ex(&pathC, 1) : worse_query_grant(&pathC)
        }
        return handle
    }

    private static func probeWorseQueryRaw() -> Bool {
        guard let group = appGroup,
              let groupURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group
              ) else {
            log("sandbox: no App Group entitlement — worse_query cannot run")
            return false
        }
        if worseQueryGrantRaw(path: groupURL.path, writable: true) >= 0 {
            return true
        }
        if worseQueryGrantRaw(path: ContainerStore.appDataRoot, writable: true) >= 0 {
            return true
        }
        return false
    }

    /// Explicit user-initiated "Reset Access Cache" entry point for Settings /
    /// Diagnostics UI. Uses the non-destructive quarantine rename in C (no
    /// removeItem of user data) and clears probe + fallback caches so the next
    /// probe re-evaluates backends from scratch.
    @discardableResult
    static func resetAccessCacheExplicit() -> Bool {
        let ok = worse_query_reset_access_cache()
        setHotd0gFallback(active: false, reason: ok ? "manual access-cache reset" : "manual reset failed")
        invalidateProbeCache()
        log("sandbox: explicit access cache reset -> \(ok ? "ok" : "FAILED")")
        return ok
    }

    static func grant(path: String, writable: Bool = false) -> Int64 {
        let clean = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        var handle: Int64
        let recordBackend = backend.displayName
        switch backend {
        case .kernel:
            handle = -1
        case .badQuery:
            var pathC = clean.utf8CString.map { Int8($0) }
            handle = bad_query(&pathC, true, nil, false)
        case .worseQuery:
            let canon = Hotd0gAccess.canonicalPrivatePath(clean)
            let v = AppInfo.versionTuple
            let allowsHD = ExploitSupportPolicy.allowsHotD0gFallback(
                major: v.major, minor: v.minor, patch: v.patch,
                build: AppInfo.cachedOSBuild
            )
            let hotD0gPathOK = allowsHD && ExploitSupportPolicy.isHotD0gReachablePath(canon)

            // Already-proven session fallback stays preferred for reachable roots.
            if isHotd0gFallbackActive(), hotD0gPathOK {
                let hd = Hotd0gAccess.grant(path: canon, writable: writable)
                if hd >= 0 {
                    noteHotd0gHandle(hd, reason: "fallback active; hotd0g grant ok")
                    markAutomaticFallback(reason: "fallback active; hotd0g grant ok")
                    SandboxDiagnostics.record(code: hd, path: clean, backend: "hotd0g(fallback)")
                    return hd
                }
            }

            if hotD0gPathOK && ExploitSupportPolicy.prefersHotD0gOverWorseQuery(path: canon) {
                // Non-container Library/Media paths are refused by worse_query's
                // class-7 group Caches query (-6): hotd0g goes first there.
                let hdFirst = Hotd0gAccess.grant(path: canon, writable: writable)
                if hdFirst >= 0 {
                    noteHotd0gHandle(hdFirst, reason: "library/media hotd0g-first grant ok")
                    markAutomaticFallback(reason: "Library/Media uses hotd0g route")
                    SandboxDiagnostics.record(code: hdFirst, path: clean, backend: "hotd0g(library-first)")
                    return hdFirst
                }
                let wqHandle = worseQueryGrantRaw(path: clean, writable: writable)
                if wqHandle >= 0 {
                    handle = wqHandle
                } else {
                    log("sandbox: library-first hotd0g failed (\(hdFirst)) and worse_query failed (\(wqHandle)) path=\(clean)")
                    handle = (hdFirst == Hotd0gAccess.xpcInterruptedCode) ? hdFirst : wqHandle
                }
            } else {
                // Legacy route first; if worse_query refuses (and it is not a
                // transient -12 swap lock-busy), automatically fall back to
                // hotd0g on hotd0g-reachable roots. Hotd0gAccess.grant applies
                // its own XPC cooldown short-circuit internally.
                handle = worseQueryGrantRaw(path: clean, writable: writable)
                if handle < 0, handle != -12, hotD0gPathOK {
                    let hd = Hotd0gAccess.grant(path: canon, writable: writable)
                    if hd >= 0 {
                        noteHotd0gHandle(
                            hd,
                            reason: "worse_query returned \(handle); hotd0g verified grant for \(canon.prefix(80))"
                        )
                        markAutomaticFallback(reason: "worse_query \(handle) -> hotd0g ok")
                        SandboxDiagnostics.record(code: hd, path: clean, backend: "hotd0g(fallback)")
                        return hd
                    }
                    log("sandbox: hotd0g fallback failed after worse_query \(handle) (hotd0g \(hd)) path=\(clean)")
                    // Surface -4097 (actionable signing/service guidance) over a
                    // generic container refusal code like -6 / -8.
                    if hd == Hotd0gAccess.xpcInterruptedCode {
                        handle = hd
                    }
                }
            }
        case .hotd0g:
            handle = Hotd0gAccess.grant(path: clean, writable: writable)
            if handle >= 0 { noteHotd0gHandle(handle, reason: "hotd0g primary grant") }
        case .unsupported:
            handle = -1
        }
        // Diagnostics-only side effect (spec 02-00-ios27-grant-hardening):
        // the ~20 call sites keep treating the return value as opaque, so
        // failures surface here instead of being swallowed upstream.
        SandboxDiagnostics.record(code: handle, path: clean, backend: recordBackend)
        return handle
    }

    /// Throwing variant for services that surface grant failures to the user
    /// instead of letting a negative handle cascade into a generic write error.
    static func grantOrThrow(path: String, writable: Bool = false) throws -> Int64 {
        let handle = grant(path: path, writable: writable)
        guard handle >= 0 else {
            throw GrantFailure.denied(
                code: handle,
                path: path,
                backend: backend.displayName
            )
        }
        return handle
    }

    /// Drops every cached worse_query token. Used by the retry path when a
    /// write hits EPERM/EACCES despite a successful grant — a stale token in
    /// the LRU cache is the usual suspect.
    static func invalidateWorseQueryCache() {
        guard backend == .worseQuery else { return }
        worse_query_forget_all()
        probeCacheLock.lock()
        probeCache = nil
        probeCacheLock.unlock()
        log("sandbox: worse_query token cache invalidated")
    }

    /// Grant → body → on EPERM/EACCES drop the token cache, re-grant and
    /// retry the body exactly once (spec D-05). Backend split:
    /// - kernel (iOS 17/18): grants do not exist here (-1 = "not needed"),
    ///   the body runs bare, exactly like the pre-hardening call sites that
    ///   ignored the handle.
    /// - badQuery (26.0–26.6.1): legacy grant-then-run semantics, no retry
    ///   (that backend has its own, already-verified behavior).
    /// - worseQuery (26.7+/27): the full retry chain via GrantRetry.withRetry.
    ///
    /// macOS harness note: on macOS the backend resolves to worseQuery
    /// (Darwin 27) but grants are meaningless — grant returns -1 and the
    /// verify_* harnesses rely on that being non-fatal — so the retry chain
    /// is iOS-only.
    static func withGrant<T>(
        directory: String,
        writable: Bool = false,
        body: () throws -> T
    ) throws -> T {
        switch backend {
        case .kernel:
            return try body()
        case .badQuery:
            let handle = grant(path: directory, writable: writable)
            guard handle >= 0 else {
                throw GrantFailure.denied(
                    code: handle,
                    path: directory,
                    backend: SandboxBackend.badQuery.displayName
                )
            }
            return try body()
        case .worseQuery:
#if os(iOS)
            return try GrantRetry.withRetry(
                directory: directory,
                backend: backend.displayName,
                grant: { grant(path: $0, writable: writable) },
                invalidate: { invalidateWorseQueryCache() },
                body: body
            )
#else
            _ = grant(path: directory, writable: writable)
            return try body()
#endif
        case .hotd0g:
            // hotd0g grants are verified inside Hotd0gAccess.grant. A failed
            // grant MUST throw — body() never runs without sandbox access.
            let handle = grant(path: directory, writable: writable)
            guard handle >= 0 else {
                throw GrantFailure.denied(
                    code: handle,
                    path: directory,
                    backend: SandboxBackend.hotd0g.displayName
                )
            }
            return try body()
        case .unsupported:
            throw GrantFailure.denied(
                code: -1,
                path: directory,
                backend: backend.displayName
            )
        }
    }

    static func release(_ handle: Int64) {
        guard handle >= 0 else { return }
        // Release by token provenance, not current backend: a handle obtained
        // via hotd0g fallback must never be passed to worse_query_release.
        fallbackLock.lock()
        let isHotd0g = trackedHotd0gHandles.remove(handle) != nil
        fallbackLock.unlock()
        if isHotd0g {
            Hotd0gAccess.release(handle)
            return
        }
        switch backend {
        case .kernel:
            break
        case .badQuery:
            bad_query_release(handle)
        case .worseQuery:
            worse_query_release(handle)
        case .hotd0g:
            Hotd0gAccess.release(handle)
        case .unsupported:
            break
        }
    }
}