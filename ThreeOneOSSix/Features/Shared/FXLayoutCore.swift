// Pure layout utilities for custom icon slots, layout snapshots and IconState checks.
// Foundation-only by design so it runs inside the macOS `run_policy_tests.sh` harness.

import Foundation

enum FXLayoutCore {
    typealias Layout = [String: Any]

    /// Reverse-DNS bundle identifier: at least two non-empty dot-separated
    /// segments made of ASCII letters, digits or hyphens (length <= 255).
    static func validBundleID(_ value: String) -> Bool {
        guard value.count >= 3, value.count <= 255 else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")
            }
        }
    }

    /// Parses a binary or XML plist dictionary without touching disk.
    static func layout(from data: Data) -> Layout? {
        guard !data.isEmpty,
              let obj = try? PropertyListSerialization.propertyList(
                  from: data, options: [], format: nil
              ) as? [String: Any] else { return nil }
        return obj
    }

    static func contains(_ id: String, in layout: Layout) -> Bool {
        for idFound in allStringSlotsIncludingFolders(in: layout) where idFound == id {
            return true
        }
        return false
    }

    /// Maps top-level page slots (`iconLists`) and optionally `buttonBar` string
    /// slots only. Non-string dict items (widgets) and folder dicts are preserved
    /// byte-for-byte in structure (never descended into, never stripped).
    static func mapStringSlots(
        in layout: Layout,
        includeButtonBar: Bool = true,
        transform: (String) -> String?
    ) -> Layout {
        var copy = layout
        if let pages = layout["iconLists"] as? [Any] {
            var nextPages: [Any] = []
            for pageValue in pages {
                guard let page = pageValue as? [Any] else {
                    nextPages.append(pageValue)
                    continue
                }
                var nextPage: [Any] = []
                for slot in page {
                    if let s = slot as? String {
                        if let mapped = transform(s) { nextPage.append(mapped) }
                    } else {
                        nextPage.append(slot)
                    }
                }
                nextPages.append(nextPage)
            }
            copy["iconLists"] = nextPages
        }
        if includeButtonBar, let bar = layout["buttonBar"] as? [Any] {
            var nextBar: [Any] = []
            for slot in bar {
                if let s = slot as? String {
                    if let mapped = transform(s) { nextBar.append(mapped) }
                } else {
                    nextBar.append(slot)
                }
            }
            copy["buttonBar"] = nextBar
        }
        return copy
    }

    /// Collects all String leaf slots on pages, inside folder pages and on
    /// buttonBar (widgets/dicts ignored).
    static func allStringSlotsIncludingFolders(in layout: Layout) -> [String] {
        var out: [String] = []
        func collectItems(_ items: [Any]) {
            for item in items {
                if let s = item as? String {
                    out.append(s)
                } else if let d = item as? [String: Any],
                          let innerPages = d["iconLists"] as? [Any] {
                    for p in innerPages {
                        if let arr = p as? [Any] { collectItems(arr) }
                    }
                }
            }
        }
        if let pages = layout["iconLists"] as? [Any] {
            for p in pages {
                if let arr = p as? [Any] { collectItems(arr) }
            }
        }
        if let bar = layout["buttonBar"] as? [Any] { collectItems(bar) }
        return out
    }

    /// Multiset of app bundle IDs (`validBundleID`) so WebClip pseudo-IDs or
    /// non-dotted tokens are not mistaken for installed app bundle IDs.
    static func appBundleMultiset(in layout: Layout) -> [String: Int] {
        var counts: [String: Int] = [:]
        for slot in allStringSlotsIncludingFolders(in: layout) where validBundleID(slot) {
            counts[slot, default: 0] += 1
        }
        return counts
    }

    static func multisetsMatch(_ a: [String: Int], _ b: [String: Int]) -> Bool {
        a == b
    }

    /// Facet-style icon-slot replacement for custom WebClips:
    /// - `hideOriginal == true`: replace `bundle` occurrences with `clip`; if
    ///   `bundle` is absent (already hidden), keep a single `clip` on the last page.
    /// - `hideOriginal == false`: remove all `clip` copies, restore `bundle` into
    ///   one previously recorded slot if `wasReplaced` and `bundle` missing.
    /// Returns `true` only when `layout` actually changed.
    @discardableResult
    static func update(
        _ layout: inout Layout,
        bundle: String,
        clip: String,
        wasReplaced: Bool,
        hideOriginal: Bool?
    ) -> Bool {
        let original = layout
        let hasOriginal = contains(bundle, in: layout)
        var restored = false
        var keptClip = false
        let keepPosition = hideOriginal == true && !hasOriginal

        layout = mapStringSlots(in: layout) { id in
            guard id == clip else { return id }
            if keepPosition && !keptClip {
                keptClip = true
                return clip
            }
            if wasReplaced && !hasOriginal && !restored && !keepPosition {
                restored = true
                return bundle
            }
            return nil
        }

        guard let hideOriginal else { return false }
        if hideOriginal && hasOriginal {
            layout = mapStringSlots(in: layout) { $0 == bundle ? clip : $0 }
            return layoutSignature(layout) != layoutSignature(original)
        }
        if !keptClip {
            var pages = (layout["iconLists"] as? [Any]) ?? []
            if var last = pages.last as? [Any] {
                last.append(clip)
                pages[pages.count - 1] = last
            } else {
                pages.append([clip])
            }
            layout["iconLists"] = pages
        }
        return layoutSignature(layout) != layoutSignature(original)
    }

    static func removingElement(_ element: String, from layout: inout Layout) {
        layout = mapStringSlots(in: layout) { $0 == element ? nil : $0 }
    }

    /// Strict IconState structure validator:
    /// - `iconLists` non-empty array of page arrays, last page non-empty;
    /// - page items are String or dictionary (widget or folder);
    /// - folder dictionaries (`iconLists` key present) are allowed one level
    ///   deep (`maxFolderDepth`, default 1); inside folder pages only String
    ///   slots are allowed (no nested folders inside folders, no widget dicts);
    /// - `buttonBar` (if present) contains only non-empty Strings;
    /// - non-dictionary, non-String primitives (numbers, booleans, arrays, null)
    ///   never allowed in slot arrays.
    /// Returns `nil` when valid or a short stable reason code string.
    static func structureProblem(_ root: Layout, maxFolderDepth: Int = 1) -> String? {
        guard let pages = root["iconLists"] as? [Any], !pages.isEmpty else {
            return "missing_iconLists"
        }
        for (index, pageValue) in pages.enumerated() {
            guard let page = pageValue as? [Any] else { return "bad_page" }
            if index == pages.count - 1 && page.isEmpty { return "empty_last_page" }
            for item in page {
                if let s = item as? String {
                    if s.isEmpty { return "empty_slot_string" }
                    continue
                }
                if let dict = item as? [String: Any] {
                    if dict["iconLists"] != nil {
                        if maxFolderDepth < 1 { return "nested_folder" }
                        if let p = folderProblem(dict, depth: 1, maxDepth: maxFolderDepth) { return p }
                    }
                    continue // widget / metadata dictionary preserved untouched
                }
                return "bad_item_type"
            }
        }
        if let barValue = root["buttonBar"] {
            guard let bar = barValue as? [Any] else { return "bad_buttonBar" }
            for item in bar {
                guard let s = item as? String, !s.isEmpty else { return "bad_buttonBar_item" }
            }
        }
        return nil
    }

    private static func folderProblem(_ folder: [String: Any], depth: Int, maxDepth: Int) -> String? {
        guard let pages = folder["iconLists"] as? [Any], !pages.isEmpty else { return "bad_folder_pages" }
        if depth >= maxDepth {
            for p in pages {
                guard let arr = p as? [Any] else { return "bad_folder_page" }
                for item in arr {
                    if let s = item as? String, !s.isEmpty { continue }
                    // Non-folder dictionaries inside folders are rejected to keep
                    // strict iOS folder slot semantics.
                    return "nested_or_nonstr_folder_item"
                }
            }
        }
        if let name = folder["displayName"], !(name is String) { return "bad_folder_name" }
        return nil
    }

    static func layoutSignature(_ layout: Layout) -> String {
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: layout, format: .xml, options: 0
        ) else { return UUID().uuidString }
        return data.base64EncodedString()
    }
}
