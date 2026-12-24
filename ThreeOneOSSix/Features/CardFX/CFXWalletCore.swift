// SPDX-License-Identifier: GPL-3.0-only
// Wallet card face pure rules (Foundation only). Shared across iOS and macOS tests.

import Foundation

struct CFXWalletArtSpec: Equatable {
    let name: String
    let isPDF: Bool
    let width: Int
    let height: Int
}

struct CFXWalletDesignPreset: Equatable {
    let id: String
    let name: String
    let headline: String
    let subline: String
    let category: String
    let top: [Double]
    let bottom: [Double]
    let text: [Double]
    let accent: [Double]
}

enum CFXWalletCore {
    static let passesGrantPath = "/private/var/mobile/Library/Passes"
    static let libraryFallbackGrantPath = "/private/var/mobile/Library"
    static let cardsRootCandidates = [
        "/private/var/mobile/Library/Passes/Cards",
        "/private/var/mobile/Library/Passes"
    ]
    static let passbookBundleID = "com.apple.Passbook"
    static let defaultTargetAspect = 1536.0 / 969.0

    static let cacheLeafNames = ["FrontFace", "Preview", "PlaceHolder"]
    static let cacheDirectoryExtensions = [".cache", ".pkcache"]
    static let cacheCorruptedText = "corrupted"
    static var cacheCorruptedData: Data { Data(cacheCorruptedText.utf8) }

    // Exact 15 entries of upstream CardStore.artNames. (Upstream array contains 15 names,
    // not 16.) Sizes follow upstream CardStore.artKind(for:) and Skins.pdf page size.
    static let artSpecs: [CFXWalletArtSpec] = [
        CFXWalletArtSpec(name: "cardBackgroundCombined@3x.png", isPDF: false, width: 1536, height: 969),
        CFXWalletArtSpec(name: "cardBackgroundCombined@2x.png", isPDF: false, width: 1024, height: 646),
        CFXWalletArtSpec(name: "cardBackgroundCombined.png", isPDF: false, width: 512, height: 323),
        CFXWalletArtSpec(name: "cardBackgroundCombined.pdf", isPDF: true, width: 1536, height: 969),
        CFXWalletArtSpec(name: "strip@3x.png", isPDF: false, width: 1536, height: 969),
        CFXWalletArtSpec(name: "strip@2x.png", isPDF: false, width: 1024, height: 646),
        CFXWalletArtSpec(name: "strip.png", isPDF: false, width: 512, height: 323),
        CFXWalletArtSpec(name: "strip.pdf", isPDF: true, width: 1536, height: 969),
        CFXWalletArtSpec(name: "background@3x.png", isPDF: false, width: 1536, height: 969),
        CFXWalletArtSpec(name: "background@2x.png", isPDF: false, width: 1024, height: 646),
        CFXWalletArtSpec(name: "background.png", isPDF: false, width: 512, height: 323),
        CFXWalletArtSpec(name: "background.pdf", isPDF: true, width: 1536, height: 969),
        CFXWalletArtSpec(name: "diffuse@3x.png", isPDF: false, width: 1536, height: 969),
        CFXWalletArtSpec(name: "diffuse@2x.png", isPDF: false, width: 1024, height: 646),
        CFXWalletArtSpec(name: "diffuse.png", isPDF: false, width: 512, height: 323)
    ]

    static var artWhitelist: Set<String> { Set(artSpecs.map { $0.name }) }

    static func artSpec(for name: String) -> CFXWalletArtSpec? {
        guard isSafeArtworkName(name) else { return nil }
        return artSpecs.first { $0.name == name }
    }

