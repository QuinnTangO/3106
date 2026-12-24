import Foundation

/// iOS 27 `StatusBarOverrides.archive` binary NSKeyedArchiver graph builder and pure preflight.
/// Graph, key names and class chains follow Facet's `StatusBarArchive.swift` (GPL-3.0).
enum SBXStatusArchiveCore {
    static let relativeFileName = "StatusBarOverrides.archive"
    static let archiveRecordClass = "_SBSystemStatusStatusBarOverridesArchiveRecord"

    static let requiredEntryClasses: [String: String] = [
        "cellularEntry": "STStatusBarDataCellularEntry",
        "secondaryCellularEntry": "STStatusBarDataCellularEntry",
        "timeEntry": "STStatusBarDataStringEntry",
        "shortTimeEntry": "STStatusBarDataStringEntry",
        "mainBatteryEntry": "STStatusBarDataBatteryEntry",
        "wifiEntry": "STStatusBarDataWifiEntry",
        "backNavigationEntry": "STStatusBarDataStringEntry",
        "vpnEntry": "STStatusBarDataEntry",
        "locationEntry": "STStatusBarDataLocationEntry",
        "rotationLockEntry": "STStatusBarDataEntry",
        "alarmEntry": "STStatusBarDataEntry",
        "ringerSilenceEntry": "STStatusBarDataBoolEntry",
        "quietModeEntry": "STStatusBarDataQuietModeEntry",
        "bluetoothEntry": "STStatusBarDataBluetoothEntry",
    ]

    /// SystemStatus classes expected by the archive entries, checked with NSClassFromString on device.
    static let systemStatusClassNames: [String] = [
        "STStatusBarData",
        "STStatusBarDataEntry",
        "STStatusBarDataCellularEntry",
        "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry",
        "STStatusBarDataWifiEntry",
        "STStatusBarDataBatteryEntry",
        "STStatusBarDataStringEntry",
        "STStatusBarDataBoolEntry",
        "STStatusBarDataBoolImageEntry",
        "STStatusBarDataImageEntry",
        "STStatusBarDataLocationEntry",
        "STStatusBarDataQuietModeEntry",
        "STStatusBarDataBluetoothEntry",
    ]

    private static let cellularChain = [
        "STStatusBarDataCellularEntry", "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry", "STStatusBarDataEntry", "NSObject",
    ]
    private static let wifiChain = [
        "STStatusBarDataWifiEntry", "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry", "STStatusBarDataEntry", "NSObject",
    ]
    private static let batteryChain = ["STStatusBarDataBatteryEntry", "STStatusBarDataEntry", "NSObject"]
    private static let stringChain = ["STStatusBarDataStringEntry", "STStatusBarDataEntry", "NSObject"]
    private static let entryChain = ["STStatusBarDataEntry", "NSObject"]
    private static let boolEntryChain = ["STStatusBarDataBoolEntry", "STStatusBarDataEntry", "NSObject"]
    private static let locationChain = ["STStatusBarDataLocationEntry", "STStatusBarDataEntry", "NSObject"]
    private static let quietModeChain = [
        "STStatusBarDataQuietModeEntry", "STStatusBarDataBoolImageEntry",
        "STStatusBarDataImageEntry", "STStatusBarDataEntry", "NSObject",
    ]
    private static let bluetoothChain = ["STStatusBarDataBluetoothEntry", "STStatusBarDataEntry", "NSObject"]

