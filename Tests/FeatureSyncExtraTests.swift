import Foundation
import Darwin

// MARK: - Spec 10 extra tests: pfx

func runExtraPFX() {
    // MARK: 1. Domain paths, CF identifiers and Darwin notifications
    expect(PFXPreferenceDomain.globalPreferences.plistPath == "/private/var/mobile/Library/Preferences/.GlobalPreferences.plist", "globalPreferences plist path")
    expect(PFXPreferenceDomain.globalPreferences.domainString == ".GlobalPreferences", "globalPreferences CF domain string")
    expect(PFXPreferenceDomain.globalPreferences.usesAnyApplicationFlushDomain, "globalPreferences flush uses kCFPreferencesAnyApplication")
    expect(PFXPreferenceDomain.camera.plistPath == "/private/var/mobile/Library/Preferences/com.apple.camera.plist", "camera plist path")
    expect(PFXPreferenceDomain.camera.domainString == "com.apple.camera", "camera domain string")
    expect(PFXPreferenceDomain.sharingd.plistPath == "/private/var/mobile/Library/Preferences/com.apple.sharingd.plist", "sharingd plist path")
    expect(PFXPreferenceDomain.nanoRegistry.plistPath == "/private/var/mobile/Library/Preferences/com.apple.NanoRegistry.plist", "NanoRegistry plist path")
    expect(PFXPreferenceDomain.sharingd.darwinNotifications == ["com.apple.Sharing.prefsChanged"], "AirDrop Darwin notification exact name")
    expect(PFXPreferenceDomain.globalPreferences.darwinNotifications.isEmpty, "globalPreferences has no unsafe notify_post")

    // MARK: 2. applyingChanges merge / nil removal / type fidelity
    let original: [String: Any] = ["keep": "untouched", "removeMe": 9, "oldBool": false]
    var patch: [String: Any?] = [:]
    patch.updateValue(true, forKey: "addedBool")
    patch.updateValue(false, forKey: "addedFalse")
    patch.updateValue(Double(0.25), forKey: "ratio")
    patch.updateValue(Int(37), forKey: "integer")
    patch.updateValue("Everyone", forKey: "mode")
    patch.updateValue(["1": "HH:mm:ss", "2": "HH:mm:ss"], forKey: "timeDict")
    patch.updateValue(nil, forKey: "removeMe")
    patch.updateValue(nil, forKey: "oldBool")
    // Dictionary literal + subscript-optional edge forms must also remove cleanly.
    patch["literalNil"] = true
    let literalNilDict: [String: Any?] = ["keyFromLiteral": nil]
    patch.updateValue(literalNilDict["keyFromLiteral"].flatMap { $0 }, forKey: "removeMe")

    let merged = PFXPreferenceCore.applyingChanges(original, changes: patch)
    expect(merged["keep"] as? String == "untouched", "merge preserves unrelated key")
    expect(merged["removeMe"] == nil, "merge removes key with nil change")
    expect(merged["oldBool"] == nil, "merge removes previously false Bool key")
    expect(merged["addedBool"] as? Bool == true, "merge writes Bool true")
    expect(merged["addedFalse"] as? Bool == false, "merge writes Bool false (not string/int)")
    if let ratioNum = merged["ratio"] as? NSNumber {
        expect(abs(ratioNum.doubleValue - 0.25) < 0.000001, "merge preserves Double ratio")
    } else {
        expect(false, "merge ratio is NSNumber")
    }
    expect(merged["integer"] as? Int == 37, "merge preserves Int 37")
    expect(merged["mode"] as? String == "Everyone", "merge preserves String")
    expect(PFXPreferenceCore.valuesEqual(merged["timeDict"], ["1": "HH:mm:ss", "2": "HH:mm:ss"]), "merge preserves String dictionary")
    let mergedAgain = PFXPreferenceCore.applyingChanges(merged, changes: patch)
    expect(PFXPreferenceCore.isValidPlistDictionary(mergedAgain), "merged result is valid binary plist dictionary")

    // Also test explicit dictionary-literal nil (Any? inferred) directly.
    let litPatch: [String: Any?] = ["litRemove": nil, "litWrite": true]
    let litResult = PFXPreferenceCore.applyingChanges(["litRemove": 5, "other": 1], changes: litPatch)
    expect(litResult["litRemove"] == nil, "literal nil removes existing key")
    expect(litResult["litWrite"] as? Bool == true && litResult["other"] as? Int == 1, "literal patch keeps other keys")

    // MARK: 3. valuesEqual bridging pitfalls
    expect(PFXPreferenceCore.valuesEqual(NSNumber(value: 0), false), "NSNumber(0) equals Bool false")
    expect(PFXPreferenceCore.valuesEqual(NSNumber(value: 1), true), "NSNumber(1) equals Bool true")
    expectFalse(PFXPreferenceCore.valuesEqual(NSNumber(value: 0), true), "NSNumber(0) does not equal Bool true")
    expectFalse(PFXPreferenceCore.valuesEqual(true, false), "Bool true does not equal Bool false")
    expect(PFXPreferenceCore.valuesEqual(Double(0.1), 0.100000001), "Double comparison tolerance")
    expectFalse(PFXPreferenceCore.valuesEqual(Double(0.1), 0.2), "Double 0.1 != 0.2")
    expect(PFXPreferenceCore.valuesEqual(Int(37), NSNumber(value: 37)), "Int 37 equals NSNumber 37")
    expectFalse(PFXPreferenceCore.valuesEqual(Int(37), NSNumber(value: 38)), "Int 37 != NSNumber 38")
    expect(PFXPreferenceCore.valuesEqual("Everyone", "Everyone"), "String equality")
    expectFalse(PFXPreferenceCore.valuesEqual(nil, true), "nil lhs never equals non-nil rhs")
    let dictA: [String: Any] = ["1": "HH:mm:ss", "2": "HH:mm:ss"]
    let dictB: NSDictionary = ["2": "HH:mm:ss", "1": "HH:mm:ss"]
    expect(PFXPreferenceCore.valuesEqual(dictB, dictA), "NSDictionary key order does not affect isEqual")
    expectFalse(PFXPreferenceCore.valuesEqual(dictA, ["1": "HH:mm:ss"]), "dictionary missing key is not equal")

    // MARK: 4. Spec activeValue / companionKeys / toggle-off semantics
    guard let hdrSpec = PFXLiquidGlassCore.specs.first(where: { $0.key == "SolariumAllowHDR" }) else {
        expect(false, "SolariumAllowHDR spec exists")
        return
    }
    expect(hdrSpec.activeValue as? Bool == false, "SolariumAllowHDR activeValue is false")
    expect(hdrSpec.isActive(in: ["SolariumAllowHDR": false]), "HDR opt-out active when value is false")
    expect(hdrSpec.isActive(in: ["SolariumAllowHDR": NSNumber(value: 0)]), "HDR opt-out active when NSNumber(0)")
    expectFalse(hdrSpec.isActive(in: ["SolariumAllowHDR": true]), "HDR opt-out inactive when true")
    expectFalse(hdrSpec.isActive(in: [:]), "HDR opt-out inactive when key missing")
    let hdrOnPatch = hdrSpec.changes(isOn: true, baseline: ["SolariumAllowHDR": true])
    expect(PFXPreferenceCore.valuesEqual(PFXPreferenceCore.unwrappedOptional(hdrOnPatch["SolariumAllowHDR"].flatMap { $0 }), false), "turning HDR opt-out ON writes false")
    let hdrOffPatch = hdrSpec.changes(isOn: false, baseline: ["SolariumAllowHDR": true])
    let hdrAfterOff = PFXPreferenceCore.applyingChanges(["SolariumAllowHDR": false], changes: hdrOffPatch)
    expect(hdrAfterOff["SolariumAllowHDR"] == nil && !hdrSpec.isActive(in: hdrAfterOff), "turning HDR opt-out OFF removes false override so it is no longer active")
    let hdrOffClean = PFXPreferenceCore.applyingChanges(["SolariumAllowHDR": false], changes: hdrSpec.changes(isOn: false, baseline: [:]))
    expect(hdrOffClean["SolariumAllowHDR"] == nil, "turning HDR opt-out OFF with absent baseline removes key")

    guard let everySpec = PFXLiquidGlassCore.specs.first(where: { $0.key == "SBDisableSpecularEverywhere" }) else {
        expect(false, "SBDisableSpecularEverywhere spec exists")
        return
    }
    expect(everySpec.allOwnedKeys().count == 2, "spec ownedKeys includes main + companion")
    let everyOn = everySpec.changes(isOn: true, baseline: [:])
    let everyApplied = PFXPreferenceCore.applyingChanges([:], changes: everyOn)
    expect((everyApplied["SBDisableSpecularEverywhereUsingLSSAssertion"] as? Bool) == true, "companion key written together on enable")
    let everyOff = PFXPreferenceCore.applyingChanges(everyApplied, changes: everySpec.changes(isOn: false, baseline: [:]))
    expect(everyOff["SBDisableSpecularEverywhere"] == nil && everyOff["SBDisableSpecularEverywhereUsingLSSAssertion"] == nil, "companion key removed together on disable")

    // Fallback spec companions
    guard let fallbackSpec = PFXLiquidGlassCore.specs.first(where: { $0.key == "UISolariumForceFallback" }) else {
        expect(false, "fallback spec exists")
        return
    }
    expect(fallbackSpec.companionKeys["SolariumForceFallback"] as? Bool == true, "UISolariumForceFallback companion key is SolariumForceFallback")

    // MARK: 5. restoringOwnedKeys never touches non-owned keys
    let currentMixed: [String: Any] = [
        "presentOwned": "modified",
        "absentOwned": true,
        "otherPageOwned": "do not touch",
        "systemKey": 42
    ]
    var snapVals: [String: Any?] = [:]
    snapVals.updateValue("original", forKey: "presentOwned")
    snapVals.updateValue(nil, forKey: "absentOwned")
    let restoredMixed = PFXPreferenceCore.restoringOwnedKeys(
        current: currentMixed,
        snapshotValues: snapVals,
        presentInSnapshot: ["presentOwned"]
    )
    expect(restoredMixed["presentOwned"] as? String == "original", "restore puts back original value for present key")
    expect(restoredMixed["absentOwned"] == nil, "restore deletes key absent at snapshot time")
    expect(restoredMixed["otherPageOwned"] as? String == "do not touch", "restore never touches non-owned keys")
    expect(restoredMixed["systemKey"] as? Int == 42, "restore preserves unrelated system keys")

    // MARK: 6. Snapshot merge across multiple applies + JSON encode/decode round-trip
    let baseDisk: [String: Any] = [
        "FlagKey": true,
        "DoubleKey": Double(0.12),
        "DictKey": ["1": "HH:mm", "2": "HH:mm"]
    ]
    let firstSnap = PFXPreferenceCore.makeSnapshot(
        domain: .globalPreferences,
        ownedKeys: ["FlagKey", "AbsentAtStart"],
        current: baseDisk,
        id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
        date: Date(timeIntervalSince1970: 1_700_000_000)
    )
    // Second apply happens after disk was modified; must keep first baseline.
    let modifiedDisk: [String: Any] = ["FlagKey": false, "DoubleKey": Double(0.12), "NewOwned": "second"]
    let mergedSnap = PFXPreferenceCore.makeSnapshot(
        domain: .globalPreferences,
        ownedKeys: ["FlagKey", "NewOwned"],
        current: modifiedDisk,
        existing: firstSnap
    )
    expect(mergedSnap.snapshotID == firstSnap.snapshotID, "extended snapshot preserves initial snapshotID")
    expect(mergedSnap.ownedKeys.count == 3, "extended snapshot unions owned keys")
    expect(mergedSnap.presentInSnapshot.contains("FlagKey") && mergedSnap.presentInSnapshot.contains("NewOwned"), "present set tracks NewOwned only")
    expect(!mergedSnap.presentInSnapshot.contains("AbsentAtStart"), "absent key not in present set")

    do {
        let encoded = try PFXPreferenceCore.encodeSnapshot(firstSnap)
        let decoded = try PFXPreferenceCore.decodeSnapshot(from: encoded)
        expect(decoded.ownedKeys == firstSnap.ownedKeys, "snapshot JSON round-trip ownedKeys")
        expect(decoded.presentInSnapshot == firstSnap.presentInSnapshot, "snapshot JSON round-trip present set")
        expect(PFXPreferenceCore.valuesEqual(decoded.snapshotValues["FlagKey"].flatMap { $0 }, true), "snapshot JSON round-trip Bool true stays Bool")
        if let decodedFlag = decoded.snapshotValues["FlagKey"].flatMap({ $0 }) as? NSNumber {
            expect(CFGetTypeID(decodedFlag) == CFBooleanGetTypeID(), "decoded FlagKey NSNumber is CFBoolean")
        } else {
            expect(false, "decoded FlagKey cast to NSNumber")
        }
    } catch {
        expect(false, "snapshot JSON encode/decode throws: \(error)")
    }

    // Lossless type round-trip for Bool false / Int / Double / String / Dict
    var typeVals: [String: Any?] = [:]
    typeVals.updateValue(false, forKey: "bFalse")
    typeVals.updateValue(Int(37), forKey: "i37")
    typeVals.updateValue(Double(0.05), forKey: "d05")
    typeVals.updateValue("", forKey: "emptyS")
    typeVals.updateValue(["1": "HH:mm:ss"], forKey: "dictV")
    typeVals.updateValue(nil, forKey: "absentK")
    let typeSnap = PFXPreferenceSnapshot(
        domain: .nanoRegistry,
        snapshotID: UUID(),
        createdAt: Date(),
        snapshotValues: typeVals,
        presentInSnapshot: ["bFalse", "i37", "d05", "emptyS", "dictV"]
    )
    do {
        let data = try PFXPreferenceCore.encodeSnapshot(typeSnap)
        let back = try PFXPreferenceCore.decodeSnapshot(from: data)
        expect(back.domain == .nanoRegistry && back.presentInSnapshot.count == 5, "typed snapshot metadata round-trip")
        let restoredFromSnap = back.restoring(current: ["bFalse": true, "i37": 99, "d05": 1.0, "emptyS": "x", "dictV": ["1": "bad"], "absentK": "junk", "free": "keep"])
        expect(restoredFromSnap["bFalse"] as? Bool == false && CFGetTypeID(restoredFromSnap["bFalse"] as! NSNumber) == CFBooleanGetTypeID(), "restored bFalse is CFBoolean false")
        expect(restoredFromSnap["i37"] as? Int == 37 && !PFXSettingsTransferCore.isBoolean(restoredFromSnap["i37"]!), "restored i37 is Int not Bool")
        if let d = restoredFromSnap["d05"] as? Double { expect(abs(d - 0.05) < 0.000001, "restored d05 Double") } else { expect(false, "restored d05 cast") }
        expect(restoredFromSnap["emptyS"] as? String == "", "restored empty string")
        expect(PFXPreferenceCore.valuesEqual(restoredFromSnap["dictV"], ["1": "HH:mm:ss"]), "restored dict value")
        expect(restoredFromSnap["absentK"] == nil && restoredFromSnap["free"] as? String == "keep", "restored absent removed and free kept")
    } catch {
        expect(false, "typed snapshot round-trip error: \(error)")
    }

    // Invalid snapshot format throws
    do {
        _ = try PFXPreferenceCore.decodeSnapshot(from: Data("{\"format\":\"wrong\"}".utf8))
        expect(false, "invalid snapshot format must throw")
    } catch {
        expect(true, "invalid snapshot format throws")
    }

    // hasEffectiveChanges helper
    expect(PFXPreferenceCore.hasEffectiveChanges(["x": true], relativeTo: ["x": false]), "effective change detected")
    expectFalse(PFXPreferenceCore.hasEffectiveChanges(["x": true], relativeTo: ["x": true]), "no effective change when equal")
    expect(PFXPreferenceCore.hasEffectiveChanges(["x": nil], relativeTo: ["x": 1]), "nil removal is effective change")

    // MARK: 7. LiquidGlass catalog checks
    let lg = PFXLiquidGlassCore.specs
    expect(lg.count == 19, "LiquidGlass has exactly 19 specs")
    expect(PFXLiquidGlassCore.mainKeys.count == 19, "LiquidGlass 19 main keys unique")
    expect(PFXLiquidGlassCore.allOwnedKeys.count == 21, "LiquidGlass owned keys = 19 main + 2 companions")
    expect(lg[3].key == "SBDisableSpecularEverywhere", "LG item 4 key")
    expect(lg[8].key == "UISolariumForceFallback", "LG item 9 key")
    expect(lg[13].key == "UISolariumFloatingContentViewSpecularHighlightOpacity", "LG item 14 key")
    expect(lg[14].key == "UISolariumFloatingContentViewUnfocusedBorderOpacity", "LG item 15 key")
    expect(lg[15].key == "SolariumDisableOuterRefraction" && lg[15].activeValue as? Bool == true, "LG item 16 outer refraction")
    expect(lg[16].key == "SolariumAllowHDR" && lg[16].activeValue as? Bool == false, "LG item 17 HDR allow=false")
    expect(lg[17].key == "SBDisallowGlassTime" && lg[17].activeValue as? Bool == true, "LG item 18 glass time")
    expect(lg[18].key == "SBDisallowGlassButtons" && lg[18].activeValue as? Bool == true, "LG item 19 glass buttons")
    // No companion key collides with a different spec's main or companion key
    var seenOwned = Set<String>()
    var noCompanionConflict = true
    for spec in lg {
        for owned in spec.allOwnedKeys() {
            if seenOwned.contains(owned) { noCompanionConflict = false }
            seenOwned.insert(owned)
        }
    }
    expect(noCompanionConflict, "LG owned keys do not overlap across specs")

    // Custom double toggle logic
    let specSpec = lg[13]
    expect(PFXLiquidGlassCore.toggleState(spec: specSpec, in: [:]) == false, "custom opacity off when absent")
    expect(PFXLiquidGlassCore.toggleState(spec: specSpec, in: [specSpec.key: 0.3]) == true, "custom opacity on when present")
    let specPending = PFXPreferenceCore.buildPendingChanges(
        specs: lg,
        toggleDraft: [specSpec.key: true],
        doubleDraft: [specSpec.key: 0.333],
        baseline: [:]
    )
    if let num = PFXPreferenceCore.unwrappedOptional(specPending[specSpec.key].flatMap { $0 }) as? NSNumber {
        expect(abs(num.doubleValue - 0.33) < 0.000001, "custom opacity rounded to 2 decimals")
    } else {
        expect(false, "custom opacity writes NSNumber")
    }

    // MARK: 8. SystemTweaks catalog + inter-page isolation simulation
    let sys = PFXSystemTweaksCore.specs
    expect(sys.count == 11, "SystemTweaks has exactly 11 specs")
    expect(PFXSystemTweaksCore.mainKeys.count == 11, "SystemTweaks 11 unique main keys")
    expect(PFXSystemTweaksCore.allOwnedKeys.count == 11, "SystemTweaks ownedKeys = 11")
    expect(PFXLiquidGlassCore.allOwnedKeys.intersection(PFXSystemTweaksCore.allOwnedKeys).isEmpty, "LG and System ownedKeys strictly disjoint")
    expect(PFXSystemTweaksCore.timeFormatKey == "AppleICUTimeFormatStrings", "time format key exact")
    expect(PFXPreferenceCore.valuesEqual(PFXSystemTweaksCore.timeFormatValue, ["1": "HH:mm:ss", "2": "HH:mm:ss"]), "AppleICUTimeFormatStrings exact dict")
    expect(sys.contains { spec in spec.key == "MetalForceHudEnabled" && (spec.activeValue as? Bool == true) }, "MetalForceHudEnabled present")
    expect(sys.contains { spec in spec.key == "AccessoryDeveloperEnabled" && (spec.activeValue as? Bool == true) }, "AccessoryDeveloperEnabled present")
    expect(sys.contains { spec in spec.key == "UIStatusBarShowBuildVersion" && (spec.activeValue as? Bool == true) }, "UIStatusBarShowBuildVersion present")
    expect(sys.contains { spec in spec.key == "SBDisableClockIconSecondsHand" && (spec.activeValue as? Bool == true) }, "SBDisableClockIconSecondsHand present")
    expect(sys.contains { spec in spec.key == "SBDisableIconFlyInAnimation" && (spec.activeValue as? Bool == true) }, "SBDisableIconFlyInAnimation present")
    expect(sys.contains { spec in spec.key == "SBDisableParallax" && (spec.activeValue as? Bool == true) }, "SBDisableParallax present")
    expect(sys.contains { spec in spec.key == "SBNeverBreadcrumb" && (spec.activeValue as? Bool == true) }, "SBNeverBreadcrumb present")
    expect(sys.contains { spec in spec.key == "SBHideLowPowerAlerts" && (spec.activeValue as? Bool == true) }, "SBHideLowPowerAlerts present")
    expect(sys.contains { spec in spec.key == "SBDontLockAfterCrash" && (spec.activeValue as? Bool == true) }, "SBDontLockAfterCrash present")
    expect(sys.contains { spec in spec.key == "SBShowRSSI" && (spec.activeValue as? Bool == true) }, "SBShowRSSI present")

    // Simulate LG apply -> System apply -> LG disable, verifying no cross-page clobbering.
    let sharedStart: [String: Any] = ["AppleLanguages": ["zh-Hans"], "Unrelated": 7]
    let lgTurnOnPatch = PFXPreferenceCore.buildPendingChanges(
        specs: lg,
        toggleDraft: Dictionary(uniqueKeysWithValues: lg.map { ($0.key, true) }),
        baseline: sharedStart
    )
    let diskAfterLG = PFXPreferenceCore.applyingChanges(sharedStart, changes: lgTurnOnPatch)
    let sysTurnOnPatch = PFXPreferenceCore.buildPendingChanges(
        specs: sys,
        toggleDraft: Dictionary(uniqueKeysWithValues: sys.map { ($0.key, true) }),
        baseline: diskAfterLG
    )
    let diskAfterSys = PFXPreferenceCore.applyingChanges(diskAfterLG, changes: sysTurnOnPatch)
    expect(lg.filter { $0.key != "SolariumAllowHDR" }.allSatisfy { spec in spec.isActive(in: diskAfterSys) }, "all LG true flags still active after System apply")
    expect(hdrSpec.isActive(in: diskAfterSys), "SolariumAllowHDR active after both applies")
    expect(sys.allSatisfy { spec in spec.isActive(in: diskAfterSys) }, "all System keys active after both applies")
    expect(PFXPreferenceCore.valuesEqual(diskAfterSys["AppleLanguages"], ["zh-Hans"]), "unrelated AppleLanguages preserved after both applies")

    // Now turn OFF all LG toggles while keeping System on
    let lgTurnOffPatch = PFXPreferenceCore.buildPendingChanges(
        specs: lg,
        toggleDraft: Dictionary(uniqueKeysWithValues: lg.map { ($0.key, false) }),
        baseline: diskAfterSys
    )
    let diskAfterLGOff = PFXPreferenceCore.applyingChanges(diskAfterSys, changes: lgTurnOffPatch)
    expect(sys.allSatisfy { spec in spec.isActive(in: diskAfterLGOff) }, "System keys untouched when LG toggles turned off")
    expect(PFXLiquidGlassCore.allOwnedKeys.allSatisfy { key in diskAfterLGOff[key] == nil }, "LG keys removed on toggle-off when absent at baseline")

    // Restore snapshot for System page only
    let sysBaselineSnap = PFXPreferenceCore.makeSnapshot(domain: .globalPreferences, ownedKeys: PFXSystemTweaksCore.allOwnedKeys, current: sharedStart)
    let sysRestored = sysBaselineSnap.restoring(current: diskAfterSys)
    expect(sysRestored["AppleLanguages"] as? [String] == ["zh-Hans"], "System snapshot restore keeps unrelated keys")
    expect(sysRestored["MetalForceHudEnabled"] == nil, "System snapshot restore removes originally absent system keys")
    expect(sysRestored["SBDisableDockSpecular"] as? Bool == true, "System snapshot restore never touches LG keys")

    // Also verify opposite apply order (System first, LG second)
    let diskSysFirst = PFXPreferenceCore.applyingChanges(sharedStart, changes: sysTurnOnPatch)
    let diskSysThenLG = PFXPreferenceCore.applyingChanges(diskSysFirst, changes: lgTurnOnPatch)
    expect(sys.allSatisfy { spec in spec.isActive(in: diskSysThenLG) }, "System apply survives subsequent LG apply")

    // MARK: 9. Camera catalog & availability predicates
    let cam = PFXCameraSwitchesCore.specs
    expect(cam.count == 21, "Camera catalog has 21 Bool switches")
    expect(PFXCameraSwitchesCore.mainKeys.count == 21, "Camera main keys unique")
    expect(cam.allSatisfy { spec in spec.activeValue is Bool }, "All camera specs default Bool activeValue")
    expect(cam.contains { spec in spec.key == "CAMUserPreferenceEnableHistogram" && spec.companionKeys["CAMFeatureDevelopmentEnableHistogram"] as? Bool == true }, "Histogram + companion exact")
    expect(cam.contains { spec in spec.key == "CAMUserPreferenceEnableZoomPIP" }, "Telephoto PIP key exact")
    expect(cam.contains { spec in spec.key == "CAMUserPreferenceEnableCaptureIndicators" && spec.companionKeys["CAMFeatureDevelopmentCaptureIndicatorsSupported"] as? Bool == true }, "Capture indicators + companion exact")
    expect(cam.contains { spec in spec.key == "CAMFeatureDevelopmentFrontRearSimultaneousVideo" && spec.companionKeys.count == 2 }, "Dual video key + 2 companions")
    expect(PFXCameraSwitchesCore.isSwitchAvailable(minOSMajor: nil, maxIPhoneMajor: 12, osMajor: 18, iPhoneMajor: 12), "camera night mode shown on iPhone12 hardware")
    expectFalse(PFXCameraSwitchesCore.isSwitchAvailable(minOSMajor: nil, maxIPhoneMajor: 12, osMajor: 18, iPhoneMajor: 13), "camera night mode hidden on newer iPhone hardware")
    expect(PFXCameraSwitchesCore.isSwitchAvailable(minOSMajor: nil, maxIPhoneMajor: 12, osMajor: 18, iPhoneMajor: nil), "nil iPhoneMajor follows Facet permissive rule")
    expectFalse(PFXCameraSwitchesCore.isSwitchAvailable(minOSMajor: 26, maxIPhoneMajor: 17, osMajor: 25, iPhoneMajor: 17), "smart framing hidden below iOS 26")
    expect(PFXCameraSwitchesCore.isSwitchAvailable(minOSMajor: 26, maxIPhoneMajor: 17, osMajor: 26, iPhoneMajor: 17), "smart framing shown on iOS 26 iPhone17")
    expectFalse(PFXCameraSwitchesCore.isSwitchAvailable(minOSMajor: 26, maxIPhoneMajor: 17, osMajor: 26, iPhoneMajor: 18), "smart framing hidden on iPhone18 hardware")
    expect(PFXPreferenceCore.iPhoneMajor(fromMachineString: "iPhone18,2") == 18, "parse iPhone18,2 -> 18")
    expect(PFXPreferenceCore.iPhoneMajor(fromMachineString: "iPhone15,3") == 15, "parse iPhone15,3 -> 15")
    expect(PFXPreferenceCore.iPhoneMajor(fromMachineString: "iPad13,1") == nil, "parse iPad returns nil")
    expect(PFXCameraSwitchesCore.availableSpecs(osMajor: 25, iPhoneMajor: 11).count < cam.count, "availableSpecs filters OS/hardware-gated keys")

    // Camera pending patch restores baseline on off and never touches non-camera keys
    let camPatch = PFXCameraSwitchesCore.pendingChanges(toggleDraft: ["CAMUserPreferenceEnableHistogram": true], baseline: ["OtherCameraSetting": "keep"])
    let camApplied = PFXPreferenceCore.applyingChanges(["OtherCameraSetting": "keep"], changes: camPatch)
    expect(camApplied["CAMUserPreferenceEnableHistogram"] as? Bool == true && camApplied["CAMFeatureDevelopmentEnableHistogram"] as? Bool == true, "camera histogram patch applies both keys")
    expect(camApplied["OtherCameraSetting"] as? String == "keep", "camera patch keeps non-owned keys")

    // MARK: 10. AirDrop & Watch exact values and types
    expect(PFXRadioCore.airDropOverrideKey == "OverrideTimeLimitEveryoneMode", "AirDrop override key exact")
    expect(PFXRadioCore.airDropDiscoverableKey == "DiscoverableMode", "AirDrop discoverable key exact")
    expect(PFXRadioCore.airDropEveryoneMode == "Everyone", "AirDrop Everyone string exact")
    let adOn = PFXRadioCore.airDropChanges(unlimitedEveryone: true, setEveryoneNow: true, baseline: [:])
    let adDict = PFXPreferenceCore.applyingChanges([:], changes: adOn)
    expect(PFXRadioCore.isAirDropPermanentEveryone(in: adDict), "AirDrop unlimited active after ON apply")
    expect(adDict["DiscoverableMode"] as? String == "Everyone", "AirDrop DiscoverableMode is String Everyone")
    let adOff = PFXRadioCore.airDropChanges(unlimitedEveryone: false, setEveryoneNow: false, baseline: [:])
    let adOffDict = PFXPreferenceCore.applyingChanges(adDict, changes: adOff)
    expect(!PFXRadioCore.isAirDropPermanentEveryone(in: adOffDict) && adOffDict["OverrideTimeLimitEveryoneMode"] == nil, "AirDrop OFF removes override key")

    let wKeys = PFXRadioCore.watchOwnedKeys
    let expectedWKeys: Set<String> = [
        "maxPairingCompatibilityVersion",
        "minPairingCompatibilityVersion",
        "minPairingCompatibilityVersionWithChipID",
        "minQuickSwitchCompatibilityVersion",
        "IOS_PAIRING_EOL_MIN_PAIRING_COMPATIBILITY_VERSION_CHIPIDS"
    ]
    expect(wKeys == expectedWKeys && wKeys.count == 5, "Watch exact 5 key names")
    let wUnlock = PFXRadioCore.watchUnlockChanges(targetMaxVersion: 37, allowLegacyWatches: true)
    let wDict = PFXPreferenceCore.applyingChanges([:], changes: wUnlock)
    if let maxNum = wDict["maxPairingCompatibilityVersion"] as? NSNumber {
        expect(maxNum.intValue == 37, "Watch max version Int 37")
        expect(CFGetTypeID(maxNum) != CFBooleanGetTypeID(), "Watch max version is Int not Bool")
    } else {
        expect(false, "Watch max version NSNumber present")
    }
    if let minChip = wDict["minPairingCompatibilityVersionWithChipID"] as? NSNumber {
        expect(minChip.intValue == 1 && CFGetTypeID(minChip) != CFBooleanGetTypeID(), "Watch chip min version Int 1")
    } else {
        expect(false, "Watch chip min version Int")
    }
    expect(wDict["IOS_PAIRING_EOL_MIN_PAIRING_COMPATIBILITY_VERSION_CHIPIDS"] as? String == "", "Watch EOL chip IDs is String empty")
    let wPartial = PFXRadioCore.watchUnlockChanges(targetMaxVersion: 200, allowLegacyWatches: false)
    expect(PFXPreferenceCore.unwrappedOptional(wPartial["maxPairingCompatibilityVersion"].flatMap { $0 }) as? Int == 99, "Watch max version clamped to 99")
    let wPartialApplied = PFXPreferenceCore.applyingChanges(wDict, changes: wPartial)
    expect(wPartialApplied["minPairingCompatibilityVersion"] == nil && wPartialApplied["maxPairingCompatibilityVersion"] as? Int == 99, "Watch newer-only unlock removes legacy lowering keys")
    let wLocked = PFXRadioCore.watchLockedChanges()
    expect(wLocked.count == 5 && PFXPreferenceCore.applyingChanges(wDict, changes: wLocked).count == 0, "Watch lock changes clear all 5 override keys")

    // MARK: 11. SettingsTransfer whitelist & validation
    expect(PFXSettingsTransferCore.formatIdentifier == "3106.prefs.v1", "transfer format id exact")
    expect(PFXSettingsTransferCore.maxByteCount == 2 * 1024 * 1024, "transfer max 2MB")
    expect(PFXSettingsTransferCore.allowedKeys.contains("MetalForceHudEnabled") && PFXSettingsTransferCore.allowedKeys.contains("SBDisableDockSpecular"), "transfer allows LG and System keys")
    expect(PFXSettingsTransferCore.allowedKeys.contains("CAMUserPreferenceEnableHistogram") && PFXSettingsTransferCore.allowedKeys.contains("OverrideTimeLimitEveryoneMode") && PFXSettingsTransferCore.allowedKeys.contains("maxPairingCompatibilityVersion"), "transfer allows Camera/AirDrop/Watch keys")
    expectFalse(PFXSettingsTransferCore.allowedKeys.contains("com.apple.springboard.arbitrary"), "transfer rejects arbitrary system keys")

    // Whitelist domain disjointness
    expect(PFXSettingsTransferCore.allowedKeys.count == PFXLiquidGlassCore.allOwnedKeys.count + PFXSystemTweaksCore.allOwnedKeys.count + PFXCameraSwitchesCore.allOwnedKeys.count + PFXRadioCore.airDropOwnedKeys.count + PFXRadioCore.watchOwnedKeys.count, "managed keys are disjoint across all domains")

    let exportDict: [String: Any] = [
        "MetalForceHudEnabled": true,
        "SolariumAllowHDR": false,
        "maxPairingCompatibilityVersion": 37,
        "UISolariumFloatingContentViewSpecularHighlightOpacity": 0.15,
        "DiscoverableMode": "Everyone",
        "AppleICUTimeFormatStrings": ["1": "HH:mm:ss", "2": "HH:mm:ss"],
        "com.evil.notAllowed": "ignored"
    ]
    do {
        let exported = try PFXSettingsTransferCore.makeExportData(values: exportDict, allowedKeys: PFXSettingsTransferCore.allowedKeys, date: Date(timeIntervalSince1970: 1_700_000_000))
        switch PFXSettingsTransferCore.validateAndFilter(jsonData: exported, allowedKeys: PFXSettingsTransferCore.allowedKeys) {
        case .success(let filtered):
            expect(filtered.count == 6, "export-import roundtrip keeps 6 valid whitelisted keys, drops unknown")
            expect(filtered["com.evil.notAllowed"] == nil, "unknown key filtered out")
            expect(filtered["MetalForceHudEnabled"] as? Bool == true, "import preserves Bool true")
            expect(filtered["SolariumAllowHDR"] as? Bool == false && PFXSettingsTransferCore.isBoolean(filtered["SolariumAllowHDR"]!), "import preserves Bool false as CFBoolean")
            expect(filtered["maxPairingCompatibilityVersion"] as? Int == 37, "import preserves Int")
            expect(PFXPreferenceCore.valuesEqual(filtered["AppleICUTimeFormatStrings"], ["1": "HH:mm:ss", "2": "HH:mm:ss"]), "import preserves String dictionary")
            let grouped = PFXSettingsTransferCore.groupByDomain(filtered)
            expect(grouped[.camera]?.count == nil, "no camera keys imported when none present")
            let nanoBucket = grouped[.nanoRegistry] ?? [:]
            expect(nanoBucket["maxPairingCompatibilityVersion"] as? Int == 37, "groupByDomain routes Watch key to nanoRegistry")
            expect(grouped[.globalPreferences]?.count == 4, "groupByDomain routes global keys to globalPreferences")
            let domainCounts = PFXSettingsTransferCore.countByDomain(filtered)
            expect(domainCounts.values.reduce(0, +) == filtered.count, "countByDomain counts sum to total")
        case .failure(let code):
            expect(false, "roundtrip should succeed but failed: \(code)")
        }
    } catch {
        expect(false, "export generation threw: \(error)")
    }

    // Helper to build JSON with arbitrary values object for adversarial cases.
    func makePayload(valuesObject: Any, format: String = PFXSettingsTransferCore.formatIdentifier) -> Data {
        let root: [String: Any] = ["format": format, "exportedAt": "2026-01-01T00:00:00Z", "values": valuesObject]
        return (try? JSONSerialization.data(withJSONObject: root, options: [])) ?? Data()
    }

    // Oversize rejection (>2MB)
    let bigData = Data(count: PFXSettingsTransferCore.maxByteCount + 1)
    switch PFXSettingsTransferCore.validateAndFilter(jsonData: bigData, allowedKeys: PFXSettingsTransferCore.allowedKeys) {
    case .success: expect(false, "oversize input must be rejected")
    case .failure(let code): expect(code == PFXSettingsTransferCore.errorTooLarge, "oversize input returns too_large")
    }

    // Wrong version format rejection
    switch PFXSettingsTransferCore.validateAndFilter(jsonData: makePayload(valuesObject: ["MetalForceHudEnabled": true], format: "3106.prefs.v2"), allowedKeys: PFXSettingsTransferCore.allowedKeys) {
    case .success: expect(false, "wrong version must be rejected")
    case .failure(let code): expect(code == PFXSettingsTransferCore.errorBadFormat, "wrong version returns bad_format")
    }

    // Invalid JSON bytes rejection
    switch PFXSettingsTransferCore.validateAndFilter(jsonData: Data("not json".utf8), allowedKeys: PFXSettingsTransferCore.allowedKeys) {
    case .success: expect(false, "garbage bytes must be rejected")
    case .failure: expect(true, "garbage bytes rejected")
    }

    // Adversarial types on a WHITELISTED key must fail entire import
    let adversarialPayloads: [(String, Any)] = [
        ("array value rejected", [true, false]),
        ("NSNull value rejected", NSNull()),
        ("string >64 rejected", String(repeating: "a", count: 65)),
        ("control char string rejected", "abc\u{0}def"),
        ("nested dictionary rejected", ["outer": ["inner": "x"]]),
        ("dictionary with Int value rejected", ["1": 5]),
        ("empty dictionary rejected", [String: Any]())
    ]
    for (label, badVal) in adversarialPayloads {
        let data = makePayload(valuesObject: ["AppleICUTimeFormatStrings": badVal])
        switch PFXSettingsTransferCore.validateAndFilter(jsonData: data, allowedKeys: PFXSettingsTransferCore.allowedKeys) {
        case .success: expect(false, label)
        case .failure(let code): expect(code == PFXSettingsTransferCore.errorInvalidValue, label + " code")
        }
    }

    // Boundary strings and dicts accepted
    let ok64 = String(repeating: "b", count: 64)
    let boundaryData = makePayload(valuesObject: ["DiscoverableMode": ok64, "AppleICUTimeFormatStrings": ["1": "HH:mm:ss"]])
    switch PFXSettingsTransferCore.validateAndFilter(jsonData: boundaryData, allowedKeys: PFXSettingsTransferCore.allowedKeys) {
    case .success(let okVals): expect(okVals.count == 2, "64-char string and valid string dict accepted")
    case .failure(let code): expect(false, "boundary valid values wrongly rejected: \(code)")
    }

    // Dictionary with >32 entries rejected
    var tooManyEntries: [String: String] = [:]
    for i in 1...33 { tooManyEntries["k\(i)"] = "v" }
    switch PFXSettingsTransferCore.validateAndFilter(jsonData: makePayload(valuesObject: ["AppleICUTimeFormatStrings": tooManyEntries]), allowedKeys: PFXSettingsTransferCore.allowedKeys) {
    case .success: expect(false, "dict with >32 entries rejected")
    case .failure: expect(true, "dict >32 entries failure")
    }

    // Non-finite Double rejection (constructed directly through isAllowedValue)
    expectFalse(PFXSettingsTransferCore.isAllowedValue(Double.nan), "NaN rejected by isAllowedValue")
    expectFalse(PFXSettingsTransferCore.isAllowedValue(Double.infinity), "infinity rejected by isAllowedValue")

    // Unknown-only keys yield empty filtered result rather than touching anything
    switch PFXSettingsTransferCore.validateAndFilter(jsonData: makePayload(valuesObject: ["UnknownA": true, "UnknownB": "hi"]), allowedKeys: PFXSettingsTransferCore.allowedKeys) {
    case .success(let vals): expect(vals.isEmpty, "unknown-only payload filters to empty dict")
    case .failure: expect(false, "unknown keys are filtered, not fatal")
    }

    print("PFX unit tests completed: checks=\(checks), failures=\(failures)")
}