    static func isSafeArtworkName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains(".."),
              name.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        return artWhitelist.contains(name)
    }

    /// Card ID is the `.pkpass` folder basename. Only ASCII letters, digits, `-` and `_`.
    static func validCardID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 200 else { return false }
        for scalar in id.unicodeScalars {
            guard scalar.isASCII else { return false }
            let isAlphaNum = (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
            let allowed = isAlphaNum || scalar == "-" || scalar == "_"
            guard allowed else { return false }
        }
        return true
    }

    static func passFolderName(forCardID cardID: String) -> String? {
        guard validCardID(cardID) else { return nil }
        return cardID + ".pkpass"
    }

    static func cardID(fromPassFolderName name: String) -> String? {
        guard name.hasSuffix(".pkpass") else { return nil }
        let id = String(name.dropLast(".pkpass".count))
        return validCardID(id) ? id : nil
    }

    /// Relative cache file paths under the cards root (only used after validCardID passes).
    static func cacheRelativePaths(cardID: String) -> [String] {
        guard validCardID(cardID) else { return [] }
        var out: [String] = []
        for ext in cacheDirectoryExtensions {
            for leaf in cacheLeafNames {
                out.append("\(cardID)\(ext)/\(leaf)")
            }
        }
        return out
    }

    static func isValidOutputSize(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= 16_384 && height <= 16_384
    }

    /// Cover-fit crop rectangle in source pixel coordinates.
    /// `zoom` < 1 is clamped to 1. `offsetX`/`offsetY` are pan fractions of the crop window:
    /// positive offsetX (drag image right) shifts the crop window left. Extreme offsets are
    /// clamped so the crop rectangle never leaves the source bounds (no black borders).
    static func computeCropRect(
        sourceWidth: Double,
        sourceHeight: Double,
        zoom: Double,
        offsetX: Double,
        offsetY: Double,
        targetAspect: Double = 1536.0 / 969.0
    ) -> (x: Double, y: Double, width: Double, height: Double) {
        guard sourceWidth.isFinite, sourceHeight.isFinite,
              sourceWidth > 0, sourceHeight > 0,
              targetAspect.isFinite, targetAspect > 0 else {
            return (x: 0, y: 0, width: 0, height: 0)
        }
        let safeZoom = min(max(zoom.isFinite ? zoom : 1.0, 1.0), 64.0)
        let baseW: Double
        let baseH: Double
        if sourceWidth / sourceHeight > targetAspect {
            baseH = sourceHeight
            baseW = sourceHeight * targetAspect
        } else {
            baseW = sourceWidth
            baseH = sourceWidth / targetAspect
        }
        let cropW = min(sourceWidth, max(0.000001, baseW / safeZoom))
        let cropH = min(sourceHeight, max(0.000001, baseH / safeZoom))
        let maxOffsetX = (sourceWidth - cropW) / (2.0 * cropW)
        let maxOffsetY = (sourceHeight - cropH) / (2.0 * cropH)
        let rawX = offsetX.isFinite ? offsetX : 0.0
        let rawY = offsetY.isFinite ? offsetY : 0.0
        let clampedX = min(max(rawX, -maxOffsetX), maxOffsetX)
        let clampedY = min(max(rawY, -maxOffsetY), maxOffsetY)
        let x = min(max((sourceWidth - cropW) / 2.0 - clampedX * cropW, 0.0), sourceWidth - cropW)
        let y = min(max((sourceHeight - cropH) / 2.0 - clampedY * cropH, 0.0), sourceHeight - cropH)
        return (x: x, y: y, width: cropW, height: cropH)
    }

    static func clampedOffset(
        sourceWidth: Double,
        sourceHeight: Double,
        zoom: Double,
        offsetX: Double,
        offsetY: Double,
        targetAspect: Double = 1536.0 / 969.0
    ) -> (offsetX: Double, offsetY: Double) {
        let rect = computeCropRect(
            sourceWidth: sourceWidth, sourceHeight: sourceHeight,
            zoom: zoom, offsetX: offsetX, offsetY: offsetY, targetAspect: targetAspect
        )
        guard rect.width > 0, rect.height > 0 else { return (0, 0) }
        let ox = ((sourceWidth - rect.width) / 2.0 - rect.x) / rect.width
        let oy = ((sourceHeight - rect.height) / 2.0 - rect.y) / rect.height
        return (ox, oy)
    }

    static let categoryIDs = ["brokeMoney", "darkHumour", "funny", "clean", "dark", "colourful"]

    private static let rawPresetJSON = #"""