    static func data(from rawConfig: SBXStatusConfig) -> Data {
        let config = SBXStatusCore.normalized(rawConfig)
        var objects: [SBXPlistValue] = [.string("$null")]

        func add(_ value: SBXPlistValue) -> Int {
            objects.append(value)
            return objects.count - 1
        }

        func uid(_ index: Int) -> SBXPlistValue {
            .uid(SBXPlistUID(value: UInt32(index)))
        }

        var dataPairs: [(String, SBXPlistValue)] = []
        var rootPairs: [(String, SBXPlistValue)] = []
        let rootIndex = add(.dict([]))
        let dataIndex = add(.dict([]))
        rootPairs.append(("statusBarData", uid(dataIndex)))

        var classCache: [String: Int] = [:]
        func classUID(_ name: String, _ chain: [String]) -> SBXPlistValue {
            if let existing = classCache[name] { return uid(existing) }
            let idx = add(.dict([
                ("$classname", .string(name)),
                ("$classes", .array(chain.map { SBXPlistValue.string($0) })),
            ]))
            classCache[name] = idx
            return uid(idx)
        }

        func addCellular(_ carrier: String?, bars: Int?, type: Int) -> Int {
            let clampedBars = max(0, min(4, bars ?? 4))
            let clampedType = max(0, min(15, type))
            let textRef: SBXPlistValue
            if let carrier, !carrier.isEmpty {
                textRef = uid(add(.string(String(carrier.prefix(64)))))
            } else {
                textRef = uid(0)
            }
            return add(.dict([
                ("badgeString", uid(0)),
                ("callForwardingEnabled", .bool(false)),
                ("crossfadeString", textRef),
                ("displayRawValue", .int(0)),
                ("displayValue", .int(clampedBars)),
                ("enabled", .bool(true)),
                ("isBootstrapCellular", .bool(false)),
                ("lowDataModeActive", .bool(false)),
                ("numberSharingState", .int(0)),
                ("rawValue", .int(clampedBars)),
                ("showsSOSWhenDisabled", .bool(false)),
                ("sosAvailable", .bool(false)),
                ("status", .int(5)),
                ("string", textRef),
                ("suffixString", uid(0)),
                ("type", .int(clampedType)),
                ("wifiCallingEnabled", .bool(false)),
                ("$class", classUID("STStatusBarDataCellularEntry", cellularChain)),
            ]))
        }

        func addStringEntry(_ text: String) -> Int {
            let textIndex = add(.string(String(text.prefix(64))))
            return add(.dict([
                ("enabled", .bool(true)),
                ("stringValue", uid(textIndex)),
                ("$class", classUID("STStatusBarDataStringEntry", stringChain)),
            ]))
        }

        func addBattery(_ percent: Int) -> Int {
            add(.dict([
                ("capacity", .int(max(0, min(100, percent)))),
                ("detailString", uid(0)),
                ("enabled", .bool(true)),
                ("prominentlyShowsDetailString", .int(0)),
                ("saverModeActive", .int(0)),
                ("state", .int(0)),
                ("$class", classUID("STStatusBarDataBatteryEntry", batteryChain)),
            ]))
        }

        func addWifi(_ bars: Int) -> Int {
            let clamped = max(0, min(3, bars))
            return add(.dict([
                ("displayRawValue", .int(0)),
                ("displayValue", .int(clamped)),
                ("enabled", .bool(true)),
                ("lowDataModeActive", .bool(false)),
                ("rawValue", .int(clamped)),
                ("status", .int(5)),
                ("string", uid(0)),
                ("type", .int(0)),
                ("$class", classUID("STStatusBarDataWifiEntry", wifiChain)),
            ]))
        }

        func addDisabledEntry() -> Int {
            add(.dict([
                ("enabled", .bool(false)),
                ("$class", classUID("STStatusBarDataEntry", entryChain)),
            ]))
        }

        func addDisabledBoolEntry() -> Int {
            add(.dict([
                ("boolValue", .bool(false)),
                ("enabled", .bool(false)),
                ("$class", classUID("STStatusBarDataBoolEntry", boolEntryChain)),
            ]))
        }

        func addDisabledLocationEntry() -> Int {
            add(.dict([
                ("enabled", .bool(false)),
                ("type", .int(0)),
                ("$class", classUID("STStatusBarDataLocationEntry", locationChain)),
            ]))
        }

        func addDisabledQuietModeEntry() -> Int {
            add(.dict([
                ("boolValue", .bool(false)),
                ("enabled", .bool(false)),
                ("focusName", uid(0)),
                ("imageName", uid(0)),
                ("$class", classUID("STStatusBarDataQuietModeEntry", quietModeChain)),
            ]))
        }

        func addDisabledBluetoothEntry() -> Int {
            add(.dict([
                ("batteryEntry", uid(0)),
                ("enabled", .bool(false)),
                ("state", .int(0)),
                ("$class", classUID("STStatusBarDataBluetoothEntry", bluetoothChain)),
            ]))
        }

        let hasPrimaryCellular = (config.carrierOn && !config.carrier.isEmpty) || config.gsmOn || config.networkTypeOn
        if hasPrimaryCellular {
            let name = config.carrierOn ? config.carrier : nil
            let bars = config.gsmOn ? config.gsmBars : nil
            dataPairs.append(("cellularEntry", uid(addCellular(name, bars: bars, type: config.cellularType))))
        }
        if (config.secondaryCarrierOn && !config.secondaryCarrier.isEmpty) || config.secondaryGsmOn {
            let name = config.secondaryCarrierOn ? config.secondaryCarrier : nil
            let bars = config.secondaryGsmOn ? config.secondaryGsmBars : nil
            let secondaryType = hasPrimaryCellular ? 0 : config.cellularType
            dataPairs.append(("secondaryCellularEntry", uid(addCellular(name, bars: bars, type: secondaryType))))
        }
        if config.timeOn && !config.time.isEmpty {
            let entryIdx = addStringEntry(config.time)
            dataPairs.append(("timeEntry", uid(entryIdx)))
            dataPairs.append(("shortTimeEntry", uid(entryIdx)))
        }
        if config.batteryOn {
            dataPairs.append(("mainBatteryEntry", uid(addBattery(config.battery))))
        }
        if config.wifiOn {
            dataPairs.append(("wifiEntry", uid(addWifi(config.wifiBars))))
        }
        if config.hideVPN {
            dataPairs.append(("vpnEntry", uid(addDisabledEntry())))
        }
        if config.hideLocation {
            dataPairs.append(("locationEntry", uid(addDisabledLocationEntry())))
        }
        if config.hideRotationLock {
            dataPairs.append(("rotationLockEntry", uid(addDisabledEntry())))
        }
        if config.hideAlarm {
            dataPairs.append(("alarmEntry", uid(addDisabledEntry())))
        }
        if config.hideRingerSilence {
            dataPairs.append(("ringerSilenceEntry", uid(addDisabledBoolEntry())))
        }
        if config.hideQuietMode {
            dataPairs.append(("quietModeEntry", uid(addDisabledQuietModeEntry())))
        }
        if config.hideBluetooth {
            dataPairs.append(("bluetoothEntry", uid(addDisabledBluetoothEntry())))
        }

        dataPairs.append(("$class", classUID("STStatusBarData", ["STStatusBarData", "NSObject"])))
        objects[dataIndex] = .dict(dataPairs)

        let setClass = classUID("NSSet", ["NSSet", "NSObject"])
        rootPairs.append(("suppressedBackgroundActivityIdentifiers",
                          uid(add(.dict([("$class", setClass), ("NS.objects", .array([]))])))))
        rootPairs.append(("$class", classUID(archiveRecordClass, [archiveRecordClass, "NSObject"])))
        objects[rootIndex] = .dict(rootPairs)

        let archive = SBXPlistValue.dict([
            ("$archiver", .string("NSKeyedArchiver")),
            ("$version", .int(100_000)),
            ("$top", .dict([("root", uid(rootIndex))])),
            ("$objects", .array(objects)),
        ])
        return SBXBinaryPlistCore.encode(archive)
    }

