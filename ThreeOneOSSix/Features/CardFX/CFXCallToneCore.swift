// SPDX-License-Identifier: GPL-3.0-only
// Call recording disclosure tone pure rules (Foundation only).

import Foundation

struct CFXToneFileSpec: Equatable {
    let targetName: String
    let targetPath: String
    let resourceName: String
    let resourceExtension: String
    let silentByteCount: Int
    let optional: Bool
}

enum CFXCallToneCore {
    static let directoryPath = "/private/var/mobile/Library/CallServices/Greetings/default"
    static let bundleID: String? = nil
    /// UF_IMMUTABLE on Darwin is 0x00000002 (user immutable flag, chflags(2)).
    static let ufImmutableFlag: UInt32 = 0x00000002

    // Exact mapping verified against upstream ToneStore.swift and bundled SilentTones files:
    // - StartDisclosureWithTone.m4a <- AirBeepStartSilence.m4a (1455 bytes)
    // - StartDisclosure.caf         <- AirBeepStartSilence.caf (425 bytes)
    // - StopDisclosure.caf          <- AirBeepStopSilence.caf  (170021 bytes)
    // Note: upstream filename extension-to-size pairing has .caf=425B and .m4a=1455B.
    static let specs: [CFXToneFileSpec] = [
        CFXToneFileSpec(
            targetName: "StartDisclosureWithTone.m4a",
            targetPath: directoryPath + "/StartDisclosureWithTone.m4a",
            resourceName: "AirBeepStartSilence",
            resourceExtension: "m4a",
            silentByteCount: 1455,
            optional: false
        ),
        CFXToneFileSpec(
            targetName: "StartDisclosure.caf",
            targetPath: directoryPath + "/StartDisclosure.caf",
            resourceName: "AirBeepStartSilence",
            resourceExtension: "caf",
            silentByteCount: 425,
            optional: true
        ),
        CFXToneFileSpec(
            targetName: "StopDisclosure.caf",
            targetPath: directoryPath + "/StopDisclosure.caf",
            resourceName: "AirBeepStopSilence",
            resourceExtension: "caf",
            silentByteCount: 170_021,
            optional: true
        )
    ]

    static func spec(forTargetName name: String) -> CFXToneFileSpec? {
        specs.first { $0.targetName == name }
    }

    static func isWhitelistedTargetName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("..") else { return false }
        return spec(forTargetName: name) != nil
    }

    static func isValidTargetPath(_ path: String) -> Bool {
        specs.contains { $0.targetPath == path }
            && (path as NSString).deletingLastPathComponent == directoryPath
    }

    static func matchesExpectedSize(_ actual: Int, expected: Int) -> Bool {
        actual > 0 && actual == expected
    }

    static func isValidSilentData(_ data: Data, for spec: CFXToneFileSpec) -> Bool {
        matchesExpectedSize(data.count, expected: spec.silentByteCount)
    }

    static func hasImmutableFlag(_ flags: UInt32) -> Bool {
        (flags & ufImmutableFlag) != 0
    }

    static func flagsByClearingImmutable(_ flags: UInt32) -> UInt32 {
        flags & ~ufImmutableFlag
    }

    static func flagsBySettingImmutable(_ flags: UInt32) -> UInt32 {
        flags | ufImmutableFlag
    }

    /// Numeric POSIX S_IFMT = 0o170000, S_IFREG = 0o100000 (no Darwin dependency in Core).
    static func isRegularNonSymlinkMode(_ mode: UInt32) -> Bool {
        (mode & 0o170000) == 0o100000
    }
}
