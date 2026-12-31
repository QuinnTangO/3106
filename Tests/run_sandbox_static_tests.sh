#!/bin/bash
# Static guardrails for the iOS 27 grant-chain hardening (spec
# 02-00-ios27-grant-hardening, T-009). Grep-level assertions that each
# hardening stays in place; wired into run_policy_tests.sh so CI runs it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/ThreeOneOSSix"

fail() { echo "FAIL: $1" >&2; exit 1; }

# T-003: lstat is no longer a hard gate — -254 must never be returned again.
if grep -q 'return -254' "$SRC/exploit/worse_query.m"; then
  fail "-254 hard gate returned from grant again (T-003 regression)"
fi

# T-004 (tightened 09-00 D-02): flags candidate table keeps at least 2 known-good
# non-zero entries, and never regains blind bit-flips or the 0 flags fallback.
CANDIDATES=$(grep -c '0x[0-9A-Fa-f]\{16\}ULL,' "$SRC/exploit/worse_query.m" || true)
if [ "$CANDIDATES" -lt 2 ]; then
  fail "flags candidate table shrank below 2 known-good entries (T-004 regression)"
fi
for blind in '0x0000004000000000ULL' '0x0000001000000000ULL' '0x0000000000000000ULL'; do
  if grep -q "$blind" "$SRC/exploit/worse_query.m"; then
    fail "blind/zero flags candidate returned: $blind (09-00 D-02)"
  fi
done

# T-004: the learned-preference key carries the OS-major suffix; the legacy
# un-versioned string constant must not come back.
if ! grep -q 'wq.preferredQueryFlags.v' "$SRC/exploit/worse_query.m"; then
  fail "versioned preference key missing (T-004 regression)"
fi
if grep -q '@"wq.preferredQueryFlags"' "$SRC/exploit/worse_query.m"; then
  fail "legacy un-versioned preference key constant is back (T-004 regression)"
fi

# T-005: write probe + grant_ex API present; legacy grant forwards read-only.
grep -q 'WQPathWriteProbe' "$SRC/exploit/worse_query.m" \
  || fail "write probe missing (T-005 regression)"
grep -q 'worse_query_grant_ex(const char \*path' "$SRC/exploit/worse_query.h" \
  || fail "grant_ex declaration missing (T-005 regression)"
grep -q 'worse_query_grant_ex(path, 0)' "$SRC/exploit/worse_query.m" \
  || fail "legacy grant no longer forwards read-only (T-005 regression)"

# T-006: real probe with TTL wired into hasSandboxAccess.
grep -q 'probeCached' "$SRC/helpers/SandboxAccess.swift" \
  || fail "TTL-cached probe missing (T-006 regression)"
if grep -q 'return SandboxAccess.hasAppGroup' "$SRC/helpers/KernelExploit.swift"; then
  fail "hasSandboxAccess fell back to the bare entitlement check (T-006 regression)"
fi

# T-007: retry wired into all three write services (FileReplace/MobileGestalt
# go through withGrant; FileManagerService uses the GrantRetry classification
# directly because transferItem does not own its grant).
grep -q 'withGrant(directory:' "$SRC/helpers/FileReplaceService.swift" \
  || fail "FileReplaceService lost its withGrant integration (T-007 regression)"
grep -q 'withGrant(directory:' "$SRC/helpers/MobileGestaltService.swift" \
  || fail "MobileGestaltService lost its withGrant integration (T-007 regression)"
grep -q 'GrantRetry.isPermissionDenied' "$SRC/helpers/FileManagerService.swift" \
  || fail "FileManagerService lost its permission-denial retry (T-007 regression)"

# T-002: trilingual sandbox.* keys stay present (the alignment test checks
# parity across languages; this checks presence against accidental removal).
# 24 keys: 10 error codes + 3 banner + 11 diagnostics view.
for lang in zh-Hans en vi ko; do
  COUNT=$(grep -c '^"sandbox\.' "$SRC/$lang.lproj/Localizable.strings" || true)
  if [ "$COUNT" -lt 29 ]; then
    fail "$lang lost sandbox.* keys ($COUNT < 29) (T-002/T-011 regression)"
  fi
