// Pure local Home Screen layout transforms and snapshot index models for 3106.
// Foundation-only by design so it runs inside the macOS policy test harness.

import Foundation

enum HLXTransformKind: String, CaseIterable, Identifiable, Sendable {
    case sortAZ
    case sortZA
    case groupByInitialLetter
    case ungroupAllFolders

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .sortAZ: return "hlx.kind.sortAZ"
        case .sortZA: return "hlx.kind.sortZA"
        case .groupByInitialLetter: return "hlx.kind.group"
        case .ungroupAllFolders: return "hlx.kind.ungroup"
        }
    }

    var subtitleKey: String {
        switch self {
        case .sortAZ: return "hlx.kind.sortAZ.sub"
        case .sortZA: return "hlx.kind.sortZA.sub"
        case .groupByInitialLetter: return "hlx.kind.group.sub"
        case .ungroupAllFolders: return "hlx.kind.ungroup.sub"
        }
    }

    var systemImage: String {
        switch self {
        case .sortAZ: return "textformat.abc"
        case .sortZA: return "textformat.abc"
        case .groupByInitialLetter: return "folder.badge.plus"
        case .ungroupAllFolders: return "folder.badge.minus"
        }
    }
}

struct HLXLayoutSnapshotMeta: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let createdAt: Date
    let fileName: String
    let appCount: Int
}

enum HLXCore {
    typealias Layout = FXLayoutCore.Layout

    static let maxSnapshotNameLength = 40
    static let defaultPageCapacity = 20
    /// iOS folder pages use a 3×3 grid (9 slots per folder page in Facet).
    static let folderPageCapacity = 9

    struct WidgetAnchor {
        let page: Int
        let index: Int
        let item: Any
    }

    // MARK: - Slot classification

    static func isFolderDictionary(_ item: Any) -> Bool {
        guard let dict = item as? [String: Any],
              let pages = dict["iconLists"] as? [Any],
              !pages.isEmpty else { return false }
        if let listType = dict["listType"] as? String, listType != "folder" {
            return false
        }
        for pageValue in pages {
            guard let page = pageValue as? [Any],
                  page.allSatisfy({ $0 is String }) else { return false }
        }
        return true
    }

    static func folderStrings(_ folder: [String: Any]) -> [String] {
        guard let pages = folder["iconLists"] as? [Any] else { return [] }
        return pages.flatMap { ($0 as? [Any]) ?? [] }.compactMap { $0 as? String }
    }

    static func makeFolder(
        displayName: String,
        strings: [String],
        pageCapacity: Int = HLXCore.folderPageCapacity
    ) -> Layout {
        let cap = max(1, min(16, pageCapacity))
        var innerPages: [Any] = []
        var index = 0
        while index < strings.count {
            let end = min(strings.count, index + cap)
            innerPages.append(strings[index..<end].map { $0 as Any })
            index = end
        }
        return [
            "displayName": displayName,
            "iconLists": innerPages,
            "listType": "folder"
        ]
    }

    // MARK: - Unified transform entry

    /// Applies a deterministic, offline transform. Dock (`buttonBar`) is never
    /// modified. Output is rejected (`nil`) if the app multiset (or full string
    /// slot multiset) changes or input pages cannot be read safely.
    static func transform(
        _ kind: HLXTransformKind,
        in root: Layout,
        namesByBundleID: [String: String] = [:],
        pageCapacity: Int = HLXCore.defaultPageCapacity,
        folderPageCapacity: Int = HLXCore.folderPageCapacity
    ) -> Layout? {
        let beforeApps = FXLayoutCore.appBundleMultiset(in: root)
        let beforeStrings = stringMultiset(FXLayoutCore.allStringSlotsIncludingFolders(in: root))
        let originalBar = serializedValue(root["buttonBar"])

        let output: Layout?
        switch kind {
        case .sortAZ:
            output = performSort(in: root, ascending: true, names: namesByBundleID, pageCapacity: pageCapacity)
        case .sortZA:
            output = performSort(in: root, ascending: false, names: namesByBundleID, pageCapacity: pageCapacity)
        case .groupByInitialLetter:
            output = performGroup(
                in: root,
                names: namesByBundleID,
                pageCapacity: pageCapacity,
                folderPageCapacity: folderPageCapacity
            )
        case .ungroupAllFolders:
            output = performUngroup(in: root, pageCapacity: pageCapacity)
        }

        guard let newRoot = output,
              let pages = newRoot["iconLists"] as? [Any],
              !pages.isEmpty else {
            return nil
        }
        // Unified conservation exit guard for every transform.
        guard FXLayoutCore.multisetsMatch(beforeApps, FXLayoutCore.appBundleMultiset(in: newRoot)),
              stringMultiset(FXLayoutCore.allStringSlotsIncludingFolders(in: newRoot)) == beforeStrings else {
            return nil
        }
        // Dock must stay byte-for-byte identical.
        if let originalBar, serializedValue(newRoot["buttonBar"]) != originalBar {
            return nil
        }
        return newRoot
    }