[
{"id":"broke","name":"Can't Be Broke","headline":"U CAN'T BE BROKE IF U DON'T CHECK UR BANK ACCOUNT","subline":"balance: vibes only","top":[0.98,0.8,0.1],"bottom":[0.96,0.55,0.08],"text":[0.08,0.08,0.1],"accent":[1.0,1.0,1.0],"category":"brokeMoney"},
{"id":"processing","name":"Processing…","headline":"MY BANK ACCOUNT: PROCESSING…","subline":"savings: 0% · snacks: 100%","top":[0.96,0.93,0.87],"bottom":[0.9,0.84,0.74],"text":[0.05,0.1,0.28],"accent":[0.9,0.2,0.16],"category":"funny"},
{"id":"declined","name":"Declined Era","headline":"DECLINED IS MY LOVE LANGUAGE","subline":"try again? absolutely not","top":[0.1,0.02,0.16],"bottom":[0.38,0.05,0.42],"text":[1.0,1.0,1.0],"accent":[1.0,0.35,0.75],"category":"darkHumour"},
{"id":"payday","name":"Payday Millionaire","headline":"PAYDAY MILLIONAIRE (FOR 4 HOURS)","subline":"rich in spirit, poor by Friday","top":[0.02,0.35,0.22],"bottom":[0.05,0.65,0.38],"text":[1.0,1.0,1.0],"accent":[1.0,0.85,0.25],"category":"brokeMoney"},
{"id":"midnight","name":"Midnight","headline":"MIDNIGHT","subline":"tap to pay, no questions asked","top":[0.03,0.04,0.1],"bottom":[0.1,0.14,0.32],"text":[1.0,1.0,1.0],"accent":[0.45,0.7,1.0],"category":"dark"},
{"id":"sunset","name":"Sunset","headline":"GOLDEN HOUR","subline":"spending like it's summer","top":[0.98,0.45,0.25],"bottom":[0.72,0.16,0.45],"text":[1.0,1.0,1.0],"accent":[1.0,0.85,0.4],"category":"colourful"},
{"id":"mint","name":"Mint Fresh","headline":"FRESH FUNDS","subline":"new card, who dis?","top":[0.55,0.95,0.82],"bottom":[0.15,0.72,0.62],"text":[0.02,0.25,0.22],"accent":[1.0,1.0,1.0],"category":"clean"},
{"id":"mono","name":"Mono","headline":"LESS, BUT BETTER","subline":"minimal card, maximal taps","top":[0.96,0.96,0.96],"bottom":[0.78,0.78,0.8],"text":[0.08,0.08,0.1],"accent":[0.08,0.08,0.1],"category":"clean"},
{"id":"tap-pray","name":"Tap and Pray","headline":"TAP AND PRAY","subline":"contactless confidence, zero evidence","top":[0.04,0.12,0.27],"bottom":[0.05,0.49,0.48],"text":[1.0,1.0,1.0],"accent":[0.96,0.77,0.26],"category":"funny"},
{"id":"main-character","name":"Main Character","headline":"MAIN CHARACTER ENERGY","subline":"budget of a background extra","top":[0.42,0.12,0.75],"bottom":[1.0,0.18,0.58],"text":[1.0,1.0,1.0],"accent":[1.0,0.88,0.3],"category":"funny"},
{"id":"goblin","name":"Professional Goblin","headline":"PROFESSIONAL GOBLIN","subline":"paid in snacks and bad decisions","top":[0.08,0.33,0.18],"bottom":[0.3,0.49,0.06],"text":[1.0,0.97,0.88],"accent":[0.98,0.57,0.24],"category":"funny"},
{"id":"no-thoughts","name":"No Thoughts","headline":"NO THOUGHTS, JUST TAP","subline":"brain empty, basket full","top":[0.49,0.83,0.99],"bottom":[0.77,0.71,0.99],"text":[0.09,0.15,0.33],"accent":[1.0,1.0,1.0],"category":"funny"},
{"id":"menace","name":"Certified Menace","headline":"CERTIFIED MENACE","subline":"small purchases, huge consequences","top":[0.86,0.15,0.15],"bottom":[0.5,0.11,0.11],"text":[1.0,1.0,1.0],"accent":[0.99,0.88,0.28],"category":"funny"},
{"id":"treat","name":"Treat Yourself","headline":"TREAT YOURSELF (AGAIN)","subline":"future me can deal with it","top":[1.0,0.82,0.66],"bottom":[1.0,0.5,0.42],"text":[0.26,0.08,0.03],"accent":[1.0,0.97,0.93],"category":"funny"},
{"id":"mystery","name":"Mystery Shopper","headline":"MYSTERY CHARGE? THAT WAS ME","subline":"£4.99 at 2am, no memory","top":[0.15,0.15,0.16],"bottom":[0.22,0.19,0.64],"text":[1.0,1.0,1.0],"accent":[0.13,0.83,0.93],"category":"funny"},
{"id":"cardboard-royalty","name":"Cardboard Royalty","headline":"ROYALTY, BUT MAKE IT BROKE","subline":"crown imaginary, overdraft real","top":[0.35,0.11,0.53],"bottom":[0.04,0.04,0.04],"text":[1.0,1.0,1.0],"accent":[0.96,0.77,0.26],"category":"funny"},
{"id":"declined-again","name":"Declined Again","headline":"DECLINED AGAIN. SHOCKING.","subline":"the machine knows me too well","top":[0.04,0.04,0.04],"bottom":[0.5,0.11,0.11],"text":[1.0,1.0,1.0],"accent":[0.94,0.27,0.27],"category":"darkHumour"},
{"id":"jumpscare","name":"Balance Jumpscare","headline":"BALANCE: JUMPSCARE","subline":"open the app if you dare","top":[0.04,0.04,0.04],"bottom":[0.25,0.25,0.27],"text":[1.0,1.0,1.0],"accent":[0.64,0.9,0.21],"category":"darkHumour"},
{"id":"debt-fan","name":"Debt Collector Fan Club","headline":"DEBT COLLECTORS LOVE ME","subline":"at least someone calls","top":[0.2,0.25,0.33],"bottom":[0.01,0.02,0.09],"text":[0.89,0.91,0.94],"accent":[0.96,0.62,0.04],"category":"darkHumour"},
{"id":"flatline","name":"Financial Flatline","headline":"FINANCIALLY FLATLINING","subline":"still tapping, somehow","top":[0.0,0.0,0.0],"bottom":[0.07,0.31,0.29],"text":[0.8,0.98,0.95],"accent":[0.94,0.27,0.27],"category":"darkHumour"},
{"id":"overlord","name":"Overdraft Overlord","headline":"OVERDRAFT IS MY OVERLORD","subline":"I work for the bank now","top":[0.23,0.03,0.39],"bottom":[0.0,0.0,0.0],"text":[0.93,0.91,1.0],"accent":[0.75,0.75,0.75],"category":"darkHumour"},
{"id":"horror-wallet","name":"Horror Wallet","headline":"MY WALLET IS A HORROR FILM","subline":"every tap is a plot twist","top":[0.0,0.0,0.0],"bottom":[0.53,0.07,0.22],"text":[1.0,0.97,0.93],"accent":[0.86,0.15,0.15],"category":"darkHumour"},
{"id":"regret","name":"Buy Now, Regret","headline":"BUY NOW, REGRET FOREVER","subline":"interest rates included","top":[0.16,0.15,0.14],"bottom":[0.6,0.2,0.07],"text":[1.0,0.93,0.84],"accent":[0.98,0.57,0.24],"category":"darkHumour"},
{"id":"statement","name":"Statement Season","headline":"TAP NOW, CRY AT STATEMENT","subline":"emotional damage, itemised","top":[0.09,0.15,0.33],"bottom":[0.0,0.0,0.0],"text":[0.86,0.92,1.0],"accent":[0.96,0.45,0.71],"category":"darkHumour"},
{"id":"until-friday","name":"Until Friday","headline":"£3.47 UNTIL FRIDAY","subline":"a meal deal is a luxury now","top":[0.92,0.7,0.03],"bottom":[0.98,0.45,0.09],"text":[0.09,0.09,0.11],"accent":[1.0,0.97,0.93],"category":"brokeMoney"},
{"id":"decorative-savings","name":"Decorative Savings","headline":"SAVINGS: PURELY DECORATIVE","subline":"£0.00, but make it aesthetic","top":[0.65,0.77,0.63],"bottom":[1.0,0.97,0.88],"text":[0.08,0.33,0.18],"accent":[0.83,0.69,0.22],"category":"brokeMoney"},
{"id":"payday-vanished","name":"Payday Vanished","headline":"PAYDAY? GONE IN 60 SECONDS","subline":"rent ate first","top":[0.02,0.59,0.41],"bottom":[0.02,0.31,0.23],"text":[1.0,1.0,1.0],"accent":[0.96,0.77,0.26],"category":"brokeMoney"},
{"id":"credit-bin","name":"Credit Score Bin","headline":"CREDIT SCORE IN THE BIN","subline":"recycling not available","top":[0.44,0.44,0.48],"bottom":[0.15,0.15,0.16],"text":[1.0,1.0,1.0],"accent":[0.64,0.9,0.21],"category":"brokeMoney"},
{"id":"rich-memes","name":"Rich in Memes","headline":"RICH IN MEMES, POOR IN £","subline":"net worth: vibes","top":[0.93,0.28,0.6],"bottom":[0.49,0.23,0.93],"text":[1.0,1.0,1.0],"accent":[0.13,0.83,0.93],"category":"brokeMoney"},
{"id":"rent-due","name":"Rent Due","headline":"RENT DUE, VIBES OVERDUE","subline":"landlord gets paid, I get character","top":[0.76,0.25,0.05],"bottom":[0.53,0.07,0.22],"text":[1.0,0.97,0.93],"accent":[0.99,0.88,0.28],"category":"brokeMoney"},
{"id":"emergency-vibes","name":"Emergency Vibes","headline":"EMERGENCY FUND: GOOD VIBES","subline":"in case of emergency, panic","top":[0.06,0.46,0.43],"bottom":[0.09,0.15,0.33],"text":[1.0,1.0,1.0],"accent":[0.98,0.44,0.52],"category":"brokeMoney"},
{"id":"twelve-dream","name":"Twelve Pounds and a Dream","headline":"£12 AND A DREAM","subline":"dream currently on finance","top":[0.11,0.31,0.85],"bottom":[0.02,0.71,0.83],"text":[1.0,1.0,1.0],"accent":[0.99,0.88,0.28],"category":"brokeMoney"},
{"id":"arctic","name":"Arctic White","headline":"TAP & GO","subline":"£ · contactless","top":[1.0,1.0,1.0],"bottom":[0.91,0.93,0.95],"text":[0.15,0.15,0.16],"accent":[0.58,0.64,0.72],"category":"clean"},
{"id":"stone","name":"Stone","headline":"SIMPLE.","subline":"£ everyday spend","top":[0.96,0.95,0.92],"bottom":[0.89,0.85,0.78],"text":[0.16,0.15,0.14],"accent":[0.66,0.64,0.62],"category":"clean"},
{"id":"skyline","name":"Skyline","headline":"CLEAR SKIES","subline":"£ tap to pay","top":[0.96,0.98,1.0],"bottom":[0.84,0.92,0.97],"text":[0.09,0.15,0.33],"accent":[0.22,0.74,0.97],"category":"clean"},
{"id":"blush","name":"Blush","headline":"SOFT TOUCH","subline":"£ contactless","top":[1.0,0.97,0.97],"bottom":[0.96,0.85,0.86],"text":[0.31,0.03,0.14],"accent":[0.96,0.45,0.71],"category":"clean"},
{"id":"sand","name":"Sand Dune","headline":"CALM CASH","subline":"£ spend smart","top":[1.0,0.98,0.93],"bottom":[0.92,0.85,0.69],"text":[0.26,0.08,0.03],"accent":[0.83,0.69,0.22],"category":"clean"},
{"id":"lilac","name":"Frosted Lilac","headline":"LIGHT & EASY","subline":"£ tap & go","top":[0.98,0.97,1.0],"bottom":[0.89,0.85,0.96],"text":[0.23,0.03,0.39],"accent":[0.65,0.55,0.98],"category":"clean"},
{"id":"sage-clean","name":"Sage","headline":"QUIET MONEY","subline":"£ calm and collected","top":[0.94,0.97,0.93],"bottom":[0.81,0.89,0.78],"text":[0.1,0.18,0.1],"accent":[0.4,0.64,0.05],"category":"clean"},
{"id":"black-card","name":"Midnight Black","headline":"BLACK CARD","subline":"£ premium","top":[0.1,0.1,0.12],"bottom":[0.0,0.0,0.0],"text":[1.0,1.0,1.0],"accent":[0.75,0.75,0.75],"category":"dark"},
{"id":"vault","name":"Navy Vault","headline":"VAULT","subline":"£ secure spend","top":[0.06,0.13,0.25],"bottom":[0.02,0.04,0.09],"text":[1.0,1.0,1.0],"accent":[0.23,0.51,0.96],"category":"dark"},
{"id":"charcoal-gold","name":"Charcoal Gold","headline":"GOLD STANDARD","subline":"£ · VIP","top":[0.17,0.17,0.17],"bottom":[0.07,0.07,0.07],"text":[1.0,1.0,1.0],"accent":[0.83,0.69,0.22],"category":"dark"},
{"id":"emerald-night","name":"Emerald Night","headline":"EMERALD","subline":"£ contactless","top":[0.04,0.24,0.18],"bottom":[0.01,0.1,0.07],"text":[0.93,0.99,0.96],"accent":[0.06,0.73,0.51],"category":"dark"},
{"id":"noir","name":"Burgundy Noir","headline":"NOIR","subline":"£ evening spend","top":[0.24,0.04,0.08],"bottom":[0.08,0.01,0.03],"text":[1.0,0.97,0.93],"accent":[0.62,0.07,0.22],"category":"dark"},
{"id":"carbon","name":"Carbon","headline":"CARBON","subline":"£ tap. done.","top":[0.15,0.16,0.19],"bottom":[0.05,0.06,0.07],"text":[0.9,0.91,0.92],"accent":[0.13,0.83,0.93],"category":"dark"},
{"id":"royal-purple","name":"Royal Purple","headline":"ROYAL","subline":"£ premium plus","top":[0.16,0.08,0.33],"bottom":[0.05,0.02,0.13],"text":[1.0,1.0,1.0],"accent":[0.55,0.36,0.96],"category":"dark"},
{"id":"ocean","name":"Ocean Wave","headline":"MAKE WAVES","subline":"£ contactless","top":[0.0,0.78,1.0],"bottom":[0.0,0.45,1.0],"text":[1.0,1.0,1.0],"accent":[0.4,0.91,0.98],"category":"colourful"},
{"id":"bubblegum","name":"Bubblegum","headline":"POP!","subline":"£ fun money","top":[1.0,0.56,0.67],"bottom":[1.0,0.3,0.55],"text":[1.0,1.0,1.0],"accent":[0.99,0.88,0.28],"category":"colourful"},
{"id":"lime","name":"Lime Punch","headline":"ZESTY","subline":"£ fresh spend","top":[0.83,1.0,0.25],"bottom":[0.0,0.7,0.42],"text":[0.02,0.18,0.09],"accent":[1.0,1.0,1.0],"category":"colourful"},
{"id":"peach","name":"Peach Sorbet","headline":"SWEET SPEND","subline":"£ tap & go","top":[1.0,0.82,0.66],"bottom":[1.0,0.55,0.58],"text":[0.31,0.03,0.14],"accent":[1.0,1.0,1.0],"category":"colourful"},
{"id":"violet","name":"Electric Violet","headline":"NEON NIGHTS","subline":"£ · after dark","top":[0.56,0.18,0.89],"bottom":[1.0,0.0,0.66],"text":[1.0,1.0,1.0],"accent":[0.99,0.88,0.28],"category":"colourful"},
{"id":"tropical","name":"Tropical","headline":"PARADISE","subline":"£ holiday money","top":[0.0,0.9,0.63],"bottom":[0.0,0.66,0.91],"text":[1.0,1.0,1.0],"accent":[0.99,0.88,0.28],"category":"colourful"},
{"id":"fireworks","name":"Fireworks","headline":"SPARK","subline":"£ light it up","top":[1.0,0.32,0.18],"bottom":[0.87,0.14,0.46],"text":[1.0,1.0,1.0],"accent":[0.98,0.75,0.14],"category":"colourful"}
]
"""#

    static let presets: [CFXWalletDesignPreset] = {
        guard let data = rawPresetJSON.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String,
                  let headline = item["headline"] as? String,
                  let subline = item["subline"] as? String,
                  let category = item["category"] as? String,
                  let top = item["top"] as? [Double],
                  let bottom = item["bottom"] as? [Double],
                  let text = item["text"] as? [Double],
                  let accent = item["accent"] as? [Double] else { return nil }
            return CFXWalletDesignPreset(id: id, name: name, headline: headline, subline: subline,
                                         category: category, top: top, bottom: bottom,
                                         text: text, accent: accent)
        }
    }()
}