done

# T-011: the access cache must be able to repair itself. The 3.2.7 port only
# recovered and then failed closed, so a leftover Caches link disabled every
# grant forever (tried=[] last=-4).
grep -q 'static BOOL WQCacheSwapReset' "$SRC/exploit/worse_query.m" \
  || fail "WQCacheSwapReset missing (T-011 regression)"
grep -q 'WQCacheLockOpenForRepair' "$SRC/exploit/worse_query.m" \
  || fail "lock repair missing (T-011 regression)"
grep -q 'BOOL worse_query_reset_access_cache' "$SRC/exploit/worse_query.m" \
  || fail "manual reset entry point missing (T-011 regression)"
grep -q 'return -5' "$SRC/exploit/worse_query.m" \
  || fail "access-cache-broken code -5 missing (T-011 regression)"
grep -q 'handle == -5, repairAccessCacheIfNeeded()' "$SRC/helpers/SandboxAccess.swift" \
  || fail "Swift grant no longer repairs -5 and retries (T-011 regression)"
grep -q 'invalidateProbeCache' "$SRC/helpers/SandboxAccess.swift" \
  || fail "probe cache invalidation missing (T-011 regression)"

# T-012: hardware/AI toggles must read CacheData slots, not CacheExtra.
test -f "$SRC/helpers/MGCacheLayout.swift" || fail "MGCacheLayout.swift missing (T-012 regression)"
test -f "$SRC/kexploit/MGImageReader.m" || fail "MGImageReader.m missing (T-012 regression)"
grep -q 'enum GestaltCacheDataBridge' "$SRC/helpers/GestaltPresets.swift" \
  || fail "CacheData bridge missing (T-012 regression)"
grep -q 'MGCacheDataCoordinator.shared.resolveValidated' "$SRC/helpers/GestaltPresets.swift" \
  || fail "preset state no longer resolves CacheData (T-012 regression)"
grep -q 'MGImageReader.m in Sources' "$ROOT/ThreeOneOSSix.xcodeproj/project.pbxproj" \
  || fail "MGImageReader.m not in the build (T-012 regression)"
grep -q 'MGCacheLayout.swift in Sources' "$ROOT/ThreeOneOSSix.xcodeproj/project.pbxproj" \
  || fail "MGCacheLayout.swift not in the build (T-012 regression)"

# spec 08-00-hotd0g-backend: the hotd0g shim must stay registered in the
# build and reachable from the bridging header; the .hotd0g backend must be
# wired into SandboxAccess and KernelExploit.
test -f "$SRC/exploit/hotd0g/Hotd0gShim.m" || fail "Hotd0gShim.m missing (hotd0g regression)"
test -f "$SRC/exploit/hotd0g/Hotd0gShim.h" || fail "Hotd0gShim.h missing (hotd0g regression)"
grep -q 'Hotd0gShim.m in Sources' "$ROOT/ThreeOneOSSix.xcodeproj/project.pbxproj" \
  || fail "Hotd0gShim.m not in the build (hotd0g regression)"
grep -q 'Hotd0gAccess.swift in Sources' "$ROOT/ThreeOneOSSix.xcodeproj/project.pbxproj" \
  || fail "Hotd0gAccess.swift not in the build (hotd0g regression)"
grep -q 'exploit/hotd0g/Hotd0gShim.h' "$SRC/ThreeOneOSSix-Bridging-Header.h" \
  || fail "Hotd0gShim.h missing from bridging header (hotd0g regression)"
grep -q 'case hotd0g' "$SRC/helpers/SandboxAccess.swift" \
  || fail ".hotd0g backend missing from SandboxAccess (hotd0g regression)"
