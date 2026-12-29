import Foundation

/// What the user was looking at when they opened the search panel.
public struct FrontContext: Equatable {
    public var appName: String
    public var pageURL: String?

    public init(appName: String = "", pageURL: String? = nil) {
        self.appName = appName
        self.pageURL = pageURL
    }
}

public struct RankedItem: Equatable, Identifiable {
    public let item: VaultItem
    public let matchesContext: Bool
    public var id: String { item.uuid }
}

public enum Matching {
    public static func host(of address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let host = URLComponents(string: full)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Good enough for ranking: keeps three labels for suffixes like `com.vn` or `co.uk`.
    public static func registrableDomain(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        // IP addresses and single-label hosts only ever match themselves
        if labels.count <= 2 || labels.allSatisfy({ Int($0) != nil }) { return host }
        let secondLevel: Set<String> = ["com", "net", "org", "gov", "edu", "co", "ac"]
        let keep = labels.last!.count == 2 && secondLevel.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
            .replacingOccurrences(of: "đ", with: "d")
    }

    public static func rank(_ items: [VaultItem], query: String, context: FrontContext, limit: Int = 8) -> [RankedItem] {
        SearchIndex(items).rank(query: query, context: context, limit: limit)
    }
}

/// Entries with their searchable text already folded: folding is what makes a search slow,
/// and it only depends on the entry, not on what is typed.
public struct SearchIndex {
    private struct Entry {
        var item: VaultItem
        let title: String
        /// What the row or its address shows.
        let shown: String
        let haystack: String
        let hosts: [String]

        init(_ item: VaultItem) {
            self.item = item
            title = Matching.fold(item.title)
            shown = ([title, Matching.fold(item.login)] + item.urls.map(Matching.fold)).joined(separator: " ")
            haystack = shown + " " + Matching.fold(item.keywords)
            hosts = item.urls.compactMap(Matching.host(of:))
        }

        func hasSameText(as other: VaultItem) -> Bool {
            item.title == other.title && item.login == other.login && item.urls == other.urls && item.keywords == other.keywords
        }
    }

    private var entries: [Entry] = []

    /// Text that did not change since `previous` is not folded again.
    public init(_ items: [VaultItem], reusing previous: SearchIndex? = nil) {
        let known = Dictionary((previous?.entries ?? []).map { ($0.item.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        entries = items.map { item in
            guard var entry = known[item.uuid], entry.hasSameText(as: item) else { return Entry(item) }
            entry.item = item
            return entry
        }
    }

    public func rank(query: String, context: FrontContext, limit: Int, where included: (VaultItem) -> Bool = { _ in true }) -> [RankedItem] {
        let tokens = Matching.fold(query).split(separator: " ").map(String.init)
        let score = Self.contextScore(context)
        let scored: [(entry: Entry, direct: Bool, context: Int, title: Int)] = entries.compactMap { entry in
            guard included(entry.item), tokens.allSatisfy(entry.haystack.contains) else { return nil }
            let titleScore = tokens.first.map { entry.title.hasPrefix($0) ? 2 : (entry.title.contains($0) ? 1 : 0) } ?? 0
            return (entry, tokens.allSatisfy(entry.shown.contains), score(entry), titleScore)
        }
        return scored.sorted { a, b in
            // what was typed shows in the row or its address: ahead of hits hidden in a note
            if a.direct != b.direct { return a.direct }
            if a.context != b.context { return a.context > b.context }
            if a.title != b.title { return a.title > b.title }
            let (x, y) = (a.entry.item, b.entry.item)
            if x.favorite != y.favorite { return x.favorite }
            if x.usageCount != y.usageCount { return x.usageCount > y.usageCount }
            if x.lastUsed != y.lastUsed { return x.lastUsed > y.lastUsed }
            return a.entry.title < b.entry.title
        }
        .prefix(limit)
        .map { RankedItem(item: $0.entry.item, matchesContext: $0.context > 0) }
    }

    /// The matches in the order the user chose. Hits hidden in a note still come after those the row shows.
    public func find(query: String, sort: ItemSort, reversed: Bool, where included: (VaultItem) -> Bool) -> [VaultItem] {
        let tokens = Matching.fold(query).split(separator: " ").map(String.init)
        let found = entries.filter { entry in included(entry.item) && tokens.allSatisfy(entry.haystack.contains) }
        let shown = found.filter { entry in tokens.allSatisfy(entry.shown.contains) }
        let hidden = found.filter { entry in !tokens.allSatisfy(entry.shown.contains) }
        return [shown, hidden].flatMap { sort.sorted($0.map(\.item), reversed: reversed) }
    }

    /// 2: same host, 1: same site or app name, 0: unrelated.
    private static func contextScore(_ context: FrontContext) -> (Entry) -> Int {
        if let page = context.pageURL, let pageHost = Matching.host(of: page) {
            // on a web page only the address counts, never the browser's name
            let domain = Matching.registrableDomain(pageHost)
            return { entry in
                if entry.hosts.contains(pageHost) { return 2 }
                return entry.hosts.contains { Matching.registrableDomain($0) == domain } ? 1 : 0
            }
        }
        let app = Matching.fold(context.appName)
        guard app.count >= 3 else { return { _ in 0 } }
        return { $0.title.contains(app) ? 1 : 0 }
    }
}