    // MARK: - Pure transforms

    private static func parsedPages(_ root: Layout) -> [[Any]]? {
        guard let rawPages = root["iconLists"] as? [Any] else { return nil }
        var pages: [[Any]] = []
        for raw in rawPages {
            guard let page = raw as? [Any] else { return nil }
            pages.append(page)
        }
        return pages
    }

    private static func performSort(
        in root: Layout,
        ascending: Bool,
        names: [String: String],
        pageCapacity: Int
    ) -> Layout? {
        guard let pages = parsedPages(root) else { return nil }
        var looseStrings: [String] = []
        for page in pages {
            for item in page {
                if let s = item as? String { looseStrings.append(s) }
            }
        }
        let sorted = sortStrings(looseStrings, ascending: ascending, names: names)
        var cursor = 0
        var movable: [Any] = []
        var widgets: [WidgetAnchor] = []
        var originalLengths: [Int] = []

        for (pageIndex, page) in pages.enumerated() {
            originalLengths.append(page.count)
            for (itemIndex, item) in page.enumerated() {
                if item is String {
                    movable.append(sorted[cursor])
                    cursor += 1
                } else if isFolderDictionary(item), let folder = item as? [String: Any] {
                    // Existing folders stay intact during name sorting.
                    movable.append(folder)
                } else {
                    widgets.append(WidgetAnchor(page: pageIndex, index: itemIndex, item: item))
                }
            }
        }

        var result = root
        result["iconLists"] = paginatePreservingWidgets(
            movable: movable,
            widgets: widgets,
            originalPageLengths: originalLengths,
            defaultPageCapacity: pageCapacity
        )
        return result
    }

    private static func performGroup(
        in root: Layout,
        names: [String: String],
        pageCapacity: Int,
        folderPageCapacity: Int
    ) -> Layout? {
        guard let pages = parsedPages(root) else { return nil }
        var looseStrings: [String] = []
        for page in pages {
            for item in page {
                if let s = item as? String { looseStrings.append(s) }
            }
        }
        // Apps in existing folders that share an initial letter with loose apps
        // being grouped are dissolved first (ecca864: never split a target group
        // between old folders and new folders).
        let targetInitials = Set(looseStrings.map { initialGroupKey(for: $0, names: names) })

        var keptFolders: [Any] = []
        var releasedStrings: [String] = []
        var widgets: [WidgetAnchor] = []
        var originalLengths: [Int] = []

        for (pageIndex, page) in pages.enumerated() {
            originalLengths.append(page.count)
            for (itemIndex, item) in page.enumerated() {
                if item is String { continue }
                if isFolderDictionary(item), let folder = item as? [String: Any] {
                    let members = folderStrings(folder)
                    let overlaps = members.contains {
                        targetInitials.contains(initialGroupKey(for: $0, names: names))
                    }
                    if overlaps {
                        releasedStrings.append(contentsOf: members)
                    } else {
                        keptFolders.append(folder)
                    }
                } else {
                    widgets.append(WidgetAnchor(page: pageIndex, index: itemIndex, item: item))
                }
            }
        }

        let candidates = looseStrings + releasedStrings
        var groups: [String: [String]] = [:]
        for bundle in candidates {
            let key = initialGroupKey(for: bundle, names: names)
            groups[key, default: []].append(bundle)
        }
        let orderedKeys = groups.keys.sorted { a, b in
            let ka = a == "#" ? "{" : a
            let kb = b == "#" ? "{" : b
            return ka < kb
        }

        var movable: [Any] = []
        for key in orderedKeys {
            let sortedMembers = sortStrings(groups[key] ?? [], ascending: true, names: names)
            if sortedMembers.count >= 2 {
                movable.append(makeFolder(
                    displayName: key,
                    strings: sortedMembers,
                    pageCapacity: folderPageCapacity
                ))
            } else {
                movable.append(contentsOf: sortedMembers)
            }
        }
        movable.append(contentsOf: keptFolders)

        var result = root
        result["iconLists"] = paginatePreservingWidgets(
            movable: movable,
            widgets: widgets,
            originalPageLengths: originalLengths,
            defaultPageCapacity: pageCapacity
        )
        return result
    }

