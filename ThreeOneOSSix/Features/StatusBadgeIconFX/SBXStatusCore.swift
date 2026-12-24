import Foundation

/// Status bar override configuration shared by classic struct and iOS 27 archive writers.
struct SBXStatusConfig: Codable, Equatable {
    var carrierOn: Bool = false
    var carrier: String = ""
    var secondaryCarrierOn: Bool = false
    var secondaryCarrier: String = ""
    var networkTypeOn: Bool = false
    var cellularType: Int = 10
    var timeOn: Bool = false
    var time: String = ""
    var batteryOn: Bool = false
    var battery: Int = 100
    var gsmOn: Bool = false
    var gsmBars: Int = 4
    var secondaryGsmOn: Bool = false
    var secondaryGsmBars: Int = 4
    var wifiOn: Bool = false
    var wifiBars: Int = 3
    var hideVPN: Bool = false
    var hideLocation: Bool = false
    var hideRotationLock: Bool = false
    var hideAlarm: Bool = false
    var hideRingerSilence: Bool = false
    var hideQuietMode: Bool = false
    var hideBluetooth: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        carrierOn = try c.decodeIfPresent(Bool.self, forKey: .carrierOn) ?? false
        carrier = try c.decodeIfPresent(String.self, forKey: .carrier) ?? ""
        secondaryCarrierOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryCarrierOn) ?? false
        secondaryCarrier = try c.decodeIfPresent(String.self, forKey: .secondaryCarrier) ?? ""
        networkTypeOn = try c.decodeIfPresent(Bool.self, forKey: .networkTypeOn) ?? false
        cellularType = try c.decodeIfPresent(Int.self, forKey: .cellularType) ?? 10
        timeOn = try c.decodeIfPresent(Bool.self, forKey: .timeOn) ?? false
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? ""
        batteryOn = try c.decodeIfPresent(Bool.self, forKey: .batteryOn) ?? false
        battery = try c.decodeIfPresent(Int.self, forKey: .battery) ?? 100
        gsmOn = try c.decodeIfPresent(Bool.self, forKey: .gsmOn) ?? false
        gsmBars = try c.decodeIfPresent(Int.self, forKey: .gsmBars) ?? 4
        secondaryGsmOn = try c.decodeIfPresent(Bool.self, forKey: .secondaryGsmOn) ?? false
        secondaryGsmBars = try c.decodeIfPresent(Int.self, forKey: .secondaryGsmBars) ?? 4
        wifiOn = try c.decodeIfPresent(Bool.self, forKey: .wifiOn) ?? false
        wifiBars = try c.decodeIfPresent(Int.self, forKey: .wifiBars) ?? 3
        hideVPN = try c.decodeIfPresent(Bool.self, forKey: .hideVPN) ?? false
        hideLocation = try c.decodeIfPresent(Bool.self, forKey: .hideLocation) ?? false
        hideRotationLock = try c.decodeIfPresent(Bool.self, forKey: .hideRotationLock) ?? false
        hideAlarm = try c.decodeIfPresent(Bool.self, forKey: .hideAlarm) ?? false
        hideRingerSilence = try c.decodeIfPresent(Bool.self, forKey: .hideRingerSilence) ?? false
        hideQuietMode = try c.decodeIfPresent(Bool.self, forKey: .hideQuietMode) ?? false
        hideBluetooth = try c.decodeIfPresent(Bool.self, forKey: .hideBluetooth) ?? false
    }

    var hasHiddenIcons: Bool {
        hideVPN || hideLocation || hideRotationLock || hideAlarm
            || hideRingerSilence || hideQuietMode || hideBluetooth
    }

    /// Whether an archive (iOS 27+) write has at least one enabled override.
    var hasAnyArchiveOverride: Bool {
        (carrierOn && !carrier.isEmpty) || (secondaryCarrierOn && !secondaryCarrier.isEmpty)
            || networkTypeOn || (timeOn && !time.isEmpty) || batteryOn || gsmOn
            || secondaryGsmOn || wifiOn || hasHiddenIcons
    }

    /// Classic struct supports carrier names, clock, battery, signal/Wi-Fi bars.
    var hasAnyClassicOverride: Bool {
        (carrierOn && !carrier.isEmpty) || (secondaryCarrierOn && !secondaryCarrier.isEmpty)
            || (timeOn && !time.isEmpty) || batteryOn || gsmOn || secondaryGsmOn || wifiOn
    }
}