// MARK: - Spec 10 extra tests: klx

func runExtraKLX() {
    func makeTestPNG(width: Int, height: Int, totalBytes: Int = 96) -> Data {
        var bytes = Array(KLXCore.pngMagic)
        bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x0D])
        bytes.append(contentsOf: [0x49, 0x48, 0x44, 0x52])
        bytes.append(contentsOf: [
            UInt8((width >> 24) & 0xFF), UInt8((width >> 16) & 0xFF),
            UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF),
        ])
        bytes.append(contentsOf: [
            UInt8((height >> 24) & 0xFF), UInt8((height >> 16) & 0xFF),
            UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF),
        ])
        while bytes.count < max(24, totalBytes) {
            bytes.append(0x7F)
        }
        return Data(bytes)
    }

    // 1. PNG header and IHDR dimensions
    let validPNG = makeTestPNG(width: 80, height: 96)
    expect(KLXCore.hasPNGHeader(validPNG), "valid PNG magic accepted")
    expectFalse(KLXCore.hasPNGHeader(Data(KLXCore.pngMagic.prefix(7))), "7-byte PNG header rejected")
    var badMagic = Array(KLXCore.pngMagic)
    badMagic[0] = 0x88
    expectFalse(KLXCore.hasPNGHeader(Data(badMagic)), "wrong first magic byte rejected")
    expectFalse(KLXCore.hasPNGHeader(Data()), "empty data is not PNG")
    expect(KLXCore.pngDimensions(validPNG) == KLXPixelSize(width: 80, height: 96), "IHDR width/height parsed")
    var nonIHDR = validPNG
    nonIHDR[12] = 0x00
    expect(KLXCore.pngDimensions(nonIHDR) == nil, "non-IHDR chunk rejected for dimensions")

    // 2. Readback verification: magic, >=64 bytes, non-zero prefix, expected dimensions
    expect(KLXCore.verifyReadbackData(validPNG, expectedWidth: 80, expectedHeight: 96), "readback matches expected size")
    expectFalse(KLXCore.verifyReadbackData(validPNG, expectedWidth: 81, expectedHeight: 96), "readback wrong width fails")
    let tinyPNG = KLXCore.pngMagic + Data([0x01, 0x02])
    expectFalse(KLXCore.verifyReadbackData(tinyPNG, expectedWidth: 1, expectedHeight: 1), "readback under 64 bytes fails")
    expect(KLXCore.isTargetPNGSizeAllowed(byteCount: 2 * 1_048_576, width: 100, height: 100), "2MB exact target allowed")
    expectFalse(KLXCore.isTargetPNGSizeAllowed(byteCount: 2 * 1_048_576 + 1, width: 100, height: 100), "over 2MB target rejected")
    expectFalse(KLXCore.isTargetPNGSizeAllowed(byteCount: 100, width: 1025, height: 100), "dimension >1024 rejected")

    // 3. Archive & entry budgets
    expect(KLXCore.isArchiveInputSizeAllowed(16 * 1_048_576), "16MB archive exact allowed")
    expectFalse(KLXCore.isArchiveInputSizeAllowed(16 * 1_048_576 + 1), "over 16MB archive rejected")
    expectFalse(KLXCore.isArchiveInputSizeAllowed(0), "zero byte archive rejected")
    expect(KLXCore.isEntryWithinBudget(uncompressedBytes: 4 * 1_048_576, remainingExpandedBytes: 4 * 1_048_576), "4MB entry within remaining budget allowed")
    expectFalse(KLXCore.isEntryWithinBudget(uncompressedBytes: 4 * 1_048_576 + 1, remainingExpandedBytes: 20 * 1_048_576), "entry above 4MB cap rejected")
    expectFalse(KLXCore.isEntryWithinBudget(uncompressedBytes: 1024, remainingExpandedBytes: 512), "entry above remaining budget rejected")
    expectFalse(KLXCore.isEntryWithinBudget(uncompressedBytes: -1, remainingExpandedBytes: 1024), "negative entry size rejected")
    expect(KLXCore.fitsArchiveBudget(inputBytes: 1024, entryByteCounts: Array(repeating: 64, count: 256)), "256 small entries fit budget")
    expectFalse(KLXCore.fitsArchiveBudget(inputBytes: 1024, entryByteCounts: Array(repeating: 64, count: 257)), "257 entries exceed count budget")
    expectFalse(KLXCore.fitsArchiveBudget(inputBytes: 1024, entryByteCounts: [25 * 1_048_576 / 2, 25 * 1_048_576 / 2]), "sum over 24MB rejected or per-entry cap caught")
    let sixBy3: [Int64] = Array(repeating: 4 * 1_048_576, count: 6)

    // Check exact 24MB boundary explicitly (6 * 4MB = 24MB, fits; plus 1 byte exceeds).
    expect(KLXCore.fitsArchiveBudget(inputBytes: 1024, entryByteCounts: sixBy3), "exact 24MB expanded sum allowed")
    expectFalse(KLXCore.fitsArchiveBudget(inputBytes: 1024, entryByteCounts: [4 * 1_048_576, 4 * 1_048_576, 4 * 1_048_576, 4 * 1_048_576, 4 * 1_048_576, 4 * 1_048_576 - 1, 2]), "sum 24MB+1 rejected while every entry <= 4MB")

    // 4. ZIP entry whitelist & path safety
    expect(KLXCore.isWhitelistedArchivePath("0.png"), "0.png whitelisted")
    expect(KLXCore.isWhitelistedArchivePath("Keys/digit_0@3x.PNG"), "nested PNG case-insensitive extension whitelisted")
    expect(KLXCore.isWhitelistedArchivePath("Icons/number3.jpg"), "JPG accepted as input image")
    expectFalse(KLXCore.isWhitelistedArchivePath("__MACOSX/0.png"), "__MACOSX excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath("/absolute/0.png"), "absolute path excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath("../0.png"), "parent traversal excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath("Icons/../0.png"), "inner traversal excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath("Icons//0.png"), "empty path component excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath("Icons\\0.png"), "backslash path excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath(".hidden/0.png"), "dot-directory excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath(".0.png"), "hidden dot-file excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath("payload.plist"), "plist not in image whitelist")
    expectFalse(KLXCore.isWhitelistedArchivePath("0.png/"), "directory-style path excluded")
    expectFalse(KLXCore.isWhitelistedArchivePath(String(repeating: "a", count: 1_030) + ".png"), "overlong path excluded")
    expect(KLXCore.entryAllowed(path: "0.png", uncompressedBytes: 100, isDirectory: false, isSymbolicLink: false, remainingExpandedBytes: 1000), "regular image entry allowed")
    expectFalse(KLXCore.entryAllowed(path: "0.png", uncompressedBytes: 100, isDirectory: true, isSymbolicLink: false, remainingExpandedBytes: 1000), "directory entry rejected by entryAllowed")
    expectFalse(KLXCore.entryAllowed(path: "0.png", uncompressedBytes: 100, isDirectory: false, isSymbolicLink: true, remainingExpandedBytes: 1000), "symlink entry rejected by entryAllowed")

    // 5. Digit filename parsing — @3x scale must never become index 3
    expect(KLXCore.digitIndex(forFilename: "0.png") == 0, "0.png -> 0")
    expect(KLXCore.digitIndex(forFilename: "9.png") == 9, "9.png -> 9")
    expect(KLXCore.digitIndex(forFilename: "key_0@3x.png") == 0, "key_0@3x.png -> 0 (not 3)")
    expect(KLXCore.digitTokens(inStem: "key_0@3x") == [0], "scale suffix removed before token scan")
    expect(KLXCore.digitIndex(forFilename: "number8@3x.png") == 8, "number8@3x.png -> 8")
    expect(KLXCore.digitIndex(forFilename: "number8@2x~iphone.png") == 8, "number8@2x~iphone.png -> 8")
    expect(KLXCore.digitIndex(forFilename: "digit_4.png") == 4, "digit_4.png -> 4")
    expect(KLXCore.digitIndex(forFilename: "en-0---white.png") == 0, "TelephonyUI en-0---white.png -> 0")
    expect(KLXCore.digitIndex(forFilename: "en-2-A B C--white.png") == 2, "TelephonyUI letters en-2-A B C -> 2")
    expect(KLXCore.digitIndex(forFilename: "digit_10.png") == nil, "10 is not split into 1 and 0")
    expect(KLXCore.digitIndex(forFilename: "icon@3x.png") == nil, "scale-only filename has no key digit")
    expect(KLXCore.digitIndex(forFilename: "mix_1_2.png") == nil, "two different digits in one filename are ambiguous")

    // 6. Complete 0...9 mapping, ordering independence, errors
    let plainShuffled = (0...9).shuffled().map { "\($0).png" }
    if let mapping = try? KLXCore.resolveDigitMapping(filenames: plainShuffled) {
        expect(mapping.count == 10, "plain 0-9 all mapped")
        expect((0...9).allSatisfy { mapping[$0] == "\($0).png" }, "plain mapping values exact")
    } else {
        expect(false, "plain 0-9 mapping should succeed")
    }

    let varied = [
        "Icons/key_0@3x.png", "Icons/number1.png", "Icons/digit_2@2x.png",
        "Icons/3@3x.png", "Icons/a_4_b.png", "Icons/en-5-J K L--white.png",
        "Icons/6.png", "Icons/key7@3x.png", "Icons/digit_8.png", "Icons/number9.png",
        "Icons/icon@3x.png", "README.txt", ".DS_Store",
    ].reversed().map { $0 }
    if let mapping = try? KLXCore.resolveDigitMapping(filenames: varied) {
        expect(mapping.count == 10, "varied names map all 10 keys ignoring decorative/non-image files")
        expect(mapping[0] == "Icons/key_0@3x.png", "0 maps from key_0@3x.png")
        expect(mapping[5] == "Icons/en-5-J K L--white.png", "5 maps from TelephonyUI-style filename")
        expect(mapping[7] == "Icons/key7@3x.png", "7 maps from key7@3x.png")
    } else {
        expect(false, "varied names mapping should succeed")
    }

    let missingInput = ["0.png", "1.png", "2.png", "3.png", "5.png", "6.png", "7.png", "8.png"]
    do {
        _ = try KLXCore.resolveDigitMapping(filenames: missingInput)
        expect(false, "missing digits must throw")
    } catch let KLXLockKeypadError.missingDigits(missing) {
        expect(missing == [4, 9], "missing digits sorted and exact [4, 9]")
        expect(KLXLockKeypadError.missingDigits(missing).errorDescription == "klx.error.missing_digits", "missing digits error returns localization key")
    } catch {
        expect(false, "unexpected error for missing digits: \(error)")
    }

    do {
        _ = try KLXCore.resolveDigitMapping(filenames: plainShuffled + ["key_0.png"])
        expect(false, "duplicate digit must throw")
    } catch let KLXLockKeypadError.duplicateDigit(digit) {
        expect(digit == 0, "duplicate digit 0 reported")
    } catch {
        expect(false, "unexpected error for duplicate digit: \(error)")
    }

    let ambiguousSet = (0...9).map { $0 == 4 ? "mix_1_2.png" : "\($0).png" }
    do {
        _ = try KLXCore.resolveDigitMapping(filenames: ambiguousSet)
        expect(false, "ambiguous multi-digit filename must throw")
    } catch let KLXLockKeypadError.ambiguousFileName(name) {
        expect(name == "mix_1_2.png", "ambiguous filename reported")
    } catch {
        expect(false, "unexpected error for ambiguous filename: \(error)")
    }

    // 7. System cache target matching and path safety
    if let info = KLXCore.targetKeyInfo(forCacheFilename: "en-0---white.png") {
        expect(info.digit == 0 && info.group == "en", "TelephonyUI target parsed")
    } else { expect(false, "en-0---white.png should be target") }
    if let info = KLXCore.targetKeyInfo(forCacheFilename: "other-9-W X Y Z--black-bold.png") {
        expect(info.digit == 9 && info.group == "other", "bold black TelephonyUI variant parsed")
    } else { expect(false, "other-9 bold variant should be target") }
    expect(KLXCore.targetKeyInfo(forCacheFilename: "0.png")?.digit == 0, "plain 0.png target accepted")
    expectFalse(KLXCore.isTargetCacheFilename("0---white.png"), "missing locale group prefix rejected")
    expectFalse(KLXCore.isTargetCacheFilename("10---white.png"), "10 not a single-digit target")
    expectFalse(KLXCore.isTargetCacheFilename("sub/0.png"), "nested target filename rejected")
    expectFalse(KLXCore.isTargetCacheFilename("en-0---red.png"), "unknown variant color rejected")

    let cacheDir = "/private/var/mobile/Library/Caches/TelephonyUI-10"
    expect(KLXCore.cacheDirectories.count == 3, "TelephonyUI-8/9/10 cache directories defined")
    expect(KLXCore.isCacheDirectoryPath(cacheDir), "TelephonyUI-10 exact cache dir accepted")
    expectFalse(KLXCore.isCacheDirectoryPath(cacheDir + "/"), "trailing slash cache dir rejected")
    expectFalse(KLXCore.isCacheDirectoryPath("/private/var/mobile/Library/Caches/TelephonyUI-7"), "TelephonyUI-7 not in upstream list")
    expectFalse(KLXCore.isCacheDirectoryPath("/private/var/mobile/Library/Caches/../Caches/TelephonyUI-10"), "non-normalized path rejected")
    expect(KLXCore.isSafeCacheTarget(fileName: "en-0---white.png", directory: cacheDir, nodeKind: .regularFile), "regular file target eligible")
    expectFalse(KLXCore.isSafeCacheTarget(fileName: "en-0---white.png", directory: cacheDir, nodeKind: .symbolicLink), "symlink target ineligible")
    expectFalse(KLXCore.isSafeCacheTarget(fileName: "en-0---white.png", directory: cacheDir, nodeKind: .directory), "directory target ineligible")
    expectFalse(KLXCore.isSafeCacheTarget(fileName: "en-0---white.png", directory: cacheDir, nodeKind: .missing), "missing file never written")

    // 8. Group completeness
    let groups: [String: Set<Int>] = ["en": Set(0...9), "fr": Set(0...8), "ko": Set(0...9)]
    expect(KLXCore.groupKeysWithIncompleteDigits(groups) == ["fr"], "incomplete group detected")
    expect(KLXCore.missingDigits(in: Set([0, 2, 4, 6, 8])) == [1, 3, 5, 7, 9], "missingDigits helper")

    // 9. Manifest Codable persistence model roundtrip
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    let id1 = UUID(), id2 = UUID()
    let manifest = KLXLockKeypadApplyManifest(
        appliedAt: fixedDate,
        recordIDs: [id1, id2],
        targetPaths: [cacheDir + "/en-0---white.png", cacheDir + "/en-1---white.png"],
        createdPaths: []
    )
    do {
        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(KLXLockKeypadApplyManifest.self, from: data)
        expect(decoded == manifest, "apply manifest Codable roundtrip exact")
    } catch {
        expect(false, "manifest encode/decode threw \(error)")
    }

    // 10. All error cases return klx. localization keys, never raw English strings
    let allErrors: [KLXLockKeypadError] = [
        .unsupportedFormat, .archiveSize, .budgetExceeded, .invalidPackage,
        .missingDigits([1]), .duplicateDigit(2), .ambiguousFileName("x"),
        .imageInvalid, .noTargets, .incompleteCache, .writeBlocked,
        .outputBudget, .verificationFailed, .noBackup, .accessDenied,
    ]
    for error in allErrors {
        expect(error.errorDescription?.hasPrefix("klx.") == true, "errorDescription is klx. key for \(error)")
    }
}