    private static func performUngroup(in root: Layout, pageCapacity: Int) -> Layout? {
        guard let pages = parsedPages(root) else { return nil }
        var movable: [Any] = []
        var dissolvedAll: [String] = []
        var widgets: [WidgetAnchor] = []
        var originalLengths: [Int] = []

        for (pageIndex, page) in pages.enumerated() {
            originalLengths.append(page.count)
            for (itemIndex, item) in page.enumerated() {
                if let s = item as? String {
                    movable.append(s)
                } else if isFolderDictionary(item), let folder = item as? [String: Any] {
                    dissolvedAll.append(contentsOf: folderStrings(folder))
                } else {
                    widgets.append(WidgetAnchor(page: pageIndex, index: itemIndex, item: item))
                }
            }
        }
        // Folder members expand onto the end of the Home Screen pages.
        movable.append(contentsOf: dissolvedAll)

        var result = root
        result["iconLists"] = paginatePreservingWidgets(
            movable: movable,
            widgets: widgets,
            originalPageLengths: originalLengths,
            defaultPageCapacity: pageCapacity
        )
        return result
    }

    // MARK: - Pagination with fixed widget positions

    /// Reflows movable items (strings and folder dicts) through pages while
    /// keeping widget dictionaries anchored to their original page and slot
    /// offset (clamped to the new page length). Original pages are capped by
    /// their original item count and `defaultPageCapacity`; overflow pages use
    /// `defaultPageCapacity`. Empty pages are omitted so last page is non-empty.
    static func paginatePreservingWidgets(
        movable: [Any],
        widgets: [WidgetAnchor],
        originalPageLengths: [Int],
        defaultPageCapacity: Int
    ) -> [[Any]] {
        let capDefault = max(1, defaultPageCapacity)
        let minPages = max(1, originalPageLengths.count, (widgets.map(\.page).max() ?? -1) + 1)

        var widgetsByPage: [Int: [WidgetAnchor]] = [:]
        for anchor in widgets {
            widgetsByPage[anchor.page, default: []].append(anchor)
        }

        var capacities: [Int] = []
        for p in 0..<minPages {
            let originalCount = p < originalPageLengths.count ? originalPageLengths[p] : capDefault
            capacities.append(max(1, min(capDefault, max(1, originalCount))))
        }

        var cursor = 0
        var pages: [[Any]] = []
        var pageIndex = 0
        while pageIndex < capacities.count || cursor < movable.count {
            if pageIndex >= capacities.count {
                capacities.append(capDefault)
            }
            let pageWidgets = (widgetsByPage[pageIndex] ?? []).sorted { $0.index < $1.index }
            let cap = max(capacities[pageIndex], pageWidgets.count)
            let available = max(0, cap - pageWidgets.count)
            var nonWidget: [Any] = []
            let end = min(movable.count, cursor + available)
            if cursor < end {
                nonWidget.append(contentsOf: movable[cursor..<end])
                cursor = end
            }
            var merged = nonWidget
            for widget in pageWidgets {
                let insertIndex = min(max(0, widget.index), merged.count)
                merged.insert(widget.item, at: insertIndex)
            }
            if !merged.isEmpty {
                pages.append(merged)
            }
            pageIndex += 1
            // Guard against pathological zero-cap loops.
            if pageIndex > minPages + movable.count + 64 { break }
        }
        return pages.isEmpty ? [[]] : pages
    }

    // MARK: - Name ordering and initials

    static func displayName(for bundleID: String, names: [String: String]) -> String {
        if let name = names[bundleID], !name.isEmpty { return name }
        if let last = bundleID.split(separator: ".").last, !last.isEmpty { return String(last) }
        return bundleID
    }

    static func sortStrings(_ strings: [String], ascending: Bool, names: [String: String]) -> [String] {
        let posix = Locale(identifier: "en_US_POSIX")
        return strings.sorted { a, b in
            let na = displayName(for: a, names: names)
            let nb = displayName(for: b, names: names)
            let fa = na.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
            let fb = nb.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
            if fa != fb { return ascending ? fa < fb : fa > fb }
            return a < b
        }
    }

    static func initialGroupKey(for bundleID: String, names: [String: String]) -> String {
        let name = displayName(for: bundleID, names: names)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scalar = name.unicodeScalars.first,
              scalar.isASCII,
              (65...90).contains(scalar.value) || (97...122).contains(scalar.value) else {
            return "#"
        }
        return String(scalar).uppercased()
    }

    // MARK: - Uninstalled-app filtering for snapshot restore