grep -q 'Hotd0gAccess.probe()' "$SRC/helpers/SandboxAccess.swift" \
  || fail ".hotd0g probe not wired (hotd0g regression)"
grep -q 'case .hotd0g' "$SRC/helpers/KernelExploit.swift" \
  || fail ".hotd0g branch missing from KernelExploit (hotd0g regression)"

# spec 09-00 D-01/D-02 hardening guardrails: hotd0g real handle lifecycle,
# worse_query non-destructive cache lifecycle, and fail-closed withGrant.
grep -q 'void hd_release_extension_handle(int64_t handle);' "$SRC/exploit/hotd0g/Hotd0gShim.h" \
  || fail "hd_release_extension_handle missing from Hotd0gShim.h"
grep -q 'void hd_reset_connection(void);' "$SRC/exploit/hotd0g/Hotd0gShim.h" \
  || fail "hd_reset_connection missing from Hotd0gShim.h"
grep -q 'int hd_connection_state(void);' "$SRC/exploit/hotd0g/Hotd0gShim.h" \
  || fail "hd_connection_state missing from Hotd0gShim.h"
grep -q 'hd_release_extension_handle' "$SRC/helpers/Hotd0gAccess.swift" \
  || fail "Hotd0gAccess never releases shim handles"
if grep -q 'handle > 0' "$SRC/exploit/hotd0g/Hotd0gShim.m" "$SRC/helpers/Hotd0gAccess.swift"; then
  fail "handle > 0 rejects valid consume handle 0"
fi
if grep -q 'syntheticBase\|0x4844_0000\|_ = unlinkat' "$SRC/helpers/Hotd0gAccess.swift"; then
  fail "synthetic hotd0g handles or ignored unlinkat probe are back"
fi
grep -q 'UUID().uuidString' "$SRC/helpers/Hotd0gAccess.swift" \
  || fail "write probe name must use UUID"
grep -q 'evaluateWriteProbe' "$SRC/helpers/Hotd0gAccess.swift" \
  || fail "pure write probe verdict missing"
grep -q 'canonicalPrivatePath' "$SRC/helpers/Hotd0gAccess.swift" \
  || fail "canonical path policy missing from Hotd0gAccess"
grep -q 'releaseAllTracked' "$SRC/helpers/Hotd0gAccess.swift" \
  || fail "releaseAllTracked missing from Hotd0gAccess"
grep -q 'urlMatches' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "photos traversal lost urlMatches check"
# hotd0g carrier/route regression guards (Erosion-CN v1.0.19 aligned):
# 27.3 does not index hidden dotfiles, Library must not use Photos traversal.
grep -q '3106.carrier' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "visible local carrier file missing from Hotd0gShim.m"
if grep -q 'CarrierMarker_DoNotDelete' "$SRC/exploit/hotd0g/Hotd0gShim.m"; then
  fail "hidden CarrierMarker dotfile is back (iOS 27.3 FileProvider does not index it)"
fi
grep -q 'stringByDeletingLastPathComponent' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "local carrier relative path must be based on Documents, not the carrier file"
grep -q 'ResolveLocalCarrierFid' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "Library fid=<inode> local-carrier route missing"
if awk '/^NSDictionary \*hd_photos_grant\(/,/^}/' "$SRC/exploit/hotd0g/Hotd0gShim.m" | grep -q 'libraryRoot'; then
  fail "hd_photos_grant must not accept Library paths"
fi
grep -q 'BMStripSandboxExtensionKeys' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "0xf080/0xf081 bookmark strip helper missing"
grep -q 'hd_reset_connection()' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "shim does not reset connection on timeout"
# hotd0g 4097 identity diagnostics: a failed handshake must say what the
# VoiceShortcuts service sees (signature identity, LS record, Shortcuts app).
grep -q 'HDSignatureIdentityLine' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "hotd0g identity diagnostic line missing from Hotd0gShim.m"
grep -q 'hotd0g identity:' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "connect failure does not log the identity line"
grep -q 'HDLaunchServicesRecordStatus' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "LaunchServices record check missing from Hotd0gShim.m"
grep -q 'HDShortcutsAppStatus' "$SRC/exploit/hotd0g/Hotd0gShim.m" \
  || fail "Shortcuts app presence check missing from Hotd0gShim.m"