// MARK: - Spec 10 extra tests: cfx

// Standalone CFX pure-core checks. Entry point called from the macOS harness main.
// Expects global `expect(_:_:)` and `expectFalse(_:_:)` from Tests/main.swift (or harness).

func runExtraCFX() {
    // MARK: - Wallet card ID & whitelist rules
    expect(CFXWalletCore.validCardID("A1B2C3D4-1234-4ABC-9DEF-0123456789AB"), "valid UUID card id")
    expect(CFXWalletCore.validCardID("serial_01-abc"), "valid serial-like card id")
    expectFalse(CFXWalletCore.validCardID(""), "empty card id rejected")
    expectFalse(CFXWalletCore.validCardID(".."), ".. rejected")
    expectFalse(CFXWalletCore.validCardID("."), "dot rejected")
    expectFalse(CFXWalletCore.validCardID("a/b"), "slash rejected")
    expectFalse(CFXWalletCore.validCardID("a\\b"), "backslash rejected")
    expectFalse(CFXWalletCore.validCardID("card.pass"), "dot inside id rejected")
    expectFalse(CFXWalletCore.validCardID("中文卡"), "non-ASCII rejected")
    expectFalse(CFXWalletCore.validCardID("a b"), "space rejected")
    expectFalse(CFXWalletCore.validCardID(String(repeating: "a", count: 201)), "overlong id rejected")
    expect(CFXWalletCore.passFolderName(forCardID: "../evil") == nil, "pass folder rejects traversal")
    expect(CFXWalletCore.cardID(fromPassFolderName: "abc_1.pkpass") == "abc_1", "pkpass folder id extraction")
    expect(CFXWalletCore.cardID(fromPassFolderName: "../x.pkpass") == nil, "pkpass traversal rejected")

    expect(CFXWalletCore.artSpecs.count == 15, "upstream artNames array has 15 entries")
    expect(CFXWalletCore.artWhitelist.count == 15, "art whitelist has 15 names")
    for spec in CFXWalletCore.artSpecs {
        expect(CFXWalletCore.isSafeArtworkName(spec.name), "whitelisted art name \(spec.name)")
        if spec.isPDF {
            expect(spec.width == 1536 && spec.height == 969, "PDF page uses @3x 1536x969: \(spec.name)")
        } else if spec.name.contains("@3x") {
            expect(!spec.isPDF && spec.width == 1536 && spec.height == 969, "@3x PNG is 1536x969")
        } else if spec.name.contains("@2x") {
            expect(spec.width == 1024 && spec.height == 646, "@2x PNG is 1024x646")
        } else {
            expect(spec.width == 512 && spec.height == 323, "1x PNG is 512x323")
        }
    }
    expectFalse(CFXWalletCore.isSafeArtworkName("../pass.json"), "art whitelist rejects traversal")
    expectFalse(CFXWalletCore.isSafeArtworkName("icon@2x.png"), "icon not a card art file")
    expect(CFXWalletCore.artSpec(for: "cardBackgroundCombined@3x.png")?.height == 969, "artSpec lookup")
    expect(CFXWalletCore.cacheRelativePaths(cardID: "abc").count == 6, "6 cache candidate paths (2 exts x 3 leaves)")
    expect(CFXWalletCore.cacheRelativePaths(cardID: "../x").isEmpty, "cache paths blocked for bad id")
    expect(CFXWalletCore.cacheCorruptedData == Data("corrupted".utf8), "corrupted marker bytes")

    // MARK: - Crop geometry math
    let targetAspect = 1536.0 / 969.0
    let wide = CFXWalletCore.computeCropRect(sourceWidth: 8000, sourceHeight: 1000, zoom: 1, offsetX: 0, offsetY: 0)
    expect(abs(wide.height - 1000) < 1e-6, "wide image cover uses full height")
    expect(abs(wide.width / wide.height - targetAspect) < 1e-9, "wide crop preserves target aspect")
    expect(abs((wide.x + wide.width / 2) - 4000) < 1e-6, "centered wide crop")

    let tall = CFXWalletCore.computeCropRect(sourceWidth: 1000, sourceHeight: 8000, zoom: 1, offsetX: 0, offsetY: 0)
    expect(abs(tall.width - 1000) < 1e-6, "tall image cover uses full width")
    expect(abs(tall.width / tall.height - targetAspect) < 1e-9, "tall crop preserves target aspect")

    let z1 = CFXWalletCore.computeCropRect(sourceWidth: 3000, sourceHeight: 2000, zoom: 1, offsetX: 0, offsetY: 0)
    let zLow = CFXWalletCore.computeCropRect(sourceWidth: 3000, sourceHeight: 2000, zoom: 0.2, offsetX: 0, offsetY: 0)
    let zNeg = CFXWalletCore.computeCropRect(sourceWidth: 3000, sourceHeight: 2000, zoom: -5, offsetX: 0, offsetY: 0)
    expect(abs(z1.width - zLow.width) < 1e-6 && abs(z1.width - zNeg.width) < 1e-6, "zoom < 1 clamps to 1")
    let z2 = CFXWalletCore.computeCropRect(sourceWidth: 3000, sourceHeight: 2000, zoom: 2, offsetX: 0, offsetY: 0)
    expect(abs(z2.width * 2 - z1.width) < 1e-6 && abs(z2.height * 2 - z1.height) < 1e-6, "zoom 2 halves crop window")

    let sources: [(Double, Double)] = [(2000, 2000), (8000, 1000), (1000, 8000), (37, 999), (4096, 2731)]
    let zooms: [Double] = [-10, 0, 0.5, 1, 1.5, 3, 50, Double.nan, Double.infinity]
    let offsets: [Double] = [-1e9, -100, -1, -0.5, 0, 0.5, 1, 100, 1e9, Double.nan]
    for (sw, sh) in sources {
        for z in zooms {
            for ox in offsets {
                for oy in offsets {
                    let r = CFXWalletCore.computeCropRect(sourceWidth: sw, sourceHeight: sh, zoom: z, offsetX: ox, offsetY: oy)
                    expect(r.width > 0 && r.height > 0, "crop dimensions positive")
                    expect(r.x >= -1e-9 && r.y >= -1e-9, "crop origin non-negative")
                    expect(r.x + r.width <= sw + 1e-9 && r.y + r.height <= sh + 1e-9, "crop inside source bounds")
                    expect(abs(r.width / r.height - targetAspect) < 1e-9, "crop aspect matches target")
                }
            }
        }
    }
    let extreme = CFXWalletCore.computeCropRect(sourceWidth: 1000, sourceHeight: 500, zoom: 1, offsetX: 500, offsetY: -500)
    expect(abs(extreme.x - 0) < 1e-6, "extreme positive pan shifts window to left edge")
    expect(abs(extreme.y - (500 - extreme.height)) < 1e-6, "extreme negative vertical pan shifts window to bottom edge")
    let clamped = CFXWalletCore.clampedOffset(sourceWidth: 1000, sourceHeight: 500, zoom: 2, offsetX: 50, offsetY: -50)
    expect(abs(clamped.offsetX) <= 1.01 && abs(clamped.offsetY) <= 1.01, "clampedOffset stays bounded")

    // MARK: - 53 upstream presets
    expect(CFXWalletCore.presets.count == 53, "53 gallery presets loaded")
    let presetIDs = Set(CFXWalletCore.presets.map { $0.id })
    expect(presetIDs.count == 53, "preset ids unique")
    for p in CFXWalletCore.presets {
        expect(CFXWalletCore.categoryIDs.contains(p.category), "known category for \(p.id)")
        for channelSet in [p.top, p.bottom, p.text, p.accent] {
            expect(channelSet.count == 3 && channelSet.allSatisfy { $0 >= 0 && $0 <= 1 }, "valid RGB components for \(p.id)")
        }
    }

    // MARK: - CPBitmap trailer and round-trip
    func makePlistMetadata(_ seed: Int) -> Data {
        let obj: [String: Any] = ["CFXTest": seed, "kind": "wallpaper-\(seed)", "nested": ["a": 1, "b": [true, false]]]
        return (try? PropertyListSerialization.data(fromPropertyList: obj, format: .binary, options: 0)) ?? Data()
    }

    func writeU32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    func makeTemplateFile(width: Int, height: Int, format: UInt32, metadata: Data, seed: Int) -> (Data, Int, [UInt8])? {
        let alignedWidth = ((width + 15) / 16) * 16
        let pixelLen = alignedWidth * height * 4
        var bytes = [UInt8](repeating: 0, count: pixelLen)
        for i in 0..<bytes.count {
            bytes[i] = UInt8((i * 31 + seed * 17) & 0xFF)
        }
        var trailer: [UInt8] = []
        trailer += [0, 0, 0, 0] // reservedWord = 0
        var lenBytes = [UInt8](repeating: 0, count: 4)
        writeU32(UInt32(metadata.count), into: &lenBytes, at: 0)
        trailer += lenBytes
        var wBytes = [UInt8](repeating: 0, count: 4)
        writeU32(UInt32(width), into: &wBytes, at: 0)
        trailer += wBytes
        var hBytes = [UInt8](repeating: 0, count: 4)
        writeU32(UInt32(height), into: &hBytes, at: 0)
        trailer += hBytes
        var fBytes = [UInt8](repeating: 0, count: 4)
        writeU32(format, into: &fBytes, at: 0)
        trailer += fBytes
        var cBytes = [UInt8](repeating: 0, count: 4)
        writeU32(1, into: &cBytes, at: 0)
        trailer += cBytes
        var mBytes = [UInt8](repeating: 0, count: 4)
        writeU32(0xDCB543A2, into: &mBytes, at: 0)
        trailer += mBytes
        expect(trailer.count == 28, "hand-built trailer is 28 bytes")
        var full = Data(bytes)
        full.append(metadata)
        full.append(contentsOf: trailer)
        return (full, alignedWidth, bytes)
    }

    for seed in 0..<40 {
        let widths = [1, 15, 16, 17, 30, 63, 64, 127, 640, 1023]
        let width = widths[seed % widths.count]
        let height = 1 + (seed * 7) % 150
        let format: UInt32 = seed % 2 == 0 ? 0 : 1
        let meta = makePlistMetadata(seed)
        guard let (tpl, _, _) = makeTemplateFile(width: width, height: height, format: format, metadata: meta, seed: seed) else {
            expect(false, "template creation \(seed)")
            continue
        }
        guard let parsed = CFXCarPlayCore.parseFile(tpl) else {
            expect(false, "synthetic template parses \(seed)")
            continue
        }
        expect(parsed.width == width && parsed.height == height && parsed.format == format, "parsed template geometry")
        let trailerOnly = CFXCarPlayCore.parseTrailer(Data(tpl.suffix(28)))
        expect(trailerOnly != nil && trailerOnly?.width == width && trailerOnly?.height == height,
               "parseTrailer 28-byte suffix works")
        guard let layout = CFXCarPlayCore.pixelPayloadLayout(info: parsed) else {
            expect(false, "layout exists for parsed template")
            continue
        }
        expect(layout.stride * height == layout.pixelLength, "stride * height == pixelLength")
        expect(layout.metadataRange.lowerBound == layout.pixelLength,
               "metadata starts right after pixels")
        expect(layout.metadataRange.upperBound + 28 == tpl.count,
               "metadataRange ends 28 bytes before EOF")
        expect(CFXCarPlayCore.extractMetadata(fromFile: tpl) == meta, "extractMetadata matches bplist")

        // Tightly packed new pixels for target dimensions
        let newW = width + (seed % 3 == 0 ? 5 : 0)
        let newH = height + (seed % 2)
        var tight = [UInt8](repeating: 0, count: newW * newH * 4)
        for i in 0..<tight.count { tight[i] = UInt8((i * 13 + seed * 29) & 0xFF) }
        let newFormat: UInt32 = format == 0 ? 1 : 0

        for sourceTemplate in [tpl, meta + tpl.suffix(28)] {
            guard let built = CFXCarPlayCore.buildCPBitmap(
                pixels: tight, width: newW, height: newH,
                templateTrailerOrMetadata: sourceTemplate, format: newFormat
            ) else {
                expect(false, "buildCPBitmap produced data \(seed)")
                continue
            }
            guard let round = CFXCarPlayCore.parseFile(built) else {
                expect(false, "built cpbitmap round-trips parseFile \(seed)")
                continue
            }
            expect(round.width == newW && round.height == newH && round.format == newFormat,
                   "round-trip width/height/format match")
            expect(round.metadataLength == meta.count && round.reservedWord == parsed.reservedWord,
                   "round-trip preserves metadataLength and reserved word")
            expect(CFXCarPlayCore.extractMetadata(fromFile: built) == meta, "round-trip metadata bytes intact")
            guard let extracted = CFXCarPlayCore.extractPixels(fromFile: built),
                  let strideLayout = CFXCarPlayCore.pixelPayloadLayout(info: round),
                  let unpacked = CFXCarPlayCore.unpackRows(Array(extracted), width: newW, height: newH, stride: strideLayout.stride)
            else {
                expect(false, "unpack round-trip pixels")
                continue
            }
            expect(unpacked == tight, "pixel bytes survive pack/unpack round-trip checksum")
        }
    }

    // Non-16-aligned template stride (width 12, alignedWidth 12) must be preserved & round-trip.
    do {
        let meta = makePlistMetadata(777)
        let tightLen = 12 * 5 * 4
        var rawPixels = [UInt8](repeating: 0, count: tightLen)
        for i in 0..<tightLen { rawPixels[i] = UInt8((i * 7 + 3) % 251) }
        var trailer: [UInt8] = []
        func push(_ v: UInt32) {
            trailer.append(UInt8(v & 0xFF)); trailer.append(UInt8((v >> 8) & 0xFF))
            trailer.append(UInt8((v >> 16) & 0xFF)); trailer.append(UInt8((v >> 24) & 0xFF))
        }
        push(0); push(UInt32(meta.count)); push(12); push(5); push(0); push(1); push(0xDCB543A2)
        var full = Data(rawPixels); full.append(meta); full.append(contentsOf: trailer)
        expect(CFXCarPlayCore.parseFile(full)?.alignedWidth == 12, "alignedWidth 12 template parsed")
        if let rebuilt = CFXCarPlayCore.buildCPBitmap(pixels: rawPixels, width: 12, height: 5, templateTrailerOrMetadata: full, format: 0) {
            expect(rebuilt == full, "rebuilding with identical pixels and same format is byte-identical")
        } else {
            expect(false, "rebuilding width 12 template succeeded")
        }
    }

    // Row padding and channel swizzle helpers
    let tiny = [UInt8](repeating: 7, count: 13 * 3 * 4)
    guard let padded = CFXCarPlayCore.padRowsToStride(pixels: tiny, width: 13, height: 3, stride: 64) else {
        expect(false, "padRowsToStride succeeded")
        return
    }
    expect(padded.count == 64 * 3, "padded buffer length")
    expect(padded[52..<64].allSatisfy { $0 == 0 }, "row padding zero-filled")
    expect(CFXCarPlayCore.unpackRows(padded, width: 13, height: 3, stride: 64) == tiny, "unpack(pad(x)) == x")
    expect(CFXCarPlayCore.padRowsToStride(pixels: tiny, width: 13, height: 3, stride: 40) == nil, "too-small stride rejected")

    let px: [UInt8] = [10, 20, 30, 255, 40, 50, 60, 128]
    let rgba = CFXCarPlayCore.convertChannelOrder(pixels: px, from: .bgra, to: .rgba)
    expect(rgba == [30, 20, 10, 255, 60, 50, 40, 128], "BGRA->RGBA swizzle swaps B and R only")
    expect(CFXCarPlayCore.convertChannelOrder(pixels: rgba ?? [], from: .rgba, to: .bgra) == px, "swizzle round-trip")

    // Invalid trailers rejected
    guard let baseTpl = makeTemplateFile(width: 100, height: 50, format: 1, metadata: makePlistMetadata(1), seed: 3)?.0 else {
        expect(false, "base template for negative tests")
        return
    }
    var badMagic = [UInt8](baseTpl.suffix(28))
    badMagic[24] = 0x00
    expect(CFXCarPlayCore.parseTrailer(Data(badMagic)) == nil, "bad magic rejected")

    var badCount = [UInt8](baseTpl.suffix(28))
    writeU32(2, into: &badCount, at: 20)
    expect(CFXCarPlayCore.parseTrailer(Data(badCount)) == nil, "count != 1 rejected")

    var badFormat = [UInt8](baseTpl.suffix(28))
    writeU32(2, into: &badFormat, at: 16)
    expect(CFXCarPlayCore.parseTrailer(Data(badFormat)) == nil, "format > 1 rejected")

    var zeroW = [UInt8](baseTpl.suffix(28))
    writeU32(0, into: &zeroW, at: 8)
    expect(CFXCarPlayCore.parseTrailer(Data(zeroW)) == nil, "width 0 rejected")

    var hugeW = [UInt8](baseTpl.suffix(28))
    writeU32(20_000, into: &hugeW, at: 8)
    expect(CFXCarPlayCore.parseTrailer(Data(hugeW)) == nil, "width > 16384 rejected")

    var hugeMeta = [UInt8](baseTpl.suffix(28))
    writeU32(UInt32.max, into: &hugeMeta, at: 4)
    expect(CFXCarPlayCore.parseTrailer(Data(hugeMeta)) == nil, "absurd metadataLength rejected")

    var shortMeta = [UInt8](baseTpl.suffix(28))
    writeU32(999_999, into: &shortMeta, at: 4)
    expect(CFXCarPlayCore.parseTrailer(Data(shortMeta), totalByteCount: baseTpl.count) == nil, "metadataLength exceeding file rejected")

    // Non-bplist metadata in full file rejected
    func makeCorruptTailBlock() -> Data {
        var trailer = [UInt8](repeating: 0, count: 28)
        writeU32(4, into: &trailer, at: 4)
        writeU32(2, into: &trailer, at: 8)
        writeU32(2, into: &trailer, at: 12)
        writeU32(1, into: &trailer, at: 16)
        writeU32(1, into: &trailer, at: 20)
        writeU32(0xDCB543A2, into: &trailer, at: 24)
        return Data(trailer)
    }
    var nonPlistMeta = Data([0x11, 0x22, 0x33, 0x44])
    let tailBlock = makeCorruptTailBlock()
    nonPlistMeta.append(tailBlock)
    expect(CFXCarPlayCore.parseFile(nonPlistMeta) == nil, "non-bplist metadata rejected by parseFile")
    expect(CFXCarPlayCore.buildCPBitmap(pixels: [UInt8](repeating: 0, count: 100 * 50 * 4), width: 100, height: 50,
                                        templateTrailerOrMetadata: nonPlistMeta) == nil,
           "buildCPBitmap rejects non-bplist metadata")

    // MARK: - Call tone specs and flag math
    expect(CFXCallToneCore.specs.count == 3, "3 tone specs")
    expect(CFXCallToneCore.specs.map { $0.targetName } == ["StartDisclosureWithTone.m4a", "StartDisclosure.caf", "StopDisclosure.caf"],
           "exact 3 target filenames")
    expect(CFXCallToneCore.specs[0].resourceName == "AirBeepStartSilence"
           && CFXCallToneCore.specs[0].resourceExtension == "m4a"
           && CFXCallToneCore.specs[0].silentByteCount == 1455, "m4a maps to m4a asset of 1455B")
    expect(CFXCallToneCore.specs[1].resourceName == "AirBeepStartSilence"
           && CFXCallToneCore.specs[1].resourceExtension == "caf"
           && CFXCallToneCore.specs[1].silentByteCount == 425, "StartDisclosure.caf maps to 425B caf asset")
    expect(CFXCallToneCore.specs[2].resourceName == "AirBeepStopSilence"
           && CFXCallToneCore.specs[2].resourceExtension == "caf"
           && CFXCallToneCore.specs[2].silentByteCount == 170_021, "StopDisclosure.caf maps to 170021B caf asset")
    for spec in CFXCallToneCore.specs {
        expect(CFXCallToneCore.isValidTargetPath(spec.targetPath), "target path valid: \(spec.targetName)")
        expect(CFXCallToneCore.isWhitelistedTargetName(spec.targetName), "target name whitelisted")
        let localAsset = "ThreeOneOSSix/Features/CardFX/Resources/SilentTones/\(spec.resourceName).\(spec.resourceExtension)"
        if let onDisk = try? Data(contentsOf: URL(fileURLWithPath: localAsset)) {
            expect(CFXCallToneCore.isValidSilentData(onDisk, for: spec), "bundled asset byte size matches spec: \(localAsset)")
        } else {
            expect(false, "bundled asset readable at \(localAsset)")
        }
    }
    expectFalse(CFXCallToneCore.isValidTargetPath(CFXCallToneCore.directoryPath + "/../x.caf"), "tone path traversal rejected")
    expectFalse(CFXCallToneCore.isValidTargetPath("/private/var/mobile/Library/CallServices/Greetings/other/StartDisclosure.caf"), "tone outside default dir rejected")
    expectFalse(CFXCallToneCore.isWhitelistedTargetName("other.caf"), "unknown tone filename rejected")
    expect(CFXCallToneCore.matchesExpectedSize(425, expected: 425), "size match positive")
    expectFalse(CFXCallToneCore.matchesExpectedSize(0, expected: 0), "empty file not valid size")
    expectFalse(CFXCallToneCore.matchesExpectedSize(424, expected: 425), "off-by-one size rejected")

    expect(CFXCallToneCore.ufImmutableFlag == 0x0002, "UF_IMMUTABLE constant 0x0002")
    expect(CFXCallToneCore.hasImmutableFlag(0x0002), "immutable bit detected")
    expect(CFXCallToneCore.hasImmutableFlag(0x0102), "immutable bit detected among other flags")
    expectFalse(CFXCallToneCore.hasImmutableFlag(0x0100), "non-immutable flags clear")
    expect(CFXCallToneCore.flagsByClearingImmutable(0x0102) == 0x0100, "clear UF_IMMUTABLE preserves other flags")
    expect(CFXCallToneCore.flagsBySettingImmutable(0x0100) == 0x0102, "set UF_IMMUTABLE preserves other flags")
    expect(CFXCallToneCore.isRegularNonSymlinkMode(0o100644), "S_IFREG regular non-symlink mode")
    expectFalse(CFXCallToneCore.isRegularNonSymlinkMode(0o120777), "S_IFLNK rejected by regular mode helper")
    expectFalse(CFXCallToneCore.isRegularNonSymlinkMode(0o040755), "directory mode rejected")
}