    /// Removes only String slots that are valid bundle IDs and absent from
    /// `installedBundleIDs`. WebClip strings/dicts and widget dictionaries are
    /// kept untouched. Empty folder pages, empty folders, and empty top-level
    /// pages left behind are compacted so valid layouts stay non-empty.
    static func removingUninstalledApps(
        from layout: Layout,
        installedBundleIDs: Set<String>
    ) -> (layout: Layout, removedCount: Int) {
        var removed = 0
        func keepString(_ s: String) -> Bool {
            if FXLayoutCore.validBundleID(s) && !installedBundleIDs.contains(s) {
                removed += 1
                return false
            }
            return true
        }
        func filterItems(_ items: [Any]) -> [Any] {
            var out: [Any] = []
            for item in items {
                if let s = item as? String {
                    if keepString(s) { out.append(s) }
                } else if let dict = item as? [String: Any], isFolderDictionary(dict) {
                    let innerPages = (dict["iconLists"] as? [Any]) ?? []
                    var newInner: [Any] = []
                    for innerValue in innerPages {
                        guard let inner = innerValue as? [Any] else { continue }
                        let filtered = inner.filter { element in
                            guard let s = element as? String else { return true }
                            return keepString(s)
                        }
                        if !filtered.isEmpty { newInner.append(filtered) }
                    }
                    if !newInner.isEmpty {
                        var updated = dict
                        updated["iconLists"] = newInner
                        out.append(updated)
                    }
                    // If all apps inside a folder were uninstalled, drop the
                    // now-empty folder dictionary cleanly.
                } else {
                    out.append(item)
                }
            }
            return out
        }

        var result = layout
        if let rawPages = layout["iconLists"] as? [Any] {
            var nextPages: [Any] = []
            for rawPage in rawPages {
                let filtered = filterItems(rawPage as? [Any] ?? [])
                if !filtered.isEmpty { nextPages.append(filtered) }
            }
            result["iconLists"] = nextPages
        }
        if let bar = layout["buttonBar"] as? [Any] {
            result["buttonBar"] = filterItems(bar)
        }
        return (result, removed)
    }

    // MARK: - Snapshot naming and file helpers

    /// Strips slashes, backslashes, newlines and control characters, trims
    /// whitespace, and requires 1...40 characters (also rejects "." / "..").
    static func sanitizedSnapshotName(_ raw: String) -> String? {
        let scalars = raw.unicodeScalars.filter { scalar in
            scalar.value != 47 && scalar.value != 92 &&
                !CharacterSet.controlCharacters.contains(scalar) &&
                !CharacterSet.newlines.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              cleaned.count <= maxSnapshotNameLength,
              cleaned != ".",
              cleaned != ".." else {
            return nil
        }
        return cleaned
    }

    /// Returns a non-colliding display name: `Name`, `Name (2)`, `Name (3)`...
    /// Case-insensitive comparison; suffix always fits inside 40 characters.
    static func uniqueSnapshotName(_ base: String, existingNames: [String]) -> String {
        let cleaned = sanitizedSnapshotName(base) ?? "Snapshot"
        let existing = Set(existingNames.map { $0.lowercased() })
        if !existing.contains(cleaned.lowercased()) { return cleaned }
        for suffixNumber in 2...9999 {
            let suffix = " (\(suffixNumber))"
            let allowedBase = max(1, maxSnapshotNameLength - suffix.count)
            let candidate = String(cleaned.prefix(allowedBase)) + suffix
            if !existing.contains(candidate.lowercased()) { return candidate }
        }
        return String(cleaned.prefix(20)) + "-" + UUID().uuidString.prefix(8)
    }

    static func snapshotFileName(for id: UUID) -> String {
        id.uuidString + ".plist"
    }

    static func isSafeSnapshotFileName(_ fileName: String) -> Bool {
        !fileName.isEmpty &&
            fileName != "." &&
            fileName != ".." &&
            (fileName as NSString).lastPathComponent == fileName &&
            !fileName.contains("/") &&
            !fileName.contains("\\") &&
            fileName.hasSuffix(".plist")
    }

    static func appCountOnMainScreen(in layout: Layout) -> Int {
        var mainOnly = layout
        mainOnly.removeValue(forKey: "buttonBar")
        return FXLayoutCore.appBundleMultiset(in: mainOnly).values.reduce(0, +)
    }

    // MARK: - Private helpers

    private static func stringMultiset(_ strings: [String]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for s in strings { counts[s, default: 0] += 1 }
        return counts
    }

    private static func serializedValue(_ value: Any?) -> Data? {
        guard let value else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }
}