    /// Pure byte-format preflight mirroring upstream's `validateForSystem` before live decode checks.
    static func validateArchiveBytes(_ data: Data) -> String? {
        guard data.count >= 64, data.starts(with: Data("bplist00".utf8)) else {
            return "not a binary plist"
        }
        var fmt: PropertyListSerialization.PropertyListFormat = .xml
        guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: &fmt),
              fmt == .binary,
              let top = raw as? [String: Any],
              (top["$archiver"] as? String) == "NSKeyedArchiver",
              top["$top"] is [String: Any],
              let objects = top["$objects"] as? [Any], !objects.isEmpty else {
            return "binary plist round-trip failed"
        }

        let dicts = objects.compactMap { $0 as? [String: Any] }
        let classNames = Set(dicts.compactMap { $0["$classname"] as? String })
        guard classNames.contains("STStatusBarData") else {
            return "missing STStatusBarData class descriptor"
        }
        guard classNames.contains(archiveRecordClass) else {
            return "missing archive record class descriptor"
        }

        for d in dicts where d.keys.contains(where: { requiredEntryClasses[$0] != nil }) {
            for k in d.keys where k != "$class" && requiredEntryClasses[k] == nil {
                return "unexpected STStatusBarData key: \(k)"
            }
        }
        return nil
    }
}