// MARK: - Spec 10 extra tests: sbx

func runExtraSBX() {
    // MARK: 1. Binary plist writer (round-trip via PropertyListSerialization, incl. UID)

    let payload = SBXPlistValue.dict([
        ("ascii", .string("bplist00-test")),
        ("unicode", .string("运营商名称 🚀 副卡")),
        ("zeroUID", .uid(SBXPlistUID(value: 0))),
        ("midUID", .uid(SBXPlistUID(value: 300))),
        ("wideUID", .uid(SBXPlistUID(value: 70_000))),
        ("int8", .int(42)),
        ("int16", .int(4096)),
        ("int32", .int(100_000)),
        ("int64", .int(5_000_000_000)),
        ("negative", .int(-12345)),
        ("double", .double(3.14159)),
        ("trueVal", .bool(true)),
        ("falseVal", .bool(false)),
        ("blob", .data(Data([0x00, 0xFF, 0x42, 0x19]))),
        ("arr", .array([.int(1), .string("two"), .bool(true)])),
        ("nested", .dict([("k", .string("v"))])),
    ])
    let encodedPlist = SBXBinaryPlistCore.encode(payload)
    expect(encodedPlist.starts(with: Data("bplist00".utf8)), "SBX binary plist header bplist00")

    var plistFormat: PropertyListSerialization.PropertyListFormat = .xml
    let decodedPlist = try? PropertyListSerialization.propertyList(
        from: encodedPlist, options: [], format: &plistFormat
    ) as? [String: Any]
    expect(decodedPlist != nil && plistFormat == .binary, "SBX binary plist round-trip decodes as .binary dictionary")
    if let dict = decodedPlist {
        expect(dict["ascii"] as? String == "bplist00-test", "ASCII string round-trip")
        expect(dict["unicode"] as? String == "运营商名称 🚀 副卡", "UTF-16 string round-trip")
        expect((dict["int8"] as? NSNumber)?.intValue == 42, "int8 round-trip")
        expect((dict["int16"] as? NSNumber)?.intValue == 4096, "int16 round-trip")
        expect((dict["int32"] as? NSNumber)?.intValue == 100_000, "int32 round-trip")
        expect((dict["int64"] as? NSNumber)?.int64Value == 5_000_000_000, "int64 round-trip")
        expect((dict["negative"] as? NSNumber)?.intValue == -12345, "negative int round-trip")
        expect(abs(((dict["double"] as? NSNumber)?.doubleValue ?? 0) - 3.14159) < 0.000001, "double round-trip")
        expect((dict["trueVal"] as? Bool) == true && (dict["falseVal"] as? Bool) == false, "bool round-trip")
        expect(dict["blob"] as? Data == Data([0x00, 0xFF, 0x42, 0x19]), "Data blob round-trip")
        expect((dict["arr"] as? [Any])?.count == 3, "array round-trip")
        expect((dict["nested"] as? [String: Any])?["k"] as? String == "v", "nested dict round-trip")
        for (key, expectedUID) in [("zeroUID", 0), ("midUID", 300), ("wideUID", 70_000)] {
            let description = dict[key].map { String(describing: $0) } ?? ""
            expect(description.contains("UID") && description.contains("{value = \(expectedUID)}"),
                   "UID \(expectedUID) preserved in binary plist")
        }
    }

    // Long string (count >= 15 marker path and >= 65536 not needed but exercise extended length).
    let longString = String(repeating: "ab", count: 40)
    let longData = SBXBinaryPlistCore.encode(.array([.string(longString)]))
    let longDecoded = try? PropertyListSerialization.propertyList(from: longData, options: [], format: nil) as? [Any]
    expect(longDecoded?.first as? String == longString, "extended-length string marker round-trip")

    // MARK: 2. Classic 3944-byte StatusBarOverrideData struct

    let defaultData = SBXStatusCore.serialize(SBXStatusConfig())
    expect(defaultData.count == SBXStatusCore.structByteCount && defaultData.count == 3944, "default struct is 3944 bytes")
    expect(defaultData.allSatisfy { $0 == 0 }, "default all-off config yields zeroed 3944-byte blob")

    var structConfig = SBXStatusConfig()
    structConfig.carrierOn = true
    structConfig.carrier = "3106移动"
    structConfig.secondaryCarrierOn = true
    structConfig.secondaryCarrier = "副卡联通"
    structConfig.timeOn = true
    structConfig.time = "09:41"
    structConfig.batteryOn = true
    structConfig.battery = 87
    structConfig.gsmOn = true
    structConfig.gsmBars = 3
    structConfig.secondaryGsmOn = true
    structConfig.secondaryGsmBars = 2
    structConfig.wifiOn = true
    structConfig.wifiBars = 2

    let structData = SBXStatusCore.serialize(structConfig)
    expect(structData.count == 3944, "configured struct size 3944")
    expect(structData[46] & UInt8(1 << 6) != 0, "overrideServiceString bit set at byte 46 bit 6")
    expect(structData[46] & UInt8(1 << 7) != 0, "overrideSecondaryServiceString bit set at byte 46 bit 7")
    expect(structData[46] & UInt8(1 << 0) != 0, "overrideTimeString bit set at byte 46 bit 0")
    expect(structData[46] & UInt8(1 << 4) != 0, "overrideGSMSignalStrengthBars bit at byte 46 bit 4")
    expect(structData[47] & UInt8(1 << 6) != 0, "overrideWiFiSignalStrengthBars bit at byte 47 bit 6")
    expect(structData[48] & UInt8(1 << 2) != 0, "overrideBatteryCapacity bit at byte 48 bit 2")
    expect(structData[56] & UInt8(1 << 4) != 0, "overrideSecondaryCellularConfigured bit at byte 56 bit 4")
    expect(structData[SBXStatusCore.offServiceString] == UInt8(ascii: "3"), "serviceString bytes start at file offset 512")
    expect(structData[SBXStatusCore.offTimeString] == UInt8(ascii: "0"), "timeString bytes start at file offset 110")
    expect(structData[SBXStatusCore.offBatteryCapacity] == 87, "batteryCapacity Int32 at offset 2168")
    expect(structData[SBXStatusCore.offGSMBars] == 3, "GSMSignalStrengthBars at offset 504")
    expect(structData[SBXStatusCore.offWiFiBars] == 2, "WiFiSignalStrengthBars at offset 2152")
    expect(structData[3224] & UInt8(1 << 1) != 0, "values.secondaryCellularConfigured bit at byte 3224 bit 1")

    let parsedStruct = SBXStatusCore.parse(structData)
    expect(parsedStruct != nil, "struct parse succeeds for 3944 bytes")
    expect(parsedStruct == structConfig, "struct round-trip restores all classic fields")
    expect(SBXStatusCore.parse(Data(repeating: 0, count: 100)) == nil, "short struct rejected")

    var changedConfig = structConfig
    changedConfig.carrier = "OtherCarrier"
    let changedData = SBXStatusCore.serialize(changedConfig)
    expect(changedData != structData, "changing carrier changes struct bytes")
    expect(changedData[512] != structData[512], "carrier byte change is at offset 512")

    // Unicode boundary validation: 32 Chinese characters = 96 UTF-8 bytes (fits 100-byte buffer).
    let maxChinese = String(repeating: "中", count: 32)
    var boundaryConfig = SBXStatusConfig()
    boundaryConfig.carrierOn = true
    boundaryConfig.carrier = maxChinese
    expect(SBXStatusCore.validationError(for: boundaryConfig) == nil, "32-char Chinese carrier passes validation")
    expect(SBXStatusCore.parse(SBXStatusCore.serialize(boundaryConfig))?.carrier == maxChinese,
           "32-char Chinese carrier round-trips without truncation")

    var tooLongCarrier = boundaryConfig
    tooLongCarrier.carrier = String(repeating: "中", count: 33)
    expect(SBXStatusCore.validationError(for: tooLongCarrier) != nil, "33-char carrier rejected")

    var timeByteOverflow = SBXStatusConfig()
    timeByteOverflow.timeOn = true
    timeByteOverflow.time = String(repeating: "汉", count: 22)
    expect(SBXStatusCore.validationError(for: timeByteOverflow) != nil, "time over 63 UTF-8 bytes rejected")

    // cellularType mapping check
    expect(SBXStatusCore.cellularTypeLabel(for: 10) == "5G", "cellularType 10 = 5G")
    expect(SBXStatusCore.cellularTypeLabel(for: 15) == "5GA", "cellularType 15 = 5GA")
    expect(SBXStatusCore.cellularTypeLabel(for: 11) == "5G+", "cellularType 11 = 5G+")
    expect(SBXStatusCore.cellularTypeLabel(for: 5) == "4G", "cellularType 5 = 4G")
    expect(SBXStatusCore.cellularTypeLabel(for: 6) == "LTE", "cellularType 6 = LTE")
    expect(SBXStatusCore.cellularTypeLabel(for: 14) == "Satellite", "cellularType 14 = Satellite")
    expect(Set(SBXStatusCore.cellularTypeOptions.map { $0.value }).count == 16, "16 distinct cellularType mappings")

    // MARK: 3. iOS 27 .archive binary NSKeyedArchiver

    var archiveConfig = structConfig
    archiveConfig.networkTypeOn = true
    archiveConfig.cellularType = 15
    archiveConfig.hideVPN = true
    archiveConfig.hideLocation = true
    archiveConfig.hideRotationLock = true
    archiveConfig.hideAlarm = true
    archiveConfig.hideRingerSilence = true
    archiveConfig.hideQuietMode = true
    archiveConfig.hideBluetooth = true

    let archiveData = SBXStatusArchiveCore.data(from: archiveConfig)
    expect(archiveData.starts(with: Data("bplist00".utf8)), "StatusBarOverrides.archive is bplist00")
    expect(SBXStatusArchiveCore.validateArchiveBytes(archiveData) == nil, "archive pure preflight passes")

    var archiveFormat: PropertyListSerialization.PropertyListFormat = .xml
    let archiveRoot = try? PropertyListSerialization.propertyList(
        from: archiveData, options: [], format: &archiveFormat
    ) as? [String: Any]
    expect(archiveRoot != nil && archiveFormat == .binary, "archive parses as binary plist")
    expect(archiveRoot?["$archiver"] as? String == "NSKeyedArchiver", "archive $archiver is NSKeyedArchiver")
    expect(archiveRoot?["$top"] is [String: Any], "archive contains $top dictionary")
    let objects = archiveRoot?["$objects"] as? [Any] ?? []
    expect(objects.count > 20, "archive $objects graph populated")
    let classNames = Set(objects.compactMap { ($0 as? [String: Any])?["$classname"] as? String })
    expect(classNames.contains("STStatusBarData"), "archive has STStatusBarData class descriptor")
    expect(classNames.contains("_SBSystemStatusStatusBarOverridesArchiveRecord"), "archive has record class descriptor")
    expect(classNames.contains("STStatusBarDataQuietModeEntry"), "archive has quietMode entry class for hidden focus icon")
    expect(classNames.contains("STStatusBarDataBluetoothEntry"), "archive has bluetooth entry class for hidden bluetooth icon")

    var badMagic = archiveData
    badMagic[6] = UInt8(ascii: "1")
    expect(SBXStatusArchiveCore.validateArchiveBytes(badMagic) != nil, "mutated magic rejected by preflight")
    expect(SBXStatusArchiveCore.validateArchiveBytes(Data("short".utf8)) != nil, "tiny non-plist rejected by preflight")

    // MARK: 4. Badge rules

    expectFalse(SBXBadgeCore.shouldReplaceBadgeBackup(oldValue: "12", newValue: ""),
                "empty new value does not overwrite non-empty backup")
    expectFalse(SBXBadgeCore.shouldReplaceBadgeBackup(oldValue: "12", newValue: nil),
                "nil new value does not overwrite non-empty backup")
    expectFalse(SBXBadgeCore.shouldReplaceBadgeBackup(oldValue: "12", newValue: "0"),
                "zero new value does not overwrite non-empty backup")
    expect(SBXBadgeCore.shouldReplaceBadgeBackup(oldValue: "12", newValue: "99"),
           "non-empty new value replaces backup")
    expect(SBXBadgeCore.shouldReplaceBadgeBackup(oldValue: nil, newValue: ""),
           "initial snapshot allowed when old backup absent")

    let mergedBadges = SBXBadgeCore.mergeBadgeBackups(
        existing: ["com.example.a": "5", "com.example.b": "3"],
        current: ["com.example.a": "", "com.example.b": "8"]
    )
    expect(mergedBadges["com.example.a"] == "5" && mergedBadges["com.example.b"] == "8",
           "mergeBadgeBackups preserves cleared non-empty value and updates new values")
    let mergedAllEmpty = SBXBadgeCore.mergeBadgeBackups(
        existing: ["com.example.a": "5"], current: ["com.example.a": "0"]
    )
    expect(mergedAllEmpty == ["com.example.a": "5"], "all-empty current read keeps non-empty backup")

    expect(SBXBadgeCore.normalizeBadgeInput("  0 ") == "", "input 0 normalizes to clear")
    expect(SBXBadgeCore.normalizeBadgeInput("  42  ") == "42", "input trimmed")
    expect(SBXBadgeCore.decodeBadgeText("\"7\"") == "7", "JSON-quoted badge string decoded")
    expect(SBXBadgeCore.decodeBadgeText("0") == "", "zero badge text decoded as empty")
    expect(SBXBadgeCore.decodeBadgeBLOB(try! PropertyListSerialization.data(fromPropertyList: 9, format: .binary, options: 0)) == "9",
           "plist BLOB badge column decoded")

    expect(SBXBadgeCore.selectBadgesSQL.contains("kvs.value") && SBXBadgeCore.selectBadgesSQL.contains("application_identifier_tab"),
           "badge SELECT SQL uses verified tables/columns")
    expect(SBXBadgeCore.updateBadgeSQL == "UPDATE kvs SET value = ? WHERE application_identifier = ? AND key = ?",
           "badge UPDATE SQL exact parameterized form")
    expect(SBXBadgeCore.deleteAllBadgesSQL.contains("WHERE key IN"), "clear-all SQL scoped by SBApplicationBadgeKey")
    expect(SBXBadgeCore.validBundleID("com.apple.mobilesafari"), "valid bundle ID accepted")
    expectFalse(SBXBadgeCore.validBundleID("invalid..id"), "invalid bundle ID rejected")

    // MARK: 5. WebClip Core rules, plist fields, crop math and FXLayoutCore slot format

    for _ in 0..<20 {
        let id = SBXWebClipCore.generateWebClipID()
        expect(SBXWebClipCore.isValidWebClipID(id), "generated webclip ID is 32 hex chars")
        guard let dirName = SBXWebClipCore.expectedWebClipDirectoryName(forWebClipID: id) else {
            expect(false, "expected directory name generated")
            continue
        }
        expect(SBXWebClipCore.isSafeWebClipDirectoryName(dirName), "generated webclip directory name safe")
        expect(SBXWebClipCore.isExpectedWebClipDirectoryName(dirName, matchingWebClipID: id), "directory name matches exact ID")
        expectFalse(SBXWebClipCore.isExpectedWebClipDirectoryName(dirName, matchingWebClipID: SBXWebClipCore.generateWebClipID()),
                    "mismatched ID rejected")
    }
    expectFalse(SBXWebClipCore.isSafeWebClipDirectoryName("../escape.webclip"), "path traversal name rejected")
    expectFalse(SBXWebClipCore.isSafeWebClipDirectoryName("a/b.webclip"), "slash inside webclip name rejected")
    expectFalse(SBXWebClipCore.isSafeWebClipDirectoryName("abc.webclip"), "non-32-hex ID webclip name rejected")

    let bundleID = "com.apple.mobilesafari"
    let fields = SBXWebClipCore.infoPlist(bundleID: bundleID, title: "Browser")
    expect(fields.count == 8, "WebClip Info.plist has exact 8 keys")
    expect(SBXWebClipCore.infoPlistProblem(fields) == nil, "WebClip Info.plist fields pass validator")
    expect(fields["ApplicationBundleIdentifier"] as? String == bundleID, "ApplicationBundleIdentifier holds original bundle ID")
    expect(fields["FullScreen"] as? Bool == true && fields["URL"] as? String == "", "FullScreen true and URL empty string")
    if let plistData = try? PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0),
       let parsedFields = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] {
        expect(SBXWebClipCore.infoPlistProblem(parsedFields) == nil, "Info.plist binary round-trip keeps valid 8 fields")
    } else {
        expect(false, "Info.plist binary serialization failed")
    }
    var extraFields = fields
    extraFields["ExtraKey"] = true
    expect(SBXWebClipCore.infoPlistProblem(extraFields) != nil, "extra 9th key rejected")
    var badFullScreen = fields
    badFullScreen["FullScreen"] = false
    expect(SBXWebClipCore.infoPlistProblem(badFullScreen) != nil, "FullScreen=false rejected")

    // Crop coverage math across zoom levels and extreme pan values.
    for zoom in [1.0, 1.7, 3.0, 5.0] {
        for pan in [-5000.0, -120.0, 0.0, 120.0, 5000.0] {
            let rect = SBXWebClipCore.destinationDrawRect(
                imageWidth: 2000, imageHeight: 1000, zoom: zoom,
                panX: pan, panY: -pan, canvasSide: 200, outputSide: 180
            )
            expect(rect.x <= 0.001 && rect.y <= 0.001
                  && rect.x + rect.width >= 179.999 && rect.y + rect.height >= 179.999,
                  "crop draw rect covers output square at zoom=\(zoom) pan=\(pan)")
        }
    }

    // FXLayoutCore slot integration: clip string is bare webclipID (verified from IconThemeStore).
    let layoutID = SBXWebClipCore.generateWebClipID()
    let baseLayout: FXLayoutCore.Layout = [
        "iconLists": [[bundleID, "com.example.other"] as [Any]],
        "buttonBar": ["com.example.dock"],
    ]
    expect(FXLayoutCore.structureProblem(baseLayout) == nil, "baseline layout structure valid")

    var themedLayout = baseLayout
    _ = FXLayoutCore.update(&themedLayout, bundle: bundleID, clip: layoutID, wasReplaced: false, hideOriginal: true)
    let displaced = !FXLayoutCore.contains(bundleID, in: themedLayout)
    expect(FXLayoutCore.contains(layoutID, in: themedLayout) && displaced, "hideOriginal=true swaps bundle for bare webclipID")
    expect(FXLayoutCore.structureProblem(themedLayout) == nil, "themed layout structure valid")

    var restoredLayout = themedLayout
    _ = FXLayoutCore.update(&restoredLayout, bundle: bundleID, clip: layoutID, wasReplaced: displaced, hideOriginal: nil)
    expect(FXLayoutCore.contains(bundleID, in: restoredLayout) && !FXLayoutCore.contains(layoutID, in: restoredLayout),
           "hideOriginal=nil restores displaced bundle into clip slot and removes clip")
    expect(FXLayoutCore.structureProblem(restoredLayout) == nil, "restored layout structure valid")

    var addOnlyLayout = baseLayout
    _ = FXLayoutCore.update(&addOnlyLayout, bundle: bundleID, clip: layoutID, wasReplaced: false, hideOriginal: false)
    expect(FXLayoutCore.contains(bundleID, in: addOnlyLayout) && FXLayoutCore.contains(layoutID, in: addOnlyLayout),
           "hideOriginal=false keeps original and adds webclip")
}

// MARK: - Spec 10 extra tests: hlx

// Extra pure tests for HLXCore (invoked from harness main.swift via runExtraHLX()).

private func hlxLooseStrings(in layout: FXLayoutCore.Layout) -> [String] {
    var out: [String] = []
    for rawPage in (layout["iconLists"] as? [Any]) ?? [] {
        for item in (rawPage as? [Any]) ?? [] where item is String {
            out.append(item as! String)
        }
    }
    return out
}

private func hlxFolders(in layout: FXLayoutCore.Layout) -> [[String: Any]] {
    var out: [[String: Any]] = []
    for rawPage in (layout["iconLists"] as? [Any]) ?? [] {
        for item in (rawPage as? [Any]) ?? [] {
            if let dict = item as? [String: Any], HLXCore.isFolderDictionary(dict) {
                out.append(dict)
            }
        }
    }
    return out
}

private func hlxNonFolderDicts(in layout: FXLayoutCore.Layout) -> [[String: Any]] {
    var out: [[String: Any]] = []
    for rawPage in (layout["iconLists"] as? [Any]) ?? [] {
        for item in (rawPage as? [Any]) ?? [] {
            if let dict = item as? [String: Any], !HLXCore.isFolderDictionary(dict) {
                out.append(dict)
            }
        }
    }
    return out
}

private func hlxPageSizes(in layout: FXLayoutCore.Layout) -> [Int] {
    return ((layout["iconLists"] as? [Any]) ?? []).map { ($0 as? [Any])?.count ?? -1 }
}

private func hlxEqualDicts(_ a: [String: Any], _ b: [String: Any]) -> Bool {
    guard let da = try? PropertyListSerialization.data(fromPropertyList: a, format: .binary, options: 0),
          let db = try? PropertyListSerialization.data(fromPropertyList: b, format: .binary, options: 0) else {
        return false
    }
    return da == db
}

private func hlxStringCounter(_ layout: FXLayoutCore.Layout) -> [String: Int] {
    var out: [String: Int] = [:]
    for s in FXLayoutCore.allStringSlotsIncludingFolders(in: layout) { out[s, default: 0] += 1 }
    return out
}