struct SBXStatusPreset: Codable, Identifiable, Equatable {
    var name: String
    var config: SBXStatusConfig

    var id: String { name.lowercased() }
}

/// Pure status bar validation, cellularType mapping and 3944-byte C struct codec.
enum SBXStatusCore {
    // MARK: Classic `StatusBarOverrideData` layout (verified via C offsetof / bitfield probe)

    static let structByteCount = 3944
    static let rawValuesFileOffset = 64
    static let overrideLockOffset = 52

    /// Byte index + bit index inside the packed uint32 bitfield region starting at byte 46.
    static let bitOverrideTimeString = (byte: 46, bit: 0)
    static let bitOverrideGSMBars = (byte: 46, bit: 4)
    static let bitOverrideSecondaryGSMBars = (byte: 46, bit: 5)
    static let bitOverrideServiceString = (byte: 46, bit: 6)
    static let bitOverrideSecondaryServiceString = (byte: 46, bit: 7)
    static let bitOverrideWiFiBars = (byte: 47, bit: 6)
    static let bitOverrideBatteryCapacity = (byte: 48, bit: 2)
    static let bitOverrideSecondaryCellularConfigured = (byte: 56, bit: 4)

    /// Absolute byte offsets from start of the 3944-byte file (`values` at 64 + raw offset).
    static let offTimeString = 110
    static let sizeTimeString = 64
    static let offGSMBars = 504
    static let offSecondaryGSMBars = 508
    static let offServiceString = 512
    static let offSecondaryServiceString = 612
    static let offServiceCrossfadeString = 712
    static let offSecondaryServiceCrossfadeString = 812
    static let offWiFiBars = 2152
    static let offDataNetworkType = 2160
    static let offBatteryCapacity = 2168
    static let offValuesSecondaryCellularConfigured = 3224
    static let bitValuesSecondaryCellularConfigured = 1

    /// Verified against StatusBarTool.swift Picker tags (SystemStatus `STStatusBarDataNetworkEntry` type).
    static let cellularTypeOptions: [(label: String, value: Int)] = [
        ("5G", 10), ("5GA", 15), ("5G+", 11), ("5G UW", 12), ("5G UC", 13),
        ("5GE", 7), ("4G", 5), ("LTE", 6), ("LTE-A", 8), ("LTE+", 9),
        ("3G", 4), ("EDGE", 3), ("GPRS", 2), ("1x", 1), ("Satellite", 14), ("None", 0),
    ]

    static func cellularTypeLabel(for value: Int) -> String {
        cellularTypeOptions.first(where: { $0.value == value })?.label ?? "5G"
    }

    static let maxCarrierCharacters = 32

    /// Returns a localization key when invalid, or nil when valid.
    static func validationError(for config: SBXStatusConfig) -> String? {
        let carrierOK = !config.carrier.contains("\0") && config.carrier.count <= maxCarrierCharacters
        let secondaryOK = !config.secondaryCarrier.contains("\0") && config.secondaryCarrier.count <= maxCarrierCharacters
        let timeOK = !config.time.contains("\0") && config.time.count <= 64
            && config.time.lengthOfBytes(using: .utf8) < sizeTimeString
        guard carrierOK, secondaryOK else { return "sbx.error.carrierTooLong" }
        guard timeOK else { return "sbx.error.timeInvalid" }
        guard (0...15).contains(config.cellularType),
              (0...100).contains(config.battery),
              (0...4).contains(config.gsmBars),
              (0...4).contains(config.secondaryGsmBars),
              (0...3).contains(config.wifiBars) else { return "sbx.error.rangeInvalid" }
        return nil
    }

