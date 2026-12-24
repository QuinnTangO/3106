// Pure search filtering and ranking for the feature hub search box.
// Foundation-only so it runs inside the macOS policy test harness.

import Foundation

struct HubSearchItem: Equatable, Identifiable {
    let id: String
    let titleKey: String
    let detailKey: String
    let icon: String
    let keywords: String
}

enum HubSearchCore {
    static func fold(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: nil
        ).lowercased()
    }

    /// Returns ranked matches for non-empty query; empty query returns `[]`
    /// (callers display their normal grouped sections when query is empty).
    /// Multi-token queries require every whitespace-separated token to match
    /// title, detail or keywords (AND semantics). Stable tie-break by input order.
    static func search(
        _ items: [HubSearchItem],
        query: String,
        textForKey: (String) -> String
    ) -> [HubSearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let foldedQuery = fold(trimmed)
        let tokens = foldedQuery
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)
        guard !tokens.isEmpty else { return [] }

        var scored: [(index: Int, score: Int, item: HubSearchItem)] = []
        for (index, item) in items.enumerated() {
            let title = fold(textForKey(item.titleKey))
            let detail = fold(textForKey(item.detailKey))
            let kw = fold(item.keywords)
            let haystack = title + " " + detail + " " + kw

            var matchesAll = true
            for token in tokens where !haystack.contains(token) {
                matchesAll = false
                break
            }
            if !matchesAll { continue }

            var score = 0
            if title == foldedQuery {
                score += 300
            } else if title.hasPrefix(foldedQuery) {
                score += 160
            } else if title.contains(foldedQuery) {
                score += 100
            }
            for token in tokens {
                if title.contains(token) {
                    score += 25
                } else if detail.contains(token) {
                    score += 10
                } else {
                    score += 4
                }
            }
            scored.append((index: index, score: score, item: item))
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
            .map { $0.item }
    }
}