func runExtraHLX() {
    let dock = ["com.apple.mobilesafari", "com.apple.Photos"]
    let widget1: [String: Any] = ["displayName": "Weather", "widgetType": "com.apple.weather", "gridSize": "medium"]
    let widget2: [String: Any] = ["displayName": "Calendar", "widgetType": "com.apple.calendar", "gridSize": "small"]

    // 1. sortAZ / sortZA conservation, widget preservation, Dock immobility.
    let sortInput: HLXCore.Layout = [
        "iconLists": [
            [widget1, "com.test.charlie", "com.test.alpha"],
            ["com.test.bravo", widget2, "com.test.delta"]
        ],
        "buttonBar": dock
    ]
    let sortNames = [
        "com.test.alpha": "Alpha",
        "com.test.bravo": "Bravo",
        "com.test.charlie": "Charlie",
        "com.test.delta": "Delta"
    ]
    if let az = HLXCore.transform(.sortAZ, in: sortInput, namesByBundleID: sortNames) {
        expect(hlxLooseStrings(in: az) == ["com.test.alpha", "com.test.bravo", "com.test.charlie", "com.test.delta"], "HLX sortAZ order")
        expect(FXLayoutCore.multisetsMatch(FXLayoutCore.appBundleMultiset(in: sortInput), FXLayoutCore.appBundleMultiset(in: az)), "HLX sortAZ app multiset conserved")
        expect(hlxStringCounter(sortInput) == hlxStringCounter(az), "HLX sortAZ all strings conserved")
        expect((az["buttonBar"] as? [String]) == dock, "HLX sortAZ Dock unchanged")
        expect(hlxNonFolderDicts(in: az).count == 2, "HLX sortAZ widget dict count preserved")
        let p0 = ((az["iconLists"] as? [Any])?[0] as? [Any]) ?? []
        let p1 = ((az["iconLists"] as? [Any])?[1] as? [Any]) ?? []
        expect(p0.first is [String: Any] && (p0.first as? [String: Any]).flatMap { hlxEqualDicts($0, widget1) } == true, "HLX sortAZ widget1 pinned at slot 0 page 0")
        expect(p1.count >= 2 && (p1[1] as? [String: Any]).flatMap { hlxEqualDicts($0, widget2) } == true, "HLX sortAZ widget2 original index 1 kept")
        expect(FXLayoutCore.structureProblem(az) == nil, "HLX sortAZ structure valid")
    } else {
        expect(false, "HLX sortAZ returned layout")
    }

    if let za = HLXCore.transform(.sortZA, in: sortInput, namesByBundleID: sortNames) {
        expect(hlxLooseStrings(in: za) == ["com.test.delta", "com.test.charlie", "com.test.bravo", "com.test.alpha"], "HLX sortZA order")
        expect(FXLayoutCore.multisetsMatch(FXLayoutCore.appBundleMultiset(in: sortInput), FXLayoutCore.appBundleMultiset(in: za)), "HLX sortZA app multiset conserved")
        expect((za["buttonBar"] as? [String]) == dock, "HLX sortZA Dock unchanged")
        expect(hlxNonFolderDicts(in: za).count == 2, "HLX sortZA widgets kept")
        expect(FXLayoutCore.structureProblem(za) == nil, "HLX sortZA structure valid")
    } else {
        expect(false, "HLX sortZA returned layout")
    }

    // Tie-break by bundleID when display names match; existing folders stay intact in sort.
    let tieInput: HLXCore.Layout = [
        "iconLists": [["com.b.same", "com.a.same"]],
        "buttonBar": dock
    ]
    let tieNames = ["com.b.same": "Same", "com.a.same": "same"]
    let tieSorted = HLXCore.transform(.sortAZ, in: tieInput, namesByBundleID: tieNames)
    expect(tieSorted != nil && hlxLooseStrings(in: tieSorted!) == ["com.a.same", "com.b.same"], "HLX sort deterministic tie-break")

    // 2. groupByInitialLetter rules: A-Z vs #, singleton stays loose, folder dict fields/capacity.
    var groupInput: HLXCore.Layout = [
        "iconLists": [[]],
        "buttonBar": dock
    ]
    var groupNames: [String: String] = [:]
    var allStrings: [String] = []
    for i in 0..<20 {
        let b = "com.alpha.app\(i)"
        allStrings.append(b)
        groupNames[b] = "Apple \(i)"
    }
    // 20 "A" apps -> 3 folder pages capped at 9 (9, 9, 2).
    // Add 2 non-letter (#) apps and 1 singleton Q app.
    allStrings += ["com.num.one", "com.num.two", "com.zoo.one"]
    groupNames["com.num.one"] = "3D Games"
    groupNames["com.num.two"] = "1Password"
    groupNames["com.zoo.one"] = "Zebra Solo"
    groupInput["iconLists"] = [allStrings]
    let grouped = HLXCore.transform(.groupByInitialLetter, in: groupInput, namesByBundleID: groupNames)
    expect(grouped != nil, "HLX group returns layout")
    if let grouped {
        expect(FXLayoutCore.structureProblem(grouped) == nil, "HLX group structureProblem nil")
        expect(FXLayoutCore.multisetsMatch(FXLayoutCore.appBundleMultiset(in: groupInput), FXLayoutCore.appBundleMultiset(in: grouped)), "HLX group multiset conserved")
        expect((grouped["buttonBar"] as? [String]) == dock, "HLX group Dock untouched")
        let folders = hlxFolders(in: grouped)
        expect(folders.count == 2, "HLX group created A and # folders only (2)")
        var folderNames = Set<String>()
        var folderCounts: [Int] = []
        for f in folders {
            if let name = f["displayName"] as? String { folderNames.insert(name) }
            expect(f["listType"] as? String == "folder", "HLX folder listType is folder")
            expect(f.keys.sorted() == ["displayName", "iconLists", "listType"], "HLX folder dict fields exact")
            let inner = (f["iconLists"] as? [Any]) ?? []
            let pageLens = inner.map { ($0 as? [Any])?.count ?? -1 }
            for n in pageLens { folderCounts.append(n); expect(n >= 1 && n <= 9, "HLX folder inner page <= 9 slots") }
        }
        expect(folderNames == Set(["A", "#"]), "HLX group folder displayNames A and #")
        expect(folderCounts.contains(9) && folderCounts.contains(2), "HLX A group split 9/9/2")
        expect(hlxLooseStrings(in: grouped) == ["com.zoo.one"], "HLX singleton Q/Z stays loose icon not 1-app folder")
    }

    // ecca864 rule: target app letters already inside another folder -> dissolve then regroup.
    let existingFolder = HLXCore.makeFolder(displayName: "MixedOld", strings: ["com.a.three", "com.b.one"], pageCapacity: 9)
    let overlapInput: HLXCore.Layout = [
        "iconLists": [["com.a.one", existingFolder, "com.a.two", widget1]],
        "buttonBar": dock
    ]
    let overlapNames = [
        "com.a.one": "A1", "com.a.two": "A2", "com.a.three": "A3",
        "com.b.one": "B1"
    ]
    if let regrouped = HLXCore.transform(.groupByInitialLetter, in: overlapInput, namesByBundleID: overlapNames) {
        let folders = hlxFolders(in: regrouped)
        expect(FXLayoutCore.multisetsMatch(FXLayoutCore.appBundleMultiset(in: overlapInput), FXLayoutCore.appBundleMultiset(in: regrouped)), "HLX ecca864 overlap app multiset conserved")
        expect(hlxStringCounter(overlapInput) == hlxStringCounter(regrouped), "HLX ecca864 overlap all strings conserved")
        expect(folders.count == 1 && folders.first?["displayName"] as? String == "A", "HLX ecca864 dissolved old MixedOld folder and regrouped A")
        if let f0 = folders.first {
            let inner = (f0["iconLists"] as? [Any]) ?? []
            let innerStrings = inner.flatMap { ($0 as? [Any]) ?? [] }.compactMap { $0 as? String }
            expect(Set(innerStrings) == Set(["com.a.one", "com.a.two", "com.a.three"]), "HLX ecca864 A folder has all 3 A apps")
        }
        expect(hlxLooseStrings(in: regrouped).contains("com.b.one"), "HLX leftover B1 preserved as loose icon")
        expect(FXLayoutCore.structureProblem(regrouped) == nil, "HLX ecca864 regroup structure valid")
    } else {
        expect(false, "HLX ecca864 regroup returned layout")
    }

    // Non-folder widget dict with listType != folder and inner iconLists must not be dissolved.
    let smartStackWidget: [String: Any] = [
        "listType": "smartStack",
        "displayName": "Stack",
        "items": ["w1", "w2"]
    ]
    let smartInput: HLXCore.Layout = [
        "iconLists": [["com.a.one", smartStackWidget, "com.a.two"]],
        "buttonBar": []
    ]
    if let smartOut = HLXCore.transform(.sortAZ, in: smartInput, namesByBundleID: overlapNames) {
        expect(hlxNonFolderDicts(in: smartOut).count == 1, "HLX non-folder listType widget preserved in sort")
        expect(FXLayoutCore.multisetsMatch(FXLayoutCore.appBundleMultiset(in: smartInput), FXLayoutCore.appBundleMultiset(in: smartOut)), "HLX smartInput multiset")
    } else {
        expect(false, "HLX sort with smartStack-style widget returned layout")
    }

    // 3. ungroupAllFolders: multi-inner-page folders expanded to page end, widgets kept.
    let bigFolder = HLXCore.makeFolder(displayName: "Big", strings: (0..<14).map { "com.folder.app\($0)" })
    let ungroupInput: HLXCore.Layout = [
        "iconLists": [
            ["com.loose.first", bigFolder, widget1],
            ["com.loose.second"]
        ],
        "buttonBar": dock
    ]
    if let ungrouped = HLXCore.transform(.ungroupAllFolders, in: ungroupInput) {
        expect(hlxFolders(in: ungrouped).isEmpty, "HLX ungroup removes every folder dict")
        expect(FXLayoutCore.multisetsMatch(FXLayoutCore.appBundleMultiset(in: ungroupInput), FXLayoutCore.appBundleMultiset(in: ungrouped)), "HLX ungroup app multiset conserved")
        expect(hlxStringCounter(ungroupInput) == hlxStringCounter(ungrouped), "HLX ungroup all strings conserved")
        expect(hlxLooseStrings(in: ungrouped).count == 16, "HLX ungroup 16 loose strings")
        expect(hlxLooseStrings(in: ungrouped).first == "com.loose.first" && hlxLooseStrings(in: ungrouped).last == "com.folder.app13", "HLX ungroup folder members appended after loose items")
        expect(hlxNonFolderDicts(in: ungrouped).count == 1, "HLX ungroup widget dict kept")
        expect((ungrouped["buttonBar"] as? [String]) == dock, "HLX ungroup Dock untouched")
        expect(hlxPageSizes(in: ungrouped).allSatisfy { $0 > 0 && $0 <= 20 }, "HLX ungroup page sizes <= 20 and non-empty")
        expect(FXLayoutCore.structureProblem(ungrouped) == nil, "HLX ungroup structureProblem nil")
    } else {
        expect(false, "HLX ungroup returned layout")
    }

    // 4. Pure pagination: original page caps, overflow caps, widget anchors, empty removal.
    let pagMovable: [Any] = (0..<30).map { "com.page.app\($0)" }
    let pagWidgets = [
        HLXCore.WidgetAnchor(page: 0, index: 0, item: widget1),
        HLXCore.WidgetAnchor(page: 2, index: 1, item: widget2)
    ]
    let paged = HLXCore.paginatePreservingWidgets(
        movable: pagMovable,
        widgets: pagWidgets,
        originalPageLengths: [5, 3, 4],
        defaultPageCapacity: 20
    )
    expect(paged.first?.count == 5, "HLX paginate original page 0 cap 5 (1 widget + 4 strings)")
    expect((paged.first?.first as? [String: Any]).flatMap { hlxEqualDicts($0, widget1) } == true, "HLX paginate page 0 widget at index 0")
    expect(paged.count >= 4, "HLX paginate overflow pages created")
    expect(paged.dropFirst(3).allSatisfy { $0.count <= 20 }, "HLX paginate overflow pages <= 20")
    expect(paged.allSatisfy { !$0.isEmpty }, "HLX paginate no empty pages")
    var foundWidget2 = false
    for (idx, page) in paged.enumerated() where idx >= 2 {
        if page.contains(where: { ($0 as? [String: Any]).flatMap { hlxEqualDicts($0, widget2) } == true }) { foundWidget2 = true }
    }
    expect(foundWidget2, "HLX paginate widget2 still present on its original page")

    // Page capacity 20 overflow when ungrouping large folders from one full page.
    var twentyApps = (0..<20).map { "com.full.app\($0)" }
    let smallFolder = HLXCore.makeFolder(displayName: "Small", strings: ["com.extra.a", "com.extra.b", "com.extra.c"])
    twentyApps.append(contentsOf: [])
    let fullPageInput: HLXCore.Layout = ["iconLists": [twentyApps + [smallFolder]]]
    if let ungroupedFull = HLXCore.transform(.ungroupAllFolders, in: fullPageInput) {
        expect(hlxPageSizes(in: ungroupedFull) == [20, 3], "HLX ungroup 20-cap page splits 20 + 3")
        expect(FXLayoutCore.structureProblem(ungroupedFull) == nil, "HLX ungroup 20+3 structure valid")
    } else {
        expect(false, "HLX ungroup 20+3 returned layout")
    }

    // 5. Folder nesting / malformed structure safety.
    let nestedInner = HLXCore.makeFolder(displayName: "Inner", strings: ["com.nested.a", "com.nested.b"])
    let outerDict: [String: Any] = ["displayName": "Outer", "iconLists": [[nestedInner]]]
    let nestedRoot: HLXCore.Layout = ["iconLists": [[outerDict]]]
    expect(FXLayoutCore.structureProblem(nestedRoot) != nil, "HLX structureProblem rejects nested folders")
    expect(FXLayoutCore.structureProblem(["iconLists": [[], ["com.ok.a"]]] as HLXCore.Layout) == nil, "HLX structureProblem allows non-last empty page")
    expect(FXLayoutCore.structureProblem(["iconLists": [["com.ok.a"], []]] as HLXCore.Layout) != nil, "HLX structureProblem rejects empty last page")
    expect(HLXCore.transform(.sortAZ, in: ["buttonBar": []], namesByBundleID: [:]) == nil, "HLX missing iconLists returns nil not dirty layout")
    let malformedPages: HLXCore.Layout = ["iconLists": ["not-an-array"]]
    expect(HLXCore.transform(.ungroupAllFolders, in: malformedPages) == nil, "HLX non-array page returns nil")
    let nestedOut = HLXCore.transform(.sortAZ, in: nestedRoot)
    expect(nestedOut != nil && FXLayoutCore.structureProblem(nestedOut!) != nil, "HLX pre-existing nested-folder invalidity surfaced for Store guard (never written)")

    // 6. Snapshot uninstall filter: only validBundleID && uninstalled, WebClip/widget kept, pages compacted.
    let uninstallFolder = HLXCore.makeFolder(displayName: "Gone", strings: ["com.gone.folder1", "com.gone.folder2"])
    let mixedFolder = HLXCore.makeFolder(displayName: "Mixed", strings: ["com.installed.one", "com.gone.folder3"])
    let restoreLayout: HLXCore.Layout = [
        "iconLists": [
            ["com.installed.one", "webclip-token", widget1],
            [uninstallFolder, mixedFolder, "com.gone.last"]
        ],
        "buttonBar": ["com.apple.mobilesafari", "com.gone.dock"]
    ]
    let installedSet: Set<String> = ["com.installed.one", "com.apple.mobilesafari"]
    let filtered = HLXCore.removingUninstalledApps(from: restoreLayout, installedBundleIDs: installedSet)
    expect(filtered.removedCount == 5, "HLX uninstall filter removed exact 5 uninstalled bundle slots (incl folders & Dock)")
    expect(FXLayoutCore.structureProblem(filtered.layout) == nil, "HLX uninstall filter structureProblem nil (empty last page compacted)")
    expect((filtered.layout["buttonBar"] as? [String]) == ["com.apple.mobilesafari"], "HLX uninstall filter Dock uninstalled removed installed kept")
    expect(hlxFolders(in: filtered.layout).count == 1, "HLX uninstall filter removed fully-uninstalled folder dict")
    expect(hlxFolders(in: filtered.layout).first.flatMap { HLXCore.folderStrings($0) } == ["com.installed.one"], "HLX uninstall filter folder kept installed member")
    expect(hlxLooseStrings(in: filtered.layout).contains("webclip-token"), "HLX uninstall filter non-validBundleID WebClip string kept")
    expect(hlxNonFolderDicts(in: filtered.layout).count == 1, "HLX uninstall filter widget dict untouched")
    let untouchedFilter = HLXCore.removingUninstalledApps(from: restoreLayout, installedBundleIDs: Set(["com.installed.one", "com.apple.mobilesafari", "com.gone.folder1", "com.gone.folder2", "com.gone.folder3", "com.gone.last", "com.gone.dock"]))
    expect(untouchedFilter.removedCount == 0 && FXLayoutCore.layoutSignature(untouchedFilter.layout) == FXLayoutCore.layoutSignature(restoreLayout), "HLX uninstall filter no-op preserves signature")

    // 7. Snapshot naming validation and dedupe rules.
    expect(HLXCore.sanitizedSnapshotName("  我的布局  ") == "我的布局", "HLX name trim")
    expect(HLXCore.sanitizedSnapshotName("a/b\\c\nd\re\u{0}f") == "abcdef", "HLX name strips slash backslash newline control chars")
    expect(HLXCore.sanitizedSnapshotName("   \n ") == nil, "HLX blank name rejected")
    expect(HLXCore.sanitizedSnapshotName("..") == nil, "HLX dotdot name rejected")
    let forty = String(repeating: "a", count: 40)
    let fortyOne = String(repeating: "a", count: 41)
    expect(HLXCore.sanitizedSnapshotName(forty) == forty, "HLX 40-char name accepted")
    expect(HLXCore.sanitizedSnapshotName(fortyOne) == nil, "HLX 41-char name rejected")
    let dedup1 = HLXCore.uniqueSnapshotName("布局", existingNames: ["布局"])
    let dedup2 = HLXCore.uniqueSnapshotName("布局", existingNames: ["布局", "布局 (2)"])
    expect(dedup1 == "布局 (2)" && dedup2 == "布局 (3)", "HLX unique name suffix rule")
    let longBase = String(repeating: "长", count: 40)
    let dedupLong = HLXCore.uniqueSnapshotName(longBase, existingNames: [longBase])
    expect(dedupLong.count <= 40 && dedupLong.hasSuffix("(2)"), "HLX long unique name respects 40-char cap with suffix")

    // 8. HLXLayoutSnapshotMeta Codable round-trip and UUID fileName safety.
    let metaID = UUID()
    let meta = HLXLayoutSnapshotMeta(
        id: metaID,
        name: "周末布局",
        createdAt: Date(timeIntervalSince1970: 1_700_000_123.456),
        fileName: HLXCore.snapshotFileName(for: metaID),
        appCount: 42
    )
    do {
        let encoded = try JSONEncoder().encode(meta)
        let decoded = try JSONDecoder().decode(HLXLayoutSnapshotMeta.self, from: encoded)
        expect(decoded == meta, "HLX snapshot meta Codable round-trip Equatable")
        expect(meta.fileName.contains("/") == false && meta.fileName.contains("..") == false, "HLX meta fileName has no slash or dotdot")
        expect(HLXCore.isSafeSnapshotFileName(meta.fileName), "HLX isSafeSnapshotFileName accepts UUID plist")
        expectFalse(HLXCore.isSafeSnapshotFileName("../escape.plist"), "HLX isSafeSnapshotFileName rejects path traversal")
        expectFalse(HLXCore.isSafeSnapshotFileName("sub/dir.plist"), "HLX isSafeSnapshotFileName rejects subdir slash")
    } catch {
        expect(false, "HLX meta Codable threw \(error)")
    }
}

// MARK: - Spec 10 extra tests: kpz

// Package G6 (KPZ) standalone tests: run from a harness copy of main.swift
// via `runExtraKPZ()` (only depends on `expect` / `expectFalse` helpers).
func runExtraKPZ() {
    // MARK: 1. TelephonyUI numeric directory sorting & newest selection

    let dirs = ["TelephonyUI-10", "TelephonyUI-9", "TelephonyUI-2", "OtherDir"]
    let sortedDirs = KPZKeypadCore.sortTelephonyUIDirectories(dirs)
    expect(sortedDirs == ["TelephonyUI-2", "TelephonyUI-9", "TelephonyUI-10", "OtherDir"],
           "KPZ: TelephonyUI directories sort numerically ascending with non-numeric last")
    expect(KPZKeypadCore.sortTelephonyUIDirectories(["TelephonyUI-10", "TelephonyUI-9"]).last == "TelephonyUI-10",
           "KPZ: TelephonyUI-10 comes after TelephonyUI-9 so .last picks newest")
    expect(KPZKeypadCore.preferredTelephonyDirectoryName(in: ["TelephonyUI-9", "TelephonyUI-10"]) == "TelephonyUI-10",
           "KPZ: preferredTelephonyDirectoryName avoids lexicographic TelephonyUI-9 trap")
    expect(KPZKeypadCore.preferredTelephonyDirectoryName(in: ["TelephonyUI-10", "TelephonyUI-12", "TelephonyUI-8"]) == "TelephonyUI-12",
           "KPZ: preferredTelephonyDirectoryName picks highest numeric cache version")
    expect(KPZKeypadCore.preferredTelephonyDirectoryName(in: ["TelephonyUI", "Misc"]) == "TelephonyUI",
           "KPZ: unsuffixed TelephonyUI fallback works")
    expect(KPZKeypadCore.preferredTelephonyDirectoryName(in: ["Misc"]) == nil,
           "KPZ: non-TelephonyUI directories never match")

    // MARK: 2. Filename parsing (trailing index, @2x/@3x, upstream dialer token)

    func expectParse(_ input: String, _ prefix: String, _ index: Int, _ label: String) {
        let parsed = KPZKeypadCore.parseTelephonyFileName(input)
        expect(parsed != nil, "KPZ: parseTelephonyFileName non-nil for \(label)")
        if let parsed {
            expect(parsed.prefix == prefix && parsed.index == index,
                   "KPZ: parseTelephonyFileName \(label) -> (\(prefix), \(index)), got (\(parsed.prefix), \(parsed.index))")
        }
    }
    expectParse("0", "", 0, "bare 0")
    expectParse("9", "", 9, "bare 9")
    expectParse("10", "", 10, "bare 10")
    expectParse("other-0", "other-", 0, "bare other-0")
    expectParse("other-10", "other-", 10, "bare other-10")
    expectParse("other-0.png", "other-", 0, "other-0.png")
    expectParse("other-10@3x.png", "other-", 10, "other-10@3x.png")
    expectParse("zh-Hans-9@2x.png", "zh-Hans-", 9, "zh-Hans-9@2x.png")
    expectParse("zh-Hans-10@3x.png", "zh-Hans-", 10, "zh-Hans-10@3x.png")
    expectParse("zh-Hans-12.png", "zh-Hans-", 12, "zh-Hans-12.png")
    expectParse("other-7.PNG", "other-", 7, "uppercase PNG extension")
    expect(KPZKeypadCore.parseTelephonyFileName("plainkey.png") == nil,
           "KPZ: filename without trailing digits returns nil")
    expect(KPZKeypadCore.parseTelephonyFileName("") == nil,
           "KPZ: empty filename returns nil")

    if let token = KPZKeypadCore.parseDialerKeyToken("en-2-A B C--mask.png") {
        expect(token.prefix == "en" && token.keyToken == "2", "KPZ: upstream token parse en-2")
    } else {
        expect(false, "KPZ: parseDialerKeyToken failed on en-2-A B C--mask.png")
    }
    if let token = KPZKeypadCore.parseDialerKeyToken("other-1---white.png") {
        expect(token.prefix == "other" && token.keyToken == "1", "KPZ: upstream token parse other-1")
    } else {
        expect(false, "KPZ: parseDialerKeyToken failed on other-1---white.png")
    }
    if let token = KPZKeypadCore.parseDialerKeyToken("zh-Hans-2-A B C--mask.png") {
        expect(token.prefix == "zh-Hans" && token.keyToken == "2", "KPZ: upstream token parse zh-Hans-2")
    } else {
        expect(false, "KPZ: parseDialerKeyToken failed on zh-Hans-2")
    }
    if let token = KPZKeypadCore.parseDialerKeyToken("en-*---mask.png") {
        expect(token.prefix == "en" && token.keyToken == "*", "KPZ: star dialer token parsed")
    } else {
        expect(false, "KPZ: star dialer token failed")
    }
    expect(KPZKeypadCore.parseDialerKeyToken("other-1---mask.jpg") == nil,
           "KPZ: dialer parser only accepts PNG filenames")

    // `other-` priority and prefix ordering
    let prefixesZh = KPZKeypadCore.candidatePrefixes(
        discovered: ["zh-Hans", "en", "other"],
        preferredLanguages: ["zh-Hans-CN", "en-US"],
        savedPrefix: "en"
    )
    expect(prefixesZh.first == "other" && KPZKeypadCore.isOtherPrefix(prefixesZh[0]),
           "KPZ: other- prefix is prioritized first")
    expect(prefixesZh.contains("zh-Hans") && prefixesZh.contains("en"),
           "KPZ: discovered and locale prefixes are retained")
    expect(prefixesZh.filter { $0 == "other" }.count == 1,
           "KPZ: candidate prefixes are deduplicated")
    expect(KPZKeypadCore.isOtherPrefix("other-custom"), "KPZ: other-custom recognized as other- prefix")

    // Only existing files matched; never synthesize non-existent names
    let existing = ["other-1---mask.png", "en-1---mask.png", "other-1---mask.jpg"]
    let matchedOther = KPZKeypadCore.matchingExistingFileNames(
        keyFragment: "-1-",
        variantSuffixes: ["--mask.png", "--white.png"],
        prefixes: prefixesZh,
        existingFileNames: existing
    )
    expect(matchedOther == ["other-1---mask.png", "en-1---mask.png"],
           "KPZ: matchingExistingFileNames prioritizes other- PNG and returns only existing PNGs (never creates --white)")
    let onlyOtherMatched = KPZKeypadCore.matchingExistingFileNames(
        keyFragment: "-1-",
        variantSuffixes: ["--mask.png", "--white.png"],
        prefixes: prefixesZh,
        existingFileNames: ["other-1---mask.png"]
    )
    expect(onlyOtherMatched == ["other-1---mask.png"],
           "KPZ: when only other- PNG exists, non-existing en variant is never synthesized")
    expect(matchedOther.allSatisfy { existing.contains($0) },
           "KPZ: every matched filename comes from existing directory listing")
    expect(KPZKeypadCore.matchingExistingFileNames(
        keyFragment: "-2-A B C",
        variantSuffixes: ["--mask.png"],
        prefixes: ["other", "en"],
        existingFileNames: []
    ).isEmpty, "KPZ: empty cache directory yields zero replaceable files (no invented keys)")

    // MARK: 3. PNG magic header validation

    let pngHeaderOnly = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let pngWithBody = pngHeaderOnly + Data(repeating: 0xAB, count: 120)
    let jpegData = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
    expect(KPZKeypadCore.isValidPNGHeader(pngHeaderOnly), "KPZ: exact 8-byte PNG signature accepted")
    expect(KPZKeypadCore.isValidPNGHeader(pngWithBody), "KPZ: PNG magic + body accepted")
    expectFalse(KPZKeypadCore.isValidPNGHeader(jpegData), "KPZ: JPEG magic rejected by PNG header check")
    expectFalse(KPZKeypadCore.isValidPNGHeader(Data()), "KPZ: 0-byte placeholder Data rejected")
    expectFalse(KPZKeypadCore.isValidPNGHeader(pngHeaderOnly.prefix(7)), "KPZ: 7-byte truncated PNG header rejected")
    expectFalse(KPZKeypadCore.isValidPNGHeader(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x00])),
                "KPZ: corrupted 8th byte rejected")

    // MARK: 4. Exact target pixel geometry (no legacy 80% shrink / fixed size)

    let exactSize = KPZKeypadCore.targetPixelSize(originalPixelWidth: 165, originalPixelHeight: 53)
    expect(exactSize.width == 165 && exactSize.height == 53,
           "KPZ: target pixel size matches original PNG pixelWidth/pixelHeight without 80% scaling")
    let fallbackSize = KPZKeypadCore.targetPixelSize(originalPixelWidth: 0, originalPixelHeight: 0, fallbackWidth: 80, fallbackHeight: 30)
    expect(fallbackSize.width == 80 && fallbackSize.height == 30,
           "KPZ: targetPixelSize uses positive fallback when original dimensions unavailable")

    // MARK: 5. RegionCode-only switch (RegionCode = h63QSdBCiT/z0WU6rdQv6Q, String "LL")

    let regionCodeKey = KPZRegionCodeCore.regionCodeKey
    let regionInfoKey = "zHeENZu+wbg7PUprwNwBWg"
    let legacyRegionInfoKey = "yK+xavymRGZ3xWc1tb8XDg"
    let modelNumberKey = "97JDvERpVwO+GHtthIh7hA"

    expect(KPZRegionCodeCore.regionCodeKey == regionCodeKey && regionCodeKey == "h63QSdBCiT/z0WU6rdQv6Q",
           "KPZ: countryCode-only key is RegionCode (h63QSdBCiT/z0WU6rdQv6Q), not siriMode or regionInfo")
    expect(GestaltBootSafetyPolicy.classify(regionCodeKey) == .runtime,
           "KPZ: RegionCode classifies as runtime key")
    let realPolicyAllows: Bool
    if case .allow = GestaltBootSafetyPolicy.decideValueWrite(key: regionCodeKey) {
        realPolicyAllows = true
    } else {
        realPolicyAllows = false
    }
    expect(realPolicyAllows, "KPZ: decideValueWrite allows RegionCode string writes")

    let baseExtra: [String: Any] = [
        regionCodeKey: "CH",
        regionInfoKey: "CH/A",
        legacyRegionInfoKey: "CH/A",
        modelNumberKey: "A3101",
        "unrelated.keep": "untouched",
    ]

    expect(KPZRegionCodeCore.currentBool(inCacheExtra: baseExtra) == false,
           "KPZ: currentBool false when RegionCode is CH")
    let enabledExtra = KPZRegionCodeCore.makeWritePlan(
        enable: true,
        cacheExtra: baseExtra,
        canApplyPolicy: realPolicyAllows
    ).applying(to: baseExtra)
    expect(KPZRegionCodeCore.currentBool(inCacheExtra: enabledExtra) == true,
           "KPZ: currentBool true after enabling (RegionCode == LL)")
    expect(enabledExtra[regionCodeKey] as? String == "LL",
           "KPZ: enable writes String LL into RegionCode")

    // Toggle on: only one key changes; sales suffix / regulatory / modelNumber untouched
    let onPlan = KPZRegionCodeCore.makeWritePlan(
        enable: true,
        cacheExtra: baseExtra,
        canApplyPolicy: true
    )
    expect(onPlan.changedKeys == [regionCodeKey],
           "KPZ: enable plan touches ONLY RegionCode key")
    expect(onPlan.values[regionCodeKey] == "LL",
           "KPZ: enable plan value is LL")
    let appliedOn = onPlan.applying(to: baseExtra)
    expect((appliedOn as NSDictionary).count == (baseExtra as NSDictionary).count,
           "KPZ: applying plan adds/removes zero keys")
    expect(appliedOn[regionInfoKey] as? String == "CH/A"
        && appliedOn[legacyRegionInfoKey] as? String == "CH/A"
        && appliedOn[modelNumberKey] as? String == "A3101"
        && appliedOn["unrelated.keep"] as? String == "untouched",
           "KPZ: regionInfo / sysconfig / modelNumber / unrelated keys stay byte-identical")

    // Policy deny: no write operations produced
    let deniedPlan = KPZRegionCodeCore.makeWritePlan(
        enable: true,
        cacheExtra: baseExtra,
        canApplyPolicy: false
    )
    expect(deniedPlan.isEmpty && deniedPlan.changedKeys.isEmpty,
           "KPZ: policy-denied plan is empty (no write operations)")
    let appliedDenied = deniedPlan.applying(to: baseExtra)
    expect(appliedDenied[regionCodeKey] as? String == "CH"
        && (appliedDenied as NSDictionary).isEqual(to: baseExtra),
           "KPZ: applying policy-denied plan leaves dictionary unchanged")

    // Missing key in CacheExtra: never invent new keys even when policy allows
    let missingKeyExtra: [String: Any] = [
        regionInfoKey: "CH/A",
        legacyRegionInfoKey: "CH/A",
    ]
    let missingPlan = KPZRegionCodeCore.makeWritePlan(
        enable: true,
        cacheExtra: missingKeyExtra,
        canApplyPolicy: true
    )
    expect(missingPlan.isEmpty && missingPlan.applying(to: missingKeyExtra)[regionCodeKey] == nil,
           "KPZ: missing RegionCode key is never invented (07-00 rule)")

    // Disable: restores baseline non-LL code; polluted baseline "LL" must NOT bounce back ON
    let offPlan = KPZRegionCodeCore.makeWritePlan(
        enable: false,
        cacheExtra: appliedOn,
        baselineCountryCode: "CH",
        canApplyPolicy: true
    )
    let appliedOff = offPlan.applying(to: appliedOn)
    expect(appliedOff[regionCodeKey] as? String == "CH"
        && KPZRegionCodeCore.currentBool(inCacheExtra: appliedOff) == false,
           "KPZ: disable restores baseline CH and switch state turns off")
    expect(appliedOff[regionInfoKey] as? String == "CH/A"
        && appliedOff[modelNumberKey] as? String == "A3101",
           "KPZ: disable still leaves sales suffix and regulatory model untouched")

    let pollutedOffPlan = KPZRegionCodeCore.makeWritePlan(
        enable: false,
        cacheExtra: appliedOn,
        baselineCountryCode: "LL",
        canApplyPolicy: true
    )
    let appliedPollutedOff = pollutedOffPlan.applying(to: appliedOn)
    expect(appliedPollutedOff[regionCodeKey] as? String == "CH"
        && KPZRegionCodeCore.currentBool(inCacheExtra: appliedPollutedOff) == false,
           "KPZ: polluted baseline LL never restores LL on disable (upstream ca53c13 bug fix)")

    // Boolean snapshot helper true/false semantics
    expect(KPZRegionCodeCore.resolveBoolToggleValue(canApplyPolicy: true, keyExists: true, currentValue: false, targetValue: true) == true,
           "KPZ: boolean helper allows false -> true")
    expect(KPZRegionCodeCore.resolveBoolToggleValue(canApplyPolicy: true, keyExists: true, currentValue: true, targetValue: false) == false,
           "KPZ: boolean helper allows true -> false")
    expect(KPZRegionCodeCore.resolveBoolToggleValue(canApplyPolicy: false, keyExists: true, currentValue: false, targetValue: true) == nil,
           "KPZ: boolean helper refuses when policy denies")
    expect(KPZRegionCodeCore.resolveBoolToggleValue(canApplyPolicy: true, keyExists: false, currentValue: false, targetValue: true) == nil,
           "KPZ: boolean helper refuses when key does not exist")
}