    static func normalized(_ config: SBXStatusConfig) -> SBXStatusConfig {
        var out = config
        out.carrier = cleanString(config.carrier, maxCharacters: maxCarrierCharacters, maxUTF8Bytes: 99)
        out.secondaryCarrier = cleanString(config.secondaryCarrier, maxCharacters: maxCarrierCharacters, maxUTF8Bytes: 99)
        out.time = cleanString(config.time, maxCharacters: 64, maxUTF8Bytes: sizeTimeString - 1)
        out.cellularType = min(15, max(0, config.cellularType))
        out.battery = min(100, max(0, config.battery))
        out.gsmBars = min(4, max(0, config.gsmBars))
        out.secondaryGsmBars = min(4, max(0, config.secondaryGsmBars))
        out.wifiBars = min(3, max(0, config.wifiBars))
        return out
    }

    private static func cleanString(_ value: String, maxCharacters: Int, maxUTF8Bytes: Int) -> String {
        let noNUL = value.replacingOccurrences(of: "\0", with: "")
        let prefix = String(noNUL.prefix(maxCharacters))
        if prefix.utf8.count <= maxUTF8Bytes { return prefix }
        var bytes = Array(prefix.utf8.prefix(maxUTF8Bytes))
        while !bytes.isEmpty {
            let candidate = String(decoding: bytes, as: UTF8.self)
            if candidate.utf8.count == bytes.count { return candidate }
            bytes.removeLast()
        }
        return ""
    }

    // MARK: 3944-byte struct serializer / parser

    static func serialize(_ rawConfig: SBXStatusConfig) -> Data {
        let config = normalized(rawConfig)
        var bytes = [UInt8](repeating: 0, count: structByteCount)

        func setBit(_ location: (byte: Int, bit: Int), _ on: Bool) {
            guard on else { return }
            bytes[location.byte] |= UInt8(1 << location.bit)
        }

        func writeCString(_ text: String, at offset: Int, capacity: Int) {
            let raw = Array(text.utf8)
            let count = min(raw.count, capacity - 1)
            for i in 0..<count { bytes[offset + i] = raw[i] }
            bytes[offset + count] = 0
        }

        func writeInt32(_ value: Int, at offset: Int) {
            let u = UInt32(truncatingIfNeeded: Int64(value))
            bytes[offset] = UInt8(u & 0xFF)
            bytes[offset + 1] = UInt8((u >> 8) & 0xFF)
            bytes[offset + 2] = UInt8((u >> 16) & 0xFF)
            bytes[offset + 3] = UInt8((u >> 24) & 0xFF)
        }

        if config.carrierOn {
            setBit(bitOverrideServiceString, true)
            writeCString(config.carrier, at: offServiceString, capacity: 100)
            writeCString(config.carrier, at: offServiceCrossfadeString, capacity: 100)
        }
        if config.secondaryCarrierOn {
            setBit(bitOverrideSecondaryServiceString, true)
            setBit(bitOverrideSecondaryCellularConfigured, true)
            bytes[offValuesSecondaryCellularConfigured] |= UInt8(1 << bitValuesSecondaryCellularConfigured)
            writeCString(config.secondaryCarrier, at: offSecondaryServiceString, capacity: 100)
            writeCString(config.secondaryCarrier, at: offSecondaryServiceCrossfadeString, capacity: 100)
        }
        if config.timeOn {
            setBit(bitOverrideTimeString, true)
            writeCString(config.time, at: offTimeString, capacity: sizeTimeString)
        }
        if config.batteryOn {
            setBit(bitOverrideBatteryCapacity, true)
            writeInt32(config.battery, at: offBatteryCapacity)
        }
        if config.gsmOn {
            setBit(bitOverrideGSMBars, true)
            writeInt32(config.gsmBars, at: offGSMBars)
        }
        if config.secondaryGsmOn {
            setBit(bitOverrideSecondaryGSMBars, true)
            setBit(bitOverrideSecondaryCellularConfigured, true)
            bytes[offValuesSecondaryCellularConfigured] |= UInt8(1 << bitValuesSecondaryCellularConfigured)
            writeInt32(config.secondaryGsmBars, at: offSecondaryGSMBars)
        }
        if config.wifiOn {
            setBit(bitOverrideWiFiBars, true)
            writeInt32(config.wifiBars, at: offWiFiBars)
        }

        return Data(bytes)
    }