grep -q 'Hotd0g signature:' "$SRC/helpers/SandboxDiagnostics.swift" \
  || fail "diagnostics export missing the Hotd0g signature line"
grep -q 'signatureIdentitySummary' "$SRC/helpers/Hotd0gAccess.swift" \
  || fail "Hotd0gAccess.signatureIdentitySummary missing"

grep -q 'return -12;' "$SRC/exploit/worse_query.m" \
  || fail "worse_query -12 lock-busy code missing"
grep -q 'return -13;' "$SRC/exploit/worse_query.m" \
  || fail "worse_query -13 dedicated swap-recovery-failed code missing"
grep -q 'LOCK_EX | LOCK_NB' "$SRC/exploit/worse_query.m" \
  || fail "worse_query lock must be non-blocking"
if grep -q 'flock(lockfd, LOCK_EX)' "$SRC/exploit/worse_query.m"; then
  fail "blocking flock(LOCK_EX) without LOCK_NB returned"
fi
grep -q 'longLongValue' "$SRC/exploit/worse_query.m" \
  || fail "marker Device lost longLongValue width"
grep -q 'WQSymlinkTargetMatches' "$SRC/exploit/worse_query.m" \
  || fail "NFD-safe symlink target comparison missing"
grep -q 'WQGroupRootFromTokenPath\|WQResolvedGroupRoot' "$SRC/exploit/worse_query.m" \
  || fail "LiveContainer-aware group root helper missing"
if grep -q 'removeItemAtPath' "$SRC/exploit/worse_query.m"; then
  fail "destructive removeItemAtPath in worse_query.m"
fi

python3 - "$SRC" <<'PY' || fail "worse_query non-destructive / hotd0g connection invariants failed"
import re, sys
src = sys.argv[1]
wq = open(src + "/exploit/worse_query.m").read()
sh = open(src + "/exploit/hotd0g/Hotd0gShim.m").read()
sa = open(src + "/helpers/SandboxAccess.swift").read()

def body(s, start):
    i = s.index(start)
    m = re.search(r"^\}", s[i:], re.M)
    return s[i:i+m.end()]

def strip_comments(code):
    return "\n".join(line.split("//")[0] for line in code.splitlines())

begin_code = strip_comments(body(wq, "static BOOL WQCacheSwapBegin"))
recover_code = strip_comments(body(wq, "BOOL worse_query_recover(void)"))
grant_code = strip_comments(body(wq, "int64_t worse_query_grant_ex"))
assert "WQCacheSwapReset" not in begin_code, "Begin auto-resets access cache"
assert "worse_query_reset_access_cache" not in recover_code, "recover auto-resets access cache"
assert "recoveryFailed" in grant_code and "WQReleaseToken(handle)" in grant_code, "Recover failure must release handle and fail"
assert "hd_release_extension_handle(handle)" in sh, "shim does not release mismatched candidate handles"
assert "getVoiceShortcutsWithCompletion" not in body(sh, "NSDictionary *hd_connect(void)"), "control probe still called in hd_connect"
assert "hd_inode_sweep(1200000" not in sh, "grant path must not trigger 1.2M inode sweep"
assert "handle == -5, repairAccessCacheIfNeeded()" in sa, "60s -5 repair throttle wiring missing"
assert "for delay in [0.15, 0.3, 0.45] where handle == -12" in sa, "-12 lock-busy backoff missing"
assert "case .hotd0g:" in sa and "guard handle >= 0" in sa, "hotd0g withGrant must guard handle >= 0"
assert "_ = grant(path: directory)" not in sa, "withGrant still swallows grant result"
PY

echo "PASS: sandbox static guardrails"