// MARK: - Spec 10 extra tests: asx

/// Package G7 (ASX) policy tests — invoked by the /tmp harness main.swift.
func runExtraASX() {
    // MARK: Sniffer keyword / feature library
    expect(ASXSnifferCore.lexicalFingerprints.count == 31,
           "ASX sniffer ports all 31 upstream lexical fingerprints verbatim")
    expect(ASXSnifferCore.lexicalSDKTokens.contains { $0 == "gdt" } &&
           ASXSnifferCore.lexicalSDKTokens.contains { $0 == "csj_" } &&
           ASXSnifferCore.lexicalSDKTokens.contains { $0 == "ksad" } &&
           ASXSnifferCore.lexicalSDKTokens.contains { $0 == "pangle" } &&
           ASXSnifferCore.lexicalSDKTokens.contains { $0 == "splash" },
           "ASX upstream fingerprints include GDT, CSJ, KSAd, Pangle and splash")
    expect(ASXSnifferCore.forbiddenDirNames.contains("wcdb") &&
           ASXSnifferCore.forbiddenDirNames.contains("drafts") &&
           ASXSnifferCore.forbiddenDirNames.contains("chat"),
           "ASX forbidden directory names include upstream database/chat/draft guards")

    // Obvious ad directories score positive.
    let gdtScore = ASXSnifferCore.scoreCandidate(
        name: "gdt_ads",
        relativePath: "Library/Caches/gdt_ads",
        byteSize: 2 * 1024 * 1024,
        fileCount: 12,
        keywords: ["gdt"]
    )
    expect(gdtScore > 0, "ASX Library/Caches/gdt_ads scores positive")
    expect(ASXSnifferCore.scoreCandidate(
        name: "gdt_ads",
        relativePath: "Library/Caches/gdt_ads",
        byteSize: 2 * 1024 * 1024,
        fileCount: 12,
        keywords: []
    ) > 0, "ASX gdt_ads also scores via built-in upstream GDT fingerprint")

    expect(ASXSnifferCore.evaluateCandidate(
        name: "gdt_ads",
        relativePath: "Library/Caches/gdt_ads",
        byteSize: 1_500_000,
        fileCount: 8,
        imageCount: 3,
        videoCount: 1
    ) != nil, "ASX evaluateCandidate accepts media-bearing GDT cache")

    let admobScore = ASXSnifferCore.scoreCandidate(
        name: "admob_cache_v2",
        relativePath: "Library/Caches/admob_cache_v2",
        byteSize: 600_000,
        fileCount: 4,
        keywords: ["admob"]
    )
    expect(admobScore > 0, "ASX custom AdMob keyword scores candidate")

    // Rejections: CoreData, Documents, container roots, .app, system caches.
    expectFalse(ASXSnifferCore.isExcludedPath(name: "CoreData", relativePath: "Library/Application Support/CoreData") == false,
                "ASX CoreData is explicitly blacklisted")
    expect(ASXSnifferCore.scoreCandidate(
        name: "CoreData",
        relativePath: "Library/Application Support/CoreData",
        byteSize: 50_000_000,
        fileCount: 20,
        keywords: []
    ) == 0, "ASX normal database directory CoreData gets zero score")
    expect(ASXSnifferCore.evaluateCandidate(
        name: "CoreData",
        relativePath: "Library/Application Support/CoreData",
        byteSize: 50_000_000,
        fileCount: 20,
        imageCount: 0,
        videoCount: 0
    ) == nil, "ASX CoreData never evaluates to an ad candidate")

    for rejectedRoot in ["", ".", "/", "Documents", "Documents/AdCache", "Documents/WBAdCache"] {
        expectFalse(ASXSnifferCore.isWithinAllowedParentRoot(relativePath: rejectedRoot),
                    "ASX root/Documents path is outside whitelist parent roots: \(rejectedRoot)")
        expect(ASXSnifferCore.scoreCandidate(
            name: (rejectedRoot as NSString).lastPathComponent,
            relativePath: rejectedRoot,
            byteSize: 20_000_000,
            fileCount: 30,
            keywords: ["adsdk"]
        ) == 0, "ASX root/Documents candidate scores zero: \(rejectedRoot)")
    }

    expectFalse(ASXSnifferCore.isWithinAllowedParentRoot(relativePath: "Library/Caches"),
                "ASX Library/Caches root itself is rejected")
    expectFalse(ASXSnifferCore.isWithinAllowedParentRoot(relativePath: "Library/Caches/a/b/c/d"),
                "ASX depth > 3 below whitelist root is rejected")
    expect(ASXSnifferCore.isWithinAllowedParentRoot(relativePath: "Library/Application Support/adsdk/cache"),
           "ASX Library/Application Support ad SDK subdir is in whitelist")

    expect(ASXSnifferCore.scoreCandidate(
        name: "AdCache",
        relativePath: "Library/Caches/SomeGame.app/AdCache",
        byteSize: 10_000_000,
        fileCount: 20,
        keywords: ["adcache"]
    ) == 0, "ASX .app bundle internal AdCache is excluded")
    expect(ASXSnifferCore.scoreCandidate(
        name: "WebKit",
        relativePath: "Library/Caches/WebKit",
        byteSize: 10_000_000,
        fileCount: 20,
        keywords: ["web"]
    ) == 0, "ASX WebKit cache is never flagged")
    expect(ASXSnifferCore.isSystemFileNameBlacklisted("com.apple.nsurlsessiond"),
           "ASX system NSURLSession cache name is blacklisted")
    expect(ASXSnifferCore.isSystemFileNameBlacklisted("adconfig.sqlite-wal"),
           "ASX sqlite sidecar file name is blacklisted")
    expect(ASXSnifferCore.isSystemFileNameBlacklisted(".hidden_adcache"),
           "ASX hidden dotfile names are blacklisted")
    expectFalse(ASXSnifferCore.isSystemFileNameBlacklisted("gdt_ads"),
                "ASX ordinary ad cache name is not system-blacklisted")

    // Splash-only upstream threshold behavior.
    expect(ASXSnifferCore.scoreCandidate(
        name: "splash",
        relativePath: "Library/Caches/splash",
        byteSize: 100,
        fileCount: 0,
        keywords: []
    ) == 0, "ASX tiny empty generic splash folder scores zero like upstream")
    expect(ASXSnifferCore.evaluateCandidate(
        name: "splash",
        relativePath: "Library/Caches/splash",
        byteSize: 50_000,
        fileCount: 2,
        imageCount: 0,
        videoCount: 0
    ) != nil, "ASX splash folder above upstream 4096-byte floor is accepted")

    // Magic-byte media classification (extensionless files).
    let jpegHeader = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0])
    let mp4Header = Data([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])
    expect(ASXSnifferCore.classifyMediaMagicHeader(jpegHeader) == .image ||
           ASXSnifferCore.classifyMediaMagicHeader(jpegHeader) == .video,
           "ASX media magic classifier recognizes JPEG signature")
    expect(ASXSnifferCore.classifyMediaMagicHeader(mp4Header) == .video ||
           ASXSnifferCore.classifyMediaMagicHeader(mp4Header) == .image,
           "ASX media magic classifier recognizes MP4 ftyp signature")

    // MARK: Cainiao exact rules & outer-directory false-positive protection
    let cainiaoImageRel = "Library/Caches/com.pinterest.PINDiskCache.CNLaunchSplashFileDiskCache"
    let cainiaoVideoRel = "Library/Caches/com.pinterest.CNSplashDiskCache.CNLaunchSplashVideoFileDiskCache"
    expect(ASXSnifferCore.cainiaoExactRelativePaths.count == 2,
           "ASX tracks the two upstream exact Cainiao splash paths")
    for exactRel in [cainiaoImageRel, cainiaoVideoRel] {
        let leaf = (exactRel as NSString).lastPathComponent
        expectFalse(ASXSnifferCore.isExcludedPath(name: leaf, relativePath: exactRel),
                    "ASX exact Cainiao splash cache is not excluded: \(leaf)")
        expect(ASXSnifferCore.evaluateCandidate(
            name: leaf,
            relativePath: exactRel,
            byteSize: 3_000_000,
            fileCount: 10,
            imageCount: 2,
            videoCount: 1
        ) != nil, "ASX exact Cainiao splash cache evaluates as a candidate")
    }

    let cainiaoFalsePositivePaths = [
        "Library/Caches/com.pinterest.CNSplashDiskCache",
        "Library/Caches/com.pinterest.PINDiskCache",
        "Library/Caches/com.cainiao.cnwireless",
        "Library/Caches/com.cainiao.cnwireless/AdSplashCache",
        "Library/Caches/cainiao_log_splash",
    ]
    for fp in cainiaoFalsePositivePaths {
        let leaf = (fp as NSString).lastPathComponent
        expect(ASXSnifferCore.scoreCandidate(
            name: leaf,
            relativePath: fp,
            byteSize: 30_000_000,
            fileCount: 50,
            keywords: []
        ) == 0, "ASX Cainiao known false-positive path scores zero: \(fp)")
        expectFalse(ASXSnifferCore.evaluateCandidate(
            name: leaf,
            relativePath: fp,
            byteSize: 30_000_000,
            fileCount: 50,
            imageCount: 5,
            videoCount: 5
        ) != nil, "ASX Cainiao false-positive path never evaluates positive")
    }

    expect(AdLockCatalog.knownPaths(for: "com.cainiao.cnwireless").count == 2 &&
           AdLockCatalog.knownPaths(for: "com.cainiao.cnwireless").allSatisfy { $0.kind == .directory },
           "AdLockCatalog ports both exact upstream Cainiao directory rules")
    expectFalse(AdLockPolicy.validateTarget(
        path: "/var/mobile/Containers/Data/Application/TESTUUID/Library/Caches/com.pinterest.CNSplashDiskCache",
        isDirectory: true,
        ownerAccountName: "mobile",
        isSymbolicLink: false,
        selfBundleID: "com.test.harness"
    ).allowed, "AdLockPolicy rejects custom lock of outer CNSplashDiskCache bucket")
    expect(AdLockPolicy.validateTarget(
        path: "/var/mobile/Containers/Data/Application/TESTUUID/" + cainiaoVideoRel,
        isDirectory: true,
        ownerAccountName: "mobile",
        isSymbolicLink: false,
        selfBundleID: "com.test.harness"
    ).allowed, "AdLockPolicy allows exact Cainiao video splash custom path")

    // MARK: Deep Slim Mach-O / magic guards
    let machoHeaders: [Data] = [
        Data([0xFE, 0xED, 0xFA, 0xCF]),
        Data([0xCF, 0xFA, 0xED, 0xFE]),
        Data([0xFE, 0xED, 0xFA, 0xCE]),
        Data([0xCE, 0xFA, 0xED, 0xFE]),
        Data([0xCA, 0xFE, 0xBA, 0xBE]),
        Data([0xBE, 0xBA, 0xFE, 0xCA]),
        Data([0x7F, 0x45, 0x4C, 0x46]),
    ]
    expect(machoHeaders.allSatisfy { ASXSlimCore.isExecutableOrMachOMagic(firstBytes: $0) },
           "ASXSlimCore detects all 32/64-bit Mach-O, fat binary and ELF magics")
    expectFalse(ASXSlimCore.isExecutableOrMachOMagic(firstBytes: Data([0x89, 0x50, 0x4E, 0x47, 13, 10])),
                "ASXSlimCore PNG header is not an executable")
    expectFalse(ASXSlimCore.isExecutableOrMachOMagic(firstBytes: Data("log line\n".utf8)),
                "ASXSlimCore plain log text is not Mach-O")
    expectFalse(ASXSlimCore.isExecutableOrMachOMagic(firstBytes: Data([0xFE, 0xED, 0xFA])),
                "ASXSlimCore short <4-byte prefix is not treated as Mach-O")

    // MARK: Deep Slim protected database family
    for dbName in ["a.sqlite", "a.sqlite3", "a.sqlite3-wal", "a.db", "b.db-shm", "b.db-journal", "chat.realm", "idx.s3db"] {
        expect(ASXSlimCore.isProtectedDatabaseFamily(name: dbName),
               "ASXSlimCore protects database family member \(dbName)")
    }
    expectFalse(ASXSlimCore.isProtectedDatabaseFamily(name: "video.mp4"),
                "ASXSlimCore video.mp4 is not a database")
    expectFalse(ASXSlimCore.isProtectedDatabaseFamily(name: "app.log"),
                "ASXSlimCore app.log is not a database")

    // MARK: Deep Slim target allowlist
    let allowedSlimFiles: [(String, String)] = [
        ("Library/Caches/AppLogs/run.log", "run.log"),
        ("Library/Caches/Downloads/part123.download", "part123.download"),
        ("Library/Caches/TTVideoEngineCache/clip.mp4", "clip.mp4"),
        ("Library/Caches/TTVideoEngineCache/chunk_0042", "chunk_0042"),
        ("Library/Application Support/GeckoOffline/bundle.zip", "bundle.zip"),
        ("Library/WechatPrivate/ting_cache/song.m4a", "song.m4a"),
    ]
    for (rel, name) in allowedSlimFiles {
        expect(ASXSlimCore.isAllowedSlimTarget(relativePath: rel, fileName: name, fileSize: 8192),
               "ASXSlimCore allows safe regenerable cache file: \(rel)")
    }

    let rejectedSlimFiles: [(String, String)] = [
        ("Documents/IESVideoCache/v.mp4", "v.mp4"),
        ("Documents/CrashReport/app.log", "app.log"),
        ("Documents/MMResourceMgr/pack.zip", "pack.zip"),
        ("Library/Preferences/com.foo.plist", "com.foo.plist"),
        ("Library/Caches/foo.plist", "foo.plist"),
        ("Library/Caches/cache.sqlite-wal", "cache.sqlite-wal"),
        ("Library/Caches/msg.db", "msg.db"),
        ("Library/Caches/libPlugin.dylib", "libPlugin.dylib"),
        ("Library/Caches/Some.framework/Headers.h", "Headers.h"),
        ("Library/Caches/My.app/icon.png", "icon.png"),
        ("Library/Caches/keys.keychain-db", "keys.keychain-db"),
        ("Library/Caches/signing.key", "signing.key"),
        ("Library/Caches/Random/chunk_0042", "chunk_0042"),
        ("Library/Caches/native/code.so", "code.so"),
        ("Library/WeApp/package.wxapkg", "package.wxapkg"),
    ]
    for (rel, name) in rejectedSlimFiles {
        expectFalse(ASXSlimCore.isAllowedSlimTarget(relativePath: rel, fileName: name, fileSize: 8192),
                    "ASXSlimCore rejects unsafe/non-allowlisted file: \(rel)")
    }
    expectFalse(ASXSlimCore.isAllowedSlimTarget(relativePath: "Library/Caches/a.log", fileName: "a.log", fileSize: -1),
                "ASXSlimCore rejects negative file size")

    // Budget & category thresholds.
    expect(ASXSlimCore.byteBudget(of: [Int64.max, 10, 5]) == Int64.max,
           "ASXSlimCore byteBudget saturates on overflow")
    expect(ASXSlimCore.byteBudget(of: [1024, 2048, 4096]) == 7168,
           "ASXSlimCore byteBudget sums normal sizes")
    expect(ASXSlimCore.shouldIncludeDirectoryItem(category: .log, sizeBytes: 32 * 1024),
           "ASXSlimCore includes 32KB log group")
    expectFalse(ASXSlimCore.shouldIncludeDirectoryItem(category: .log, sizeBytes: 1024),
                "ASXSlimCore skips tiny 1KB log group")
    expectFalse(ASXSlimCore.shouldIncludeDirectoryItem(category: .cacheMedia, sizeBytes: 512 * 1024),
                "ASXSlimCore media group follows upstream 1MB threshold")
    expect(ASXSlimCore.category(forFileName: "a.tmp", relativePath: "Library/Caches/x/a.tmp") == .temporaryDownload,
           "ASXSlimCore categorizes .tmp as temporary download")
}

// MARK: - Spec 10 extra tests: rmx