    static func parse(_ data: Data) -> SBXStatusConfig? {
        guard data.count == structByteCount else { return nil }
        let bytes = [UInt8](data)

        func bitOn(_ location: (byte: Int, bit: Int)) -> Bool {
            (bytes[location.byte] & UInt8(1 << location.bit)) != 0
        }

        func readCString(at offset: Int, capacity: Int) -> String {
            var end = 0
            while end < capacity && bytes[offset + end] != 0 { end += 1 }
            var slice = Array(bytes[offset..<(offset + end)])
            while !slice.isEmpty {
                let decoded = String(decoding: slice, as: UTF8.self)
                if decoded.utf8.count == slice.count { return decoded }
                slice.removeLast()
            }
            return ""
        }

        func readInt32(at offset: Int) -> Int {
            let u = UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
            return Int(Int32(bitPattern: u))
        }

        var config = SBXStatusConfig()
        config.carrierOn = bitOn(bitOverrideServiceString)
        config.carrier = readCString(at: offServiceString, capacity: 100)
        config.secondaryCarrierOn = bitOn(bitOverrideSecondaryServiceString)
        config.secondaryCarrier = readCString(at: offSecondaryServiceString, capacity: 100)
        config.timeOn = bitOn(bitOverrideTimeString)
        config.time = readCString(at: offTimeString, capacity: sizeTimeString)
        config.batteryOn = bitOn(bitOverrideBatteryCapacity)
        config.battery = readInt32(at: offBatteryCapacity)
        config.gsmOn = bitOn(bitOverrideGSMBars)
        config.gsmBars = readInt32(at: offGSMBars)
        config.secondaryGsmOn = bitOn(bitOverrideSecondaryGSMBars)
        config.secondaryGsmBars = readInt32(at: offSecondaryGSMBars)
        config.wifiOn = bitOn(bitOverrideWiFiBars)
        config.wifiBars = readInt32(at: offWiFiBars)
        return normalized(config)
    }

    static var builtinPresets: [SBXStatusPreset] {
        var clean5G = SBXStatusConfig()
        clean5G.carrierOn = true
        clean5G.carrier = "3106"
        clean5G.networkTypeOn = true
        clean5G.cellularType = 10
        clean5G.gsmOn = true
        clean5G.gsmBars = 4

        var ultraWide = SBXStatusConfig()
        ultraWide.carrierOn = true
        ultraWide.carrier = "3106 5GA"
        ultraWide.networkTypeOn = true
        ultraWide.cellularType = 15
        ultraWide.wifiOn = true
        ultraWide.wifiBars = 3

        var stealth = SBXStatusConfig()
        stealth.hideVPN = true
        stealth.hideLocation = true
        stealth.hideBluetooth = true
        stealth.hideRingerSilence = true

        var fullBoost = SBXStatusConfig()
        fullBoost.batteryOn = true
        fullBoost.battery = 100
        fullBoost.gsmOn = true
        fullBoost.gsmBars = 4
        fullBoost.wifiOn = true
        fullBoost.wifiBars = 3
        fullBoost.networkTypeOn = true
        fullBoost.cellularType = 15

        return [
            SBXStatusPreset(name: "Clean 5G", config: clean5G),
            SBXStatusPreset(name: "5GA Turbo", config: ultraWide),
            SBXStatusPreset(name: "Minimal Icons", config: stealth),
            SBXStatusPreset(name: "Full Signal", config: fullBoost),
        ]
    }
}