func runExtraRMX() {
    // MARK: - RMXRingtoneCore
    let r0 = RMXRingtoneCore.clampTrimRange(start: 0, duration: 10)
    expect(r0.start == 0 && abs(r0.end - 10) < 1e-9, "RMX ringtone basic trim")

    let rNeg = RMXRingtoneCore.clampTrimRange(start: -5, duration: 4)
    expect(rNeg.start == 0 && abs(rNeg.end - 4) < 1e-9, "RMX ringtone negative start clamps to 0")

    let rShort = RMXRingtoneCore.clampTrimRange(start: 3, duration: 0.2)
    expect(abs(rShort.start - 3) < 1e-9 && abs(rShort.end - rShort.start - 1.0) < 1e-9, "RMX ringtone <1s extends to 1s")

    let rZero = RMXRingtoneCore.clampTrimRange(start: 1, duration: 0)
    expect(abs(rZero.end - rZero.start - 1.0) < 1e-9, "RMX ringtone zero duration extends to 1s")

    let rLong = RMXRingtoneCore.clampTrimRange(start: 10, duration: 95)
    expect(abs(rLong.start - 10) < 1e-9 && abs(rLong.end - 40) < 1e-9, "RMX ringtone truncates to 30s default limit")

    let rMax = RMXRingtoneCore.clampTrimRange(start: 2, duration: 50, maxDuration: 20)
    expect(abs(rMax.end - rMax.start - 20) < 1e-9, "RMX ringtone custom maxDuration respected")

    let rTinyCap = RMXRingtoneCore.clampTrimRange(start: 0, duration: 2, maxDuration: 0.5)
    expect(abs(rTinyCap.end - rTinyCap.start - 0.5) < 1e-9, "RMX ringtone maxDuration <1 keeps span <= maxDuration")

    let rNaN = RMXRingtoneCore.clampTrimRange(start: .nan, duration: .nan)
    expect(rNaN.start.isFinite && rNaN.end.isFinite && rNaN.start >= 0 && rNaN.end - rNaN.start >= 1, "RMX ringtone NaN inputs stay finite and >=1s")

    let rInf = RMXRingtoneCore.clampTrimRange(start: 4, duration: .infinity)
    expect(abs(rInf.end - rInf.start - 30) < 1e-9, "RMX ringtone infinite duration capped at 30s")

    let sTraverse = RMXRingtoneCore.sanitizeToneName("  ../evil\\tone\n.m4r  ")
    expectFalse(sTraverse.contains("/"), "RMX tone name strips forward slash")
    expectFalse(sTraverse.contains("\\"), "RMX tone name strips backslash")
    expectFalse(sTraverse.contains(".."), "RMX tone name removes traversal dots")
    expectFalse(sTraverse.contains("\n"), "RMX tone name strips control newlines")
    expect(RMXRingtoneCore.sanitizeToneName("   ") == "CustomTone", "RMX tone empty name falls back to CustomTone")
    expect(RMXRingtoneCore.sanitizeToneName("...") == "CustomTone", "RMX dots-only name falls back to CustomTone")
    expect(RMXRingtoneCore.sanitizeToneName(String(repeating: "铃", count: 90)).count == 60, "RMX tone name capped at 60 chars")
    expect(RMXRingtoneCore.sanitizeToneName("清晨 闹钟") == "清晨 闹钟", "RMX tone unicode name preserved")

    let u1 = RMXRingtoneCore.uniqueToneFileName(desired: "铃声", existing: ["铃声.m4r"])
    expect(u1 == "铃声 (1).m4r", "RMX unique tone adds (1) before .m4r, got \(u1)")
    let u2 = RMXRingtoneCore.uniqueToneFileName(desired: "铃声.m4r", existing: ["铃声.m4r", "铃声 (1).m4r"])
    expect(u2 == "铃声 (2).m4r", "RMX unique tone increments to (2), got \(u2)")
    let uCase = RMXRingtoneCore.uniqueToneFileName(desired: "tone", existing: ["TONE.M4R"])
    expect(uCase == "tone (1).m4r", "RMX unique tone avoids case-insensitive collision")
    let uPlain = RMXRingtoneCore.uniqueFileName(desired: "../doc", existing: ["doc"])
    expectFalse(uPlain.contains("/") || uPlain.hasPrefix("."), "RMX generic uniqueFileName safe against path traversal")

    expect(RMXRingtoneCore.isSupportedInput(fileName: "Song.M4A"), "RMX m4a accepted case-insensitively")
    expect(RMXRingtoneCore.isSupportedInput(fileName: "Clip.mp3"), "RMX mp3 accepted")
    expect(RMXRingtoneCore.isSupportedInput(fileName: "Tone.m4r"), "RMX m4r accepted")
    expect(RMXRingtoneCore.isSupportedInput(fileName: "Voice.aiff"), "RMX aiff accepted")
    expectFalse(RMXRingtoneCore.isSupportedInput(fileName: "Lossless.flac"), "RMX flac rejected by whitelist")
    expectFalse(RMXRingtoneCore.isSupportedInput(fileName: "NoExtension"), "RMX extensionless rejected")
    expect(RMXRingtoneCore.isWithinInputSizeLimit(50 * 1024 * 1024), "RMX 50MB within limit")
    expectFalse(RMXRingtoneCore.isWithinInputSizeLimit(101 * 1024 * 1024), "RMX 101MB exceeds limit")
    expectFalse(RMXRingtoneCore.isWithinInputSizeLimit(0), "RMX zero-byte file rejected")

    // MARK: - RMXHubCore
    expect(RMXHubCore.knownProxyGroupMap.count == 7, "RMX known proxy group map has 7 upstream entries")
    expect(RMXHubCore.knownProxyGroupMap["group.ws.stash.app"] == "Stash", "RMX Stash group id exact")
    expect(RMXHubCore.knownProxyGroupMap["group.com.nssurge.inc.surge-ios"] == "Surge", "RMX Surge group id exact")
    expect(RMXHubCore.knownProxyGroupMap["group.com.liguangming.Shadowrocket"] != nil, "RMX Shadowrocket group id present")

    let cleanedPolicy = RMXHubCore.sanitizePolicyName(" My\"Policy\r\n'X' [abc] (def),{g}#hi ")
    expectFalse(cleanedPolicy.contains("\n") || cleanedPolicy.contains("\"") || cleanedPolicy.contains("'"), "RMX policy name strips quotes and newline")
    expectFalse(cleanedPolicy.contains("(") || cleanedPolicy.contains("[") || cleanedPolicy.contains(","), "RMX policy name strips brackets and comma")
    expect(RMXHubCore.sanitizePolicyName(" \n\"() " ) == "PROXY", "RMX policy empty after clean falls back to PROXY")
    expect(RMXHubCore.sanitizePolicyName(String(repeating: "A", count: 100)).count == 64, "RMX policy capped at 64 chars")

    let surge = RMXHubCore.buildSurgeModule(name: "3106 测试\"规则\n", domains: ["Example.COM/path", "bad,domain,inject", "*.custom.org"], policy: "My Group")
    expect(surge.contains("#!name=3106 测试规则"), "RMX Surge header uses sanitized custom name")
    expect(surge.contains("#!category=3106"), "RMX Surge category is 3106")
    expectFalse(surge.lowercased().contains("erosion"), "RMX Surge template contains no upstream product name")
    expect(surge.contains("\n[General]\n"), "RMX Surge contains [General] section")
    expect(surge.contains("\n[Rule]\n"), "RMX Surge contains [Rule] section")
    expect(surge.contains("DOMAIN-SUFFIX,guzzoni.apple.com,DIRECT"), "RMX Surge keeps guzzoni DIRECT rule")
    expect(surge.contains("DOMAIN-SUFFIX,mask.icloud.com,My Group") || surge.contains("DOMAIN,mask.icloud.com,My Group"), "RMX Surge uses custom policy group")
    expect(surge.contains("DOMAIN-SUFFIX,example.com,My Group"), "RMX Surge appends sanitized extra domain")
    expect(surge.contains("DOMAIN-SUFFIX,custom.org,My Group"), "RMX Surge strips leading wildcard in extra domain")
    expectFalse(surge.contains("bad,domain"), "RMX Surge drops domain with comma injection")

    let surgeLines = surge.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    let surgeRuleLines = surgeLines.filter { $0.hasPrefix("DOMAIN,") || $0.hasPrefix("DOMAIN-SUFFIX,") }
    expect(surgeRuleLines.count == 39, "RMX Surge has 37 built-in + 2 extra rule lines, got \(surgeRuleLines.count)")
    expect(surgeRuleLines.allSatisfy { $0.hasSuffix(",My Group") || $0.hasSuffix(",DIRECT") }, "RMX Surge rules end with policy or DIRECT")

    let stash = RMXHubCore.buildStashOverride(name: "Stash 组", domains: ["extra.net"], policy: "节点选择")
    expect(stash.hasPrefix("name: \"Stash 组\"\n"), "RMX Stash starts with quoted name")
    expect(stash.contains("\ndns:\n  fake-ip-filter:\n    - \"guzzoni.apple.com\""), "RMX Stash dns fake-ip-filter indentation matches upstream")
    expect(stash.contains("\nrules:\n"), "RMX Stash contains rules key")
    expect(stash.contains("  - DOMAIN-SUFFIX,guzzoni.apple.com,DIRECT"), "RMX Stash rule uses 2-space dash indentation")
    expect(stash.contains("  - DOMAIN,mask.icloud.com,节点选择"), "RMX Stash policy substitution preserved")
    expect(stash.contains("  - DOMAIN-SUFFIX,extra.net,节点选择"), "RMX Stash appends extra domain with 2-space indent")
    expectFalse(stash.lowercased().contains("erosion"), "RMX Stash template contains no upstream product name")
    let stashLines = stash.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    let stashRuleLines = stashLines.filter { $0.hasPrefix("  - DOMAIN") }
    expect(stashRuleLines.count == 38, "RMX Stash has 37 built-in + 1 extra rules, got \(stashRuleLines.count)")

    expect(RMXHubCore.builtInDomainGroups.count == 3, "RMX built-in domain groups count")
    expect(RMXHubCore.builtInDomainGroups.allSatisfy { group in
        group.domains.allSatisfy { domain in surge.contains(domain) && stash.contains(domain) }
    }, "RMX all grouped domains present in generated templates")

    let escaped = RMXHubCore.escapeHTML("A & B <tag> \"q\" 's'")
    expect(escaped == "A &amp; B &lt;tag&gt; &quot;q&quot; &#39;s&#39;", "RMX escapeHTML escapes all five special characters")

    let bmHTML = RMXHubCore.buildBookmarksHTML(items: [
        (title: "A & <script>alert(1)</script>", url: "https://example.com/?a=1&b=\"2\""),
        (title: "", url: "   "),
        (title: "干净", url: "https://apple.com")
    ])
    expect(bmHTML.hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file-1>"), "RMX bookmarks HTML starts with Netscape doctype")
    expect(bmHTML.contains("<DT><A HREF="), "RMX bookmarks HTML contains DT/A bookmark entries")
    expectFalse(bmHTML.contains("<script>"), "RMX bookmarks HTML escapes script tags")
    expect(bmHTML.contains("&lt;script&gt;"), "RMX bookmarks HTML contains escaped script entity")
    expect(bmHTML.contains("a=1&amp;b=&quot;2&quot;"), "RMX bookmarks HTML escapes URL query ampersand and quotes")
    expect(!bmHTML.contains("HREF=\"   \""), "RMX bookmarks HTML skips blank URLs")

    // MARK: - RMXVoiceCore
    expect(RMXVoiceCore.isAudioFileName("A.M4A"), "RMX voice m4a case-insensitive")
    expect(RMXVoiceCore.isAudioFileName("B.qta"), "RMX voice qta accepted")
    expect(RMXVoiceCore.isAudioFileName("C.wav"), "RMX voice wav accepted")
    expect(RMXVoiceCore.isAudioFileName("D.caf"), "RMX voice caf accepted")
    expectFalse(RMXVoiceCore.isAudioFileName("E.mp3"), "RMX voice mp3 not in whitelist")
    expectFalse(RMXVoiceCore.isAudioFileName("CloudRecordings.db"), "RMX voice db not audio")
    expectFalse(RMXVoiceCore.isAudioFileName("noext"), "RMX voice extensionless rejected")

    let k1 = RMXVoiceCore.deduplicationKey(device: 1, inode: 100)
    let k2 = RMXVoiceCore.deduplicationKey(device: 1, inode: 100)
    let k3 = RMXVoiceCore.deduplicationKey(device: 2, inode: 100)
    let k4 = RMXVoiceCore.deduplicationKey(device: 1, inode: 101)
    expect(k1 == k2, "RMX dedup key stable for same dev+inode")
    expect(k1 != k3 && k1 != k4, "RMX dedup key differs on dev or inode")

    let vf1 = RMXVoiceCore.uniqueFlatName(for: "../录音.m4a", taken: [])
    expect(vf1.hasSuffix(".m4a") && !vf1.contains("/") && !vf1.contains(".."), "RMX flat name strips directories, got \(vf1)")
    let vf2 = RMXVoiceCore.uniqueFlatName(for: "../录音.m4a", taken: [vf1])
    expect(vf2.hasSuffix(" (1).m4a"), "RMX flat name collision adds (1), got \(vf2)")
    let vf3 = RMXVoiceCore.uniqueFlatName(for: "录音.m4a", taken: [vf1, vf2])
    expect(vf3.hasSuffix(" (2).m4a"), "RMX flat name collision increments to (2), got \(vf3)")

    expect(RMXVoiceCore.isAllowedModelCacheName("systemgroup.com.apple.translationd"), "RMX translationd cache name allowed")
    expect(RMXVoiceCore.isAllowedModelCacheName("systemgroup.com.apple.mediaanalysisd"), "RMX mediaanalysisd cache name allowed")
    expectFalse(RMXVoiceCore.isAllowedModelCacheName("com.apple.Maps"), "RMX unrelated cache name rejected")

    let sysRoot = "/private/var/containers/Shared/SystemGroup"
    expect(RMXVoiceCore.isAllowedCachePath(candidatePath: sysRoot + "/systemgroup.com.apple.translationd/Library/Caches", underRoot: sysRoot), "RMX cache path inside translation SystemGroup allowed")
    expectFalse(RMXVoiceCore.isAllowedCachePath(candidatePath: sysRoot + "/../Media/translation", underRoot: sysRoot), "RMX .. traversal rejected in cache path")
    expectFalse(RMXVoiceCore.isAllowedCachePath(candidatePath: sysRoot + "/other../translation", underRoot: sysRoot), "RMX embedded .. segment rejected")
    expectFalse(RMXVoiceCore.isAllowedCachePath(candidatePath: sysRoot + "/systemgroup.com.apple.other/Library/Caches", underRoot: sysRoot), "RMX non-model SystemGroup child rejected")
    expectFalse(RMXVoiceCore.isAllowedCachePath(candidatePath: "/private/var/other/translation/Caches", underRoot: sysRoot), "RMX path outside root rejected")
    expectFalse(RMXVoiceCore.isAllowedCachePath(candidatePath: sysRoot, underRoot: sysRoot), "RMX root itself is not a child cache target")

    expect(RMXVoiceCore.formatByteSize(0) == "0 B", "RMX formatByteSize zero")
    expect(RMXVoiceCore.formatByteSize(512) == "512 B", "RMX formatByteSize bytes")
    expect(RMXVoiceCore.formatByteSize(1_024) == "1.0 KB", "RMX formatByteSize KB")
    expect(RMXVoiceCore.formatByteSize(1_572_864) == "1.5 MB", "RMX formatByteSize MB decimal")
    expect(RMXVoiceCore.formatByteSize(1_610_612_736) == "1.5 GB", "RMX formatByteSize GB decimal")
    expect(RMXVoiceCore.formatByteSize(-100) == "0 B", "RMX formatByteSize negative clamps to 0")
}

// MARK: - Spec 10 extra tests: dgz

func runExtraDGZ() {
    // MARK: - DGZAICore tests

    let emptyAI = DGZAICore.evaluate(observations: [:])
    expect(emptyAI.count == 3, "DGZAICore always evaluates 3 channels")
    expect(emptyAI.map(\.id) == [DGZAIChannelID.baseline, .network, .runtime], "DGZAICore channel order baseline/network/runtime")
    let emptySummary = DGZAICore.summarize(emptyAI)
    expect(emptySummary.primaryBlockerItemID == "region_code", "Empty observations surface region unreadable warning as blocker")

    expectFalse(DGZAICore.observationKeys.isEmpty, "Observation key catalog non-empty")

    expect(DGZAICheckStatus.worst([]) == .unknown, "worst of empty is unknown")
    expect(DGZAICheckStatus.worst([.pass, .unknown]) == .pass, "worst pass+unknown is pass")
    expect(DGZAICheckStatus.worst([.pass, .warn, .fail, .unknown]) == .fail, "worst picks fail")
    expect(DGZAICheckStatus.worst([.pass, .warn]) == .warn, "worst picks warn")

    let allPassObs: [String: Bool?] = [
        "ai_gate_enabled": true, "region_non_cn": true, "green_tea_locked": false,
        "siri_hub_conflict": false, "locale_region_cn": false, "locale_region_us": false,
    ]
    let cleanAll = allPassObs.merging([
        "model_assets_readable": true, "model_assets_found": true, "storage_sufficient": true,
        "framework_generative_loadable": true, "framework_intelligence_loadable": true,
        "gcc_probed": true, "tls_guzzoni_ok": true, "tls_mask_api_ok": true,
    ]) { _, new in new }
    let cleanSummary = DGZAICore.summarize(DGZAICore.evaluate(observations: cleanAll, values: ["gcc_country": "US", "asset_summary": "ok", "free_gb": "20.0"]))
    expect(cleanSummary.overallStatus == .pass && !cleanSummary.hasBlocker, "All healthy observations produce .pass and no blocker")

    let passCh = DGZAICore.evaluate(observations: allPassObs)
    expect(passCh[0].status == .pass, "Baseline all-pass channel is .pass")
    expect(passCh[0].items.allSatisfy { $0.status == .pass }, "Baseline all-pass items all pass")

    var gateFail = allPassObs
    gateFail["ai_gate_enabled"] = false
    let gateChannels = DGZAICore.evaluate(observations: gateFail)
    let gateItem = gateChannels[0].items.first { $0.id == "ai_gate" }
    expect(gateItem?.status == .fail, "AI gate false -> fail")
    expect(gateItem?.action == .openRegionSettings, "AI gate fail suggests openRegionSettings")
    let gateSummary = DGZAICore.summarize(gateChannels)
    expect(gateSummary.primaryBlockerItemID == "ai_gate", "Gate fail is top blocker")
    expect(gateSummary.blockerChannel == .baseline, "Gate fail blocker channel baseline")

    var regFail = allPassObs
    regFail["region_non_cn"] = false
    let regCh = DGZAICore.evaluate(observations: regFail)
    expect(regCh[0].items.first { $0.id == "region_code" }?.status == .fail, "RegionCode CH -> fail")
    expect(regCh[0].items.first { $0.id == "region_code" }?.action == .openRegionSettings, "Region fail -> openRegionSettings")

    var localeCN = allPassObs
    localeCN["locale_region_cn"] = true
    let lcn = DGZAICore.evaluate(observations: localeCN)[0].items.first { $0.id == "locale_region" }
    expect(lcn?.status == .warn && lcn?.detailKey == "dgz.ai.item.locale.cn", "Locale CN -> warn with CN detail")

    var localeUS = allPassObs
    localeUS["locale_region_us"] = true
    let lus = DGZAICore.evaluate(observations: localeUS)[0].items.first { $0.id == "locale_region" }
    expect(lus?.status == .warn && lus?.detailKey == "dgz.ai.item.locale.us", "Locale US -> warn with US detail")

    var hubFail = allPassObs
    hubFail["siri_hub_conflict"] = true
    expect(DGZAICore.evaluate(observations: hubFail)[0].items.first { $0.id == "siri_hub" }?.status == .fail, "SiriHub conflict -> fail")

    // Network channel GCC branches (Erosion gspe1 gcc semantics).
    let netBefore = DGZAICore.evaluate(observations: [:])[1]
    expect(netBefore.items.first { $0.id == "gcc_verdict" }?.status == .unknown, "Unprobed gcc is unknown")
    expect(netBefore.items.first { $0.id == "gcc_verdict" }?.action == .runNetworkProbe, "Unprobed gcc action runNetworkProbe")

    for (code, expectedStatus) in [("US", DGZAICheckStatus.pass), ("CN", .fail), ("HK", .fail), ("MO", .fail), ("DE", .warn), ("ERR", .warn)] {
        let ch = DGZAICore.evaluate(observations: ["gcc_probed": true], values: ["gcc_country": code])[1]
        let item = ch.items.first { $0.id == "gcc_verdict" }
        expect(item?.status == expectedStatus, "GCC code \(code) -> \(expectedStatus)")
        if expectedStatus == .fail || expectedStatus == .warn {
            expect(item?.detailArgs == [code], "GCC non-pass detailArgs carries country code \(code)")
        }
    }
    let tlsFailNet = DGZAICore.evaluate(observations: ["tls_guzzoni_ok": false, "tls_mask_api_ok": true])[1]
    expect(tlsFailNet.items.first { $0.id == "pcc_guzzoni_tls" }?.status == .warn, "guzzoni TLS fail -> warn")
    expect(tlsFailNet.items.first { $0.id == "pcc_relay_tls" }?.status == .pass, "mask-api TLS ok -> pass")

    // Runtime channel branches.
    let assetsUnreadable = DGZAICore.evaluate(observations: ["model_assets_readable": false])[2]
    expect(assetsUnreadable.items.first { $0.id == "model_assets" }?.detailKey == "dgz.common.channel_unavailable", "Assets unreadable uses unavailable key")
    let assetsMissing = DGZAICore.evaluate(observations: ["model_assets_readable": true, "model_assets_found": false])[2]
    expect(assetsMissing.items.first { $0.id == "model_assets" }?.status == .warn, "Assets found=false -> warn missing")
    let assetsOK = DGZAICore.evaluate(observations: ["model_assets_readable": true, "model_assets_found": true], values: ["asset_summary": "translationd(12)"])[2]
    let assetsOKItem = assetsOK.items.first { $0.id == "model_assets" }
    expect(assetsOKItem?.status == .pass && assetsOKItem?.detailArgs.first == "translationd(12)", "Assets pass carries summary arg")

    // Storage format-arg safety whether free_gb value is present or not.
    let storNoVal = DGZAICore.evaluate(observations: ["storage_sufficient": false])[2].items.first { $0.id == "free_storage" }
    expect(storNoVal?.status == .warn && storNoVal?.detailArgs.count == 1, "Storage warn always supplies 1 format arg")
    let storVal = DGZAICore.evaluate(observations: ["storage_sufficient": true], values: ["free_gb": "23.4"])[2].items.first { $0.id == "free_storage" }
    expect(storVal?.status == .pass && storVal?.detailArgs == ["23.4"], "Storage pass supplies free_gb arg")

    // Framework items omitted when absent from observation dictionary.
    let partialRuntime = DGZAICore.evaluate(observations: ["storage_sufficient": true])[2]
    expectFalse(partialRuntime.items.contains { $0.id == "framework_generative" }, "Absent framework key omits framework item")
    let fwFail = DGZAICore.evaluate(observations: ["framework_generative_loadable": false, "framework_intelligence_loadable": true])[2]
    expect(fwFail.items.first { $0.id == "framework_generative" }?.status == .warn, "Generative framework fail -> warn")
    expect(fwFail.items.first { $0.id == "framework_intelligence" }?.status == .pass, "Intelligence framework ok -> pass")

    // Every referenced detailKey that has format placeholders must carry args consistently with our catalog.
    let formattedKeys: Set<String> = [
        "dgz.ai.item.gcc.fail", "dgz.ai.item.gcc.other",
        "dgz.ai.item.assets.pass", "dgz.ai.item.storage.pass", "dgz.ai.item.storage.warn",
    ]
    for ch in gateChannels + [assetsOK, fwFail, netBefore] {
        for item in ch.items where formattedKeys.contains(item.detailKey) {
            expect(!item.detailArgs.isEmpty, "Formatted detailKey \(item.detailKey) has non-empty args")
        }
    }

    // MARK: - DGZPowerCore tests

    let t0: TimeInterval = 1_730_000_000
    let messy = [
        DGZPowerSample(timestamp: t0 + 200, level: 50, voltage: 4000, temperature: 31),
        DGZPowerSample(timestamp: t0 + 100, level: 80, voltage: 4100, temperature: 29),
        DGZPowerSample(timestamp: t0 + 150, level: 60, voltage: nil, temperature: nil),
        DGZPowerSample(timestamp: t0 + 100, level: 75, voltage: 4050, temperature: 30), // duplicate ts: keep last in input
        DGZPowerSample(timestamp: t0 + 120, level: -1),                                  // invalid < 0
        DGZPowerSample(timestamp: t0 + 130, level: 120),                                 // invalid > 100
        DGZPowerSample(timestamp: t0 + 140, level: .nan),                                // NaN level
        DGZPowerSample(timestamp: .infinity, level: 50),                                 // non-finite ts
    ]
    let norm = DGZPowerCore.normalizedSamples(messy)
    expect(norm.count == 3, "normalizedSamples filters invalid levels/timestamps and dedupes")
    expect(norm.map(\.timestamp) == [t0 + 100, t0 + 150, t0 + 200], "normalizedSamples sorts ascending by timestamp")
    expect(norm.first?.level == 75, "Duplicate timestamp keeps last input sample (75)")
    expect(norm[1].voltage == nil && norm[1].temperature == nil, "Optional voltage/temperature preserved")

    expect(DGZPowerCore.normalizedTimestamp(760_000_000) == 760_000_000 + 978_307_200, "CFAbsoluteTime converted to Unix epoch")
    expect(DGZPowerCore.normalizedTimestamp(1_730_000_000) == 1_730_000_000, "Unix timestamp unchanged")

    // Drain rate: 100% -> 80% over 2 hours = 10 %/hour discharge (positive).
    let drainIn = [
        DGZPowerSample(timestamp: t0 + 7200, level: 80),
        DGZPowerSample(timestamp: t0, level: 100),
        DGZPowerSample(timestamp: t0 + 3600, level: 90),
    ]
    let drainStats = DGZPowerCore.statistics(for: drainIn)
    expect(drainStats != nil, "Drain stats non-nil")
    expect(drainStats?.sampleCount == 3, "Drain stats sample count 3")
    expect(drainStats?.maxLevel == 100 && drainStats?.minLevel == 80, "Drain stats min/max correct")
    expect(abs((drainStats?.avgLevel ?? 0) - 90.0) < 0.0001, "Drain stats avg = 90")
    expect(drainStats?.drainRatePerHour.map { abs($0 - 10.0) < 0.0001 } == true, "Drain rate = 10 %/hour (positive for discharge)")

    let chargeStats = DGZPowerCore.statistics(for: [
        DGZPowerSample(timestamp: t0, level: 20),
        DGZPowerSample(timestamp: t0 + 1800, level: 35),
    ])
    expect(chargeStats?.drainRatePerHour.map { abs($0 + 30.0) < 0.0001 } == true, "Charging rate = -30 %/hour over 30 min (+15% level)")

    // Division-by-zero protection: identical timestamps or single point.
    let sameTsStats = DGZPowerCore.statistics(for: [
        DGZPowerSample(timestamp: t0, level: 50),
        DGZPowerSample(timestamp: t0, level: 50),
    ])
    expect(sameTsStats != nil && sameTsStats?.drainRatePerHour == nil, "Same-timestamp stats have nil drain rate (no division by zero)")
    expect(sameTsStats?.durationHours == 0, "Same-timestamp duration 0")
    let singleStats = DGZPowerCore.statistics(for: [DGZPowerSample(timestamp: t0, level: 42, voltage: 3900, temperature: 27)])
    expect(singleStats?.drainRatePerHour == nil && singleStats?.avgLevel == 42 && singleStats?.maxVoltage == 3900, "Single sample stats safe")
    expect(DGZPowerCore.statistics(for: []) == nil, "Empty samples -> nil stats")
    expect(DGZPowerCore.statistics(for: [DGZPowerSample(timestamp: t0, level: 150)]) == nil, "Only invalid samples -> nil stats")

    // Time range filtering.
    let window = [
        DGZPowerSample(timestamp: t0 - 4000, level: 50),
        DGZPowerSample(timestamp: t0 - 3500, level: 52),
        DGZPowerSample(timestamp: t0 - 1800, level: 54),
    ]
    expect(DGZPowerCore.filterByTimeRange(window, range: .oneHour, referenceDate: t0).count == 2, "1h filter keeps last hour points")
    expect(DGZPowerCore.filterByTimeRange(window, range: .sixHours, referenceDate: t0).count == 3, "6h filter keeps all 3")
    expect(DGZPowerCore.filterByTimeRange(window, range: .all, referenceDate: t0).count == 3, "All range ignores referenceDate")

    // Downsampling to <= 500 points preserving endpoints and monotonic timestamps.
    let many = (0..<10_000).map { i in DGZPowerSample(timestamp: t0 + Double(i) * 10, level: 50) }
    let small = DGZPowerCore.downsample(many, maxPoints: 500)
    expect(small.count <= 500 && small.count >= 490, "Downsampled 10k -> <=500 points")
    expect(small.first?.timestamp == many.first?.timestamp && small.last?.timestamp == many.last?.timestamp, "Downsample preserves endpoints")
    expect(zip(small.dropFirst(), small).allSatisfy { pair in pair.0.timestamp > pair.1.timestamp }, "Downsample timestamps strictly increasing")
    expect(DGZPowerCore.downsample(many, maxPoints: 1).count == 1, "maxPoints=1 safe")
    expect(DGZPowerCore.downsample(many, maxPoints: 0).isEmpty, "maxPoints=0 returns empty")
    expect(DGZPowerCore.downsample(Array(many.prefix(50)), maxPoints: 500).count == 50, "Fewer samples than max returned unchanged")

    // MARK: - DGZCrashCore tests

    func makeIPS(_ header: String, _ body: String?) -> Data {
        let text = body.map { header + "\n" + $0 } ?? header
        return Data(text.utf8)
    }

    let panicIPS = makeIPS(
        #"{"app_name":"kernel","bug_type":"115","timestamp":"2026-12-24 08:01:02 +0800","os_version":"iPhone OS 27.3 (24D10)"}"#,
        #"{"panicString":"panic(cpu 0 caller 0xfffffff008123456): userspace watchdog timeout: SpringBoard failed to checkin","faultingThread":0,"usedImages":[{"name":"kernel"}],"threads":[{"frames":[{"imageIndex":0,"symbol":"AppleWatchdog::fire","imageOffset":128},{"imageIndex":0,"imageOffset":999}]}]}"#
    )
    let panicReport = DGZCrashCore.parseIPS(panicIPS)
    expect(panicReport != nil, "Panic .ips parsed")
    expect(panicReport?.category == .kernelPanic && panicReport?.isKernelPanic == true, "Panic report classified kernelPanic")
    expect(panicReport?.isJetsam == false, "Panic is not jetsam")
    expect(panicReport?.name == "kernel" && panicReport?.bugType == "115", "Panic metadata name/bugType extracted")
    expect(panicReport?.timestamp.contains("2026-12-24") == true, "Panic timestamp extracted")
    expect(panicReport?.osVersion.contains("27.3") == true, "Panic osVersion extracted")
    expect(panicReport?.reasonText.contains("watchdog") == true, "Panic reasonText from panicString first line")
    expect(panicReport?.topFrames.count == 2, "Panic topFrames extracted from faultingThread")
    expect(panicReport?.topFrames.first?.contains("AppleWatchdog::fire") == true, "Top frame symbol resolved")
    expect(panicReport?.topFrames.last?.contains("kernel + 0x") == true, "Frame without symbol uses image+hex offset")

    // Also panic from Panics directory / panicString without bug_type 115, and plain-text body after JSON header.
    let panicByFlag = DGZCrashCore.classify(bugType: "210", body: [:])
    expect(panicByFlag == .kernelPanic, "bug_type 210 classified kernelPanic per Erosion")
    let plainPanicBody = Data(#"{"name":"kernel","bug_type":"109"}"#.utf8 + Data("\npanic(cpu 1): plain text panic body\n".utf8))
    let plainPanic = DGZCrashCore.parseIPS(plainPanicBody)
    expect(plainPanic?.category == .kernelPanic, "Plain-text panic body after JSON header parsed and classified kernelPanic")
    let fromDir = DGZCrashCore.parseIPS(Data(#"{"name":"panic-full","bug_type":"109"}"#.utf8 + Data("\n".utf8)), fileName: "x.ips", fromPanicsDirectory: true)
    expect(fromDir?.category == .kernelPanic, "Report from Panics directory classified kernelPanic")

    // Jetsam .ips (bug_type 298 + JETSAM namespace + termination reasons).
    let jetsamIPS = makeIPS(
        #"{"name":"JetsamEvent","bug_type":"298","timestamp":"2026-12-24 07:12:00 +0800","os_version":"iPhone OS 27.3"}"#,
        #"{"namespace":"JETSAM","largestProcess":"IntelligenceService","processes":[{"name":"IntelligenceService","reason":"vm-pageshortage"}],"termination":{"namespace":"JETSAM","reasons":["per-process-limit","vm-pageshortage"]}}"#
    )
    let jetsamReport = DGZCrashCore.parseIPS(jetsamIPS, fileName: "JetsamEvent-2026.ips")
    expect(jetsamReport?.category == .jetsam && jetsamReport?.isJetsam == true, "JetsamEvent 298 classified jetsam (Erosion rule)")
    expect(jetsamReport?.isKernelPanic == false, "Jetsam is not kernelPanic")
    expect(jetsamReport?.terminationReason.contains("per-process-limit") == true, "Jetsam termination reasons joined")
    expect(jetsamReport?.reasonText.contains("per-process-limit") == true, "Jetsam reasonText falls back to termination reasons")

    // Jetsam via termination.reasons even on app-crash bug_type (prompt rule).
    expect(DGZCrashCore.classify(bugType: "309", body: ["termination": ["reasons": ["Jetsam memory pressure"]]]) == .jetsam, "Jetsam termination reason overrides app crash bug_type")
    expect(DGZCrashCore.classify(bugType: "309", body: ["termination": ["namespace": "JETSAM", "reasons": ["vm-pageshortage"]]]) == .jetsam, "JETSAM namespace overrides crash bug_type")
    expect(DGZCrashCore.classify(bugType: "309", body: ["termination": ["namespace": "PER-PROCESS", "reasons": ["memory limit exceeded"]]]) == .jetsam, "memory termination reason classified jetsam")
    expect(DGZCrashCore.classify(bugType: "298", body: [:]) == .jetsam, "Bare bug_type 298 classified jetsam per Erosion")

    // App crash .ips (bug_type 309, EXC_CRASH / SIGABRT + exceptionCodes + usedImages frames).
    let crashIPS = makeIPS(
        #"{"app_name":"Hotd0gApp","name":"Hotd0gApp","bug_type":"309","timestamp":"2026-12-24 06:00:00 +0800","os_version":"iPhone OS 27.3","faultingThread":1}"#,
        #"{"procName":"Hotd0gApp","exception":{"type":"EXC_CRASH","signal":"SIGABRT","codes":"0x0000000000000000"},"termination":{"namespace":"SIGNAL","code":6},"faultingThread":1,"usedImages":[{"name":"libsystem_kernel.dylib"},{"name":"Hotd0gApp"}],"threads":[{"frames":[{"imageIndex":0,"symbol":"thread1"}]},{"frames":[{"imageIndex":0,"symbol":"__abort_with_payload"},{"imageIndex":1,"imageOffset":20480},{"imageIndex":1,"symbol":"main"}]}]}"#
    )
    let crashReport = DGZCrashCore.parseIPS(crashIPS)
    expect(crashReport?.category == .appCrash, "EXC_CRASH + SIGABRT on bug_type 309 classified appCrash (not kernel panic!)")
    expect(crashReport?.isKernelPanic == false && crashReport?.isJetsam == false, "App crash flags false for kernel/jetsam")
    expect(crashReport?.name == "Hotd0gApp" && crashReport?.bugType == "309", "App crash name and bugType extracted")
    expect(crashReport?.exceptionSummary.contains("EXC_CRASH") == true && crashReport?.exceptionCodes == "0x0000000000000000", "Exception summary and codes extracted")
    expect(crashReport?.topFrames.first == "__abort_with_payload (libsystem_kernel.dylib)", "faultingThread=1 (body) or metadata respected")
    // Faulting thread 1 selected from metadata when body lacks faultingThread:
    let metaFT = Data(#"{"name":"FT","bug_type":"309","faultingThread":1}"#.utf8 + Data("\n".utf8) + #"{"usedImages":[{"name":"A"},{"name":"B"}],"threads":[{"frames":[{"imageIndex":0,"symbol":"zeroFrame"}]},{"frames":[{"imageIndex":1,"symbol":"chosenFrame"}]}]}"#.utf8)
    let metaFTReport = DGZCrashCore.parseIPS(metaFT)
    expect(metaFTReport?.topFrames.first?.hasPrefix("chosenFrame") == true, "Metadata faultingThread selects the right thread")
    expect(crashReport?.topFrames.count == 3, "Up to 5 top frames returned")

    // SIGSEGV / SIGBUS exception codes classification.
    expect(DGZCrashCore.classify(bugType: "309", body: ["exception": ["type": "EXC_BAD_ACCESS", "signal": "SIGSEGV"]]) == .appCrash, "EXC_BAD_ACCESS SIGSEGV -> appCrash")
    expect(DGZCrashCore.classify(bugType: "309", body: ["exceptionCodes": "EXC_BAD_ACCESS (SIGBUS)"]) == .appCrash, "SIGBUS in exceptionCodes -> appCrash")

    // Other category.
    let otherReport = DGZCrashCore.parseIPS(Data(#"{"name":"stackshot","bug_type":"202"}"#.utf8 + Data("\n{\"foo\":1}".utf8)))
    expect(otherReport?.category == .other, "Unmatched report -> other")

    // Corrupted JSON -> nil (never crashes).
    expect(DGZCrashCore.parseIPS(Data("not json at all".utf8)) == nil, "Garbage non-JSON -> nil")
    expect(DGZCrashCore.parseIPS(Data("{broken header\n{\"valid\":1}".utf8)) == nil, "Broken metadata line -> nil")
    expect(DGZCrashCore.parseIPS(Data("[]\n{}".utf8)) == nil, "Array header instead of JSON object -> nil")
    expect(DGZCrashCore.parseIPS(Data("".utf8)) == nil, "Empty data -> nil")

    // Only metadata, no body -> degraded readable report.
    let headerOnly = DGZCrashCore.parseIPS(Data(#"{"name":"HeaderOnlyApp","bug_type":"309","timestamp":"2026-01-01","os_version":"iOS 26"}"#.utf8))
    expect(headerOnly != nil, "Metadata-only .ips degrades to non-nil report")
    expect(headerOnly?.name == "HeaderOnlyApp" && headerOnly?.bugType == "309", "Metadata-only fields extracted")
    expect(headerOnly?.category == .appCrash, "Metadata-only 309 still classifies appCrash by bug_type")

    // Filters.
    expect(DGZCrashFilter.all.matches(.other), "Filter all matches other")
    expect(DGZCrashFilter.kernelPanic.matches(.kernelPanic) && !DGZCrashFilter.kernelPanic.matches(.jetsam), "Filter kernelPanic matches only panics")
    expect(DGZCrashFilter.jetsam.matches(.jetsam) && !DGZCrashFilter.jetsam.matches(.appCrash), "Filter jetsam matches only jetsam")
    expect(DGZCrashFilter.appCrash.matches(.appCrash), "Filter appCrash matches appCrash")

    // Max top frames cap (pass >5 frames -> <=5).
    var manyFrames = "{\"faultingThread\":0,\"usedImages\":[{\"name\":\"App\"}],\"threads\":[{\"frames\":["
    for i in 0..<10 {
        if i > 0 { manyFrames += "," }
        manyFrames += "{\"imageIndex\":0,\"symbol\":\"s\(i)\"}"
    }
    manyFrames += "]}]}"
    let manyReport = DGZCrashCore.parseIPS(Data(#"{"name":"A","bug_type":"309"}"#.utf8 + Data("\n".utf8) + Data(manyFrames.utf8)))
    expect(manyReport?.topFrames.count == 5, "topFrames capped at 5")
}

// MARK: - Spec 10 extra tests: avx

func runExtraAVX() {
    // APFS Vault recovery decision matrix.
    expect(AVXVaultCore.recoveryStateDecision(hasResidualBak: false, vaultExists: true) == .proceed,
           "AVX vault without residual and with manifest proceeds")
    expect(AVXVaultCore.recoveryStateDecision(hasResidualBak: true, vaultExists: true) == .abortResidualExists,
           "AVX residual .3106_pre_restore_bak blocks a new restore")
    expect(AVXVaultCore.recoveryStateDecision(hasResidualBak: false, vaultExists: false) == .errorVaultMissing,
           "AVX missing vault without residual reports vault missing")
    expect(AVXVaultCore.recoveryStateDecision(hasResidualBak: true, vaultExists: false) == .abortResidualExists,
           "AVX residual scene takes priority over missing vault")

    // Fixed scope and traversal containment.
    expect(AVXVaultCore.stagedSubdirectories == ["Documents", "Library/Application Support", "Library/Preferences"],
           "AVX stages the three fixed container subdirectories")
    expect(AVXVaultCore.containedPath(root: "/tmp/container-uuid", relativePath: "Documents") == "/tmp/container-uuid/Documents",
           "AVX relative Documents stays inside container root")
    expect(AVXVaultCore.containedPath(root: "/tmp/container-uuid", relativePath: "Library/../Documents") == nil,
           "AVX parent traversal component is rejected")
    expect(AVXVaultCore.containedPath(root: "/tmp/container-uuid", relativePath: "/Documents") == nil,
           "AVX absolute relative path is rejected")
    expect(AVXVaultCore.isPath("/a/root/child", insideRoot: "/a/root"), "AVX child is inside root")
    expectFalse(AVXVaultCore.isPath("/a/root2/child", insideRoot: "/a/root"),
                "AVX sibling prefix is not mistaken for child containment")
    expect(AVXVaultCore.isAllowedSubdirectory("Library/Preferences"), "AVX Preferences subdir allowed")
    expectFalse(AVXVaultCore.isAllowedSubdirectory("Library/Cookies"), "AVX other subdir not allowed")

    // Protected apps.
    expect(AVXVaultCore.isProtectedBundleID("com.qingtang.3106", currentBundleID: nil),
           "AVX protects 3106 bundle identifier")
    expect(AVXVaultCore.isProtectedBundleID("com.qingtang.3106.beta", currentBundleID: nil),
           "AVX protects bundle identifiers containing qingtang.3106")
    expect(AVXVaultCore.isProtectedBundleID("Com.Example.Current", currentBundleID: "com.example.current"),
           "AVX protects current running app bundle identifier case-insensitively")
    expectFalse(AVXVaultCore.isProtectedBundleID("com.tencent.xin", currentBundleID: "com.qingtang.3106"),
                "AVX ordinary third-party app is not protected")

    // Symlink handling policy: only link text, never follow target.
    expect(AVXVaultCore.entryDisposition(mode: 0o120755) == .cloneSymlinkTextOnly,
           "AVX symlink mode maps to symlink-text-only disposition")
    expect(AVXVaultCore.entryDisposition(mode: 0o040755) == .makeDirectory,
           "AVX directory mode maps to directory creation")
    expect(AVXVaultCore.entryDisposition(mode: 0o100644) == .cloneRegularFile,
           "AVX regular file mode maps to CoW regular file clone")
    expect(AVXVaultCore.entryDisposition(mode: 0o010644) == .skipUnsupported,
           "AVX FIFO mode is skipped, never followed")
    expect(AVXVaultCore.rollbackRelativeOrder(for: ["a", "b", "c"]) == ["c", "b", "a"],
           "AVX rollback order is strict reverse order")

    // Snapshot UUID directory validation.
    let uuidName = "01234567-89AB-CDEF-0123-456789ABCDEF"
    expect(AVXVaultCore.isSafeSnapshotDirectoryName(uuidName), "AVX canonical UUID directory name accepted")
    expectFalse(AVXVaultCore.isSafeSnapshotDirectoryName("../Documents"), "AVX traversal snapshot directory rejected")
    expectFalse(AVXVaultCore.isSafeSnapshotDirectoryName(".building-01234567"), "AVX building temp directory not indexable")

    // WAL age policy: 5-second threshold plus bounded future clock skew.
    let now = Date(timeIntervalSince1970: 10_000)
    expect(AVXVaultCore.isWALFileName("note.sqlite-wal"), "AVX detects sqlite -wal filename")
    expect(AVXVaultCore.isWALFileName("APP.DB-WAL"), "AVX WAL suffix check is case-insensitive")
    expectFalse(AVXVaultCore.isWALFileName("app.db-shm"), "AVX shm is not treated as WAL filename")
    expect(AVXVaultCore.isActiveWALModification(modificationDate: now.addingTimeInterval(-2), now: now),
           "AVX WAL modified 2 seconds ago is active")
    expectFalse(AVXVaultCore.isActiveWALModification(modificationDate: now.addingTimeInterval(-8), now: now),
                "AVX WAL modified 8 seconds ago is not in the 5-second active window")
    expect(AVXVaultCore.isActiveWALModification(modificationDate: now.addingTimeInterval(10), now: now),
           "AVX small positive clock skew is treated cautiously as active")

    // Container metadata file protection.
    expect(AVXVaultCore.isProtectedContainerMetadataPath("/private/var/mobile/Containers/Data/Application/01234567-89AB-CDEF-0123-456789ABCDEF/.com.apple.mobile_container_manager.metadata.plist"),
           "AVX protects container root metadata plist")
    expect(AVXVaultCore.isProtectedContainerMetadataPath("/var/mobile/Containers/Bundle/Application/01234567-89AB-CDEF-0123-456789ABCDEF/.app/.com.apple.mobile_container_manager.metadata.plist"),
           "AVX protects metadata plist under /var Containers root too")
    expect(AVXVaultCore.isProtectedContainerMetadataPath("/tmp/Metadata.appinfo"),
           "AVX protects Metadata.appinfo at any location")
    expect(AVXVaultCore.isProtectedContainerMetadataPath("/tmp/subdir/Metadata.bundle"),
           "AVX protects Metadata.bundle at any location")
    expectFalse(AVXVaultCore.isProtectedContainerMetadataPath("/tmp/Metadata.plist"),
                "AVX ordinary Metadata.plist is not over-blocked")
    expectFalse(AVXVaultCore.isProtectedContainerMetadataPath("/tmp/.com.apple.mobile_container_manager.metadata.plist"),
                "AVX container manager plist outside Containers tree is not blocked")

    // WiFi security headers (upstream f449d10).
    let binaryHeaders = WiFiSharePolicy.securityHeaderLines(forHTML: false)
    expect(binaryHeaders.count == 4, "AVX WiFi adds the four upstream security headers")
    expect(binaryHeaders.contains("X-Content-Type-Options: nosniff"), "AVX WiFi adds nosniff")
    expect(binaryHeaders.contains("X-Frame-Options: DENY"), "AVX WiFi adds frame DENY")
    expect(binaryHeaders.contains("Referrer-Policy: no-referrer"), "AVX WiFi adds no-referrer")
    expect(binaryHeaders.contains("Content-Security-Policy: default-src 'none'; frame-ancestors 'none'"),
           "AVX WiFi binary/API responses get strict CSP")
    expect(WiFiSharePolicy.securityHeaderLines(forHTML: true).contains(where: {
        $0.contains("script-src 'unsafe-inline'") && $0.contains("frame-ancestors 'none'")
    }), "AVX WiFi HTML CSP supports inline app UI while denying framing")
    expectFalse(WiFiSharePolicy.securityHeaderLines(forHTML: false).contains(where: {
        $0.hasPrefix("Content-Length:") || $0.hasPrefix("Cache-Control:")
    }), "AVX security header helper never duplicates Content-Length or Cache-Control")

    // WiFi containment resolves symlinks and rejects links escaping root.
    do {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("avx-wifi-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        try Data("inside".utf8).write(to: root.appendingPathComponent("inside.txt"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("escape"),
            withDestinationURL: outside
        )
        expect(WiFiSharePolicy.containedPath("/inside.txt", within: root) != nil,
               "AVX WiFi allows regular file inside share root")
        expect(WiFiSharePolicy.containedPath("/escape/secret.txt", within: root) == nil,
               "AVX WiFi rejects symlink path escaping share root")
        expect(WiFiSharePolicy.isResolvedPath(root.path + "/a", withinRoot: root.path),
               "AVX WiFi pure resolved-path boundary accepts child")
        expectFalse(WiFiSharePolicy.isResolvedPath(root.path + "-other/a", withinRoot: root.path),
                    "AVX WiFi pure resolved-path boundary rejects sibling prefix")
    } catch {
        expect(false, "AVX WiFi symlink test setup failed: \(error.localizedDescription)")
    }

    // CSStore2 candidate table and 27.3 release layout end-to-end fixture.
    let labels = LaunchServicesStore.candidateLayoutLabels
    let requiredNewLabels = ["27.3b-confirmed", "27.3c-confirmed", "27.3d", "27.3s", "27.3r", "27.3t"]
    for label in requiredNewLabels {
        expect(labels.contains(label), "AVX CSStore candidate includes \(label)")
    }
    expect(labels.contains("27.3") && labels.contains("27.3b") && labels.contains("27.3c"),
           "AVX CSStore keeps all previous 27.3 candidates")
    expect(Set(labels).count == labels.count, "AVX CSStore candidate labels are unique")
    expect(labels.count == 11 + 6, "AVX CSStore appended six layouts to the eleven existing candidates")
    expect(labels.lastIndex(of: "27.3")! < labels.firstIndex(of: "27.3s")!,
           "AVX new 27.3 candidates do not change tie priority of older candidates")

    func le32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
         UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
    }
    func stringEntry(id: UInt32, _ text: String) -> [UInt8] {
        var entry = le32(id) + le32(UInt32(text.utf8.count)) + Array(text.utf8)
        while entry.count % 4 != 0 { entry.append(0) }
        return entry
    }
    let bundleIDText = "com.example.avx273"
    let containerPath = "/private/var/mobile/Containers/Data/Application/01234567-89AB-CDEF-0123-456789ABCDEF"
    var recordBody = [UInt8](repeating: 0, count: Int(0x260))
    func putRef(_ value: UInt32, at offset: Int) {
        for (index, byte) in le32(value).enumerated() { recordBody[offset + index] = byte }
    }
    putRef(1 << 2, at: 0x0c)
    putRef(2 << 2, at: 0x6c)
    putRef(3 << 2, at: 0x70)
    putRef(3 << 2, at: 0x78)
    var bytes = Array("bdsl".utf8) + le32(0x1000) + le32(0) + le32(0x260) + recordBody
        + stringEntry(id: 1, bundleIDText)
        + stringEntry(id: 2, containerPath)
        + stringEntry(id: 3, "AVX273")
    while bytes.count < LaunchServicesStore.minimumStoreBytes { bytes.append(0) }
    if let snapshot = LaunchServicesStore.parse(Data(bytes)) {
        expect(snapshot.layoutLabel == "27.3s", "AVX 0x260 release fixture selects 27.3s layout")
        expect(snapshot.containerBundleIDs.values.contains(bundleIDText)
            || snapshot.bundleNames.keys.contains(bundleIDText),
            "AVX 27.3s layout resolves bundle identifier from fixture")
    } else {
        expect(false, "AVX 27.3s synthetic store failed to parse")
    }
}

// MARK: - Spec 10 HubSearchCore unit tests

func runExtraHubSearchTests() {
    let items: [HubSearchItem] = [
        HubSearchItem(id: "w", titleKey: "t_wallet", detailKey: "d_wallet", icon: "creditcard.fill", keywords: "wallet card face 卡面"),
        HubSearchItem(id: "w2", titleKey: "t_watch", detailKey: "d_watch", icon: "applewatch", keywords: "watch pairing"),
        HubSearchItem(id: "air", titleKey: "t_air", detailKey: "d_air", icon: "dot.radiowaves.left.and.right", keywords: "airdrop"),
        HubSearchItem(id: "r", titleKey: "t_ring", detailKey: "d_ring", icon: "bell.fill", keywords: "ringtone Nhạc chuông"),
        HubSearchItem(id: "rc", titleKey: "t_call", detailKey: "d_call", icon: "phone.fill", keywords: "ringtone")
    ]
    let strings = [
        "t_wallet": "钱包卡面定制", "d_wallet": "卡面裁剪与批量替换",
        "t_watch": "手表配对", "d_watch": "跨版本解除限制",
        "t_air": "隔空投送", "d_air": "对所有人开放",
        "t_ring": "铃声", "d_ring": "制作与直写",
        "t_call": "通话录音提示音", "d_call": "静音开关"
    ]
    let dict: (String) -> String = { strings[$0] ?? $0 }

    expect(HubSearchCore.search(items, query: "", textForKey: dict).isEmpty, "empty query returns no list")
    expect(HubSearchCore.search(items, query: "   ", textForKey: dict).isEmpty, "whitespace query returns no list")
    expect(HubSearchCore.search(items, query: "卡面", textForKey: dict).first?.id == "w", "Chinese keyword matches wallet item")
    expect(HubSearchCore.search(items, query: "wallet", textForKey: dict).first?.id == "w", "English synonym keyword matches")
    expect(HubSearchCore.search(items, query: "watch 配对", textForKey: dict).map { $0.id } == ["w2"], "multi-token AND matches only watch")
    expect(HubSearchCore.search(items, query: "nhac chuong", textForKey: dict).first?.id == "r", "diacritic-insensitive Vietnamese match")
    expect(HubSearchCore.search(items, query: "不存在的功能xyz", textForKey: dict).isEmpty, "no-match query returns empty")
    expect(HubSearchCore.search(items, query: "ringtone", textForKey: dict).map { $0.id } == ["r", "rc"], "ring keyword matches via keywords for ring/call")
    let ringRankItems: [HubSearchItem] = [
        HubSearchItem(id: "kw", titleKey: "t_call", detailKey: "d_call", icon: "a", keywords: "铃声"),
        HubSearchItem(id: "exact", titleKey: "t_ring", detailKey: "d_ring", icon: "b", keywords: "")
    ]
    expect(HubSearchCore.search(ringRankItems, query: "铃声", textForKey: dict).first?.id == "exact", "title match ranked above keyword-only match")
}
