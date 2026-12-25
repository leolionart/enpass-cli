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

    /// 2: same host, 1: same site or app name, 0: unrelated.
    static func contextScore(_ item: VaultItem, _ context: FrontContext) -> Int {
        if let page = context.pageURL, let pageHost = host(of: page) {
            // on a web page only the address counts, never the browser's name
            let hosts = item.urls.compactMap(host(of:))
            if hosts.contains(pageHost) { return 2 }
            let domain = registrableDomain(pageHost)
            return hosts.contains { registrableDomain($0) == domain } ? 1 : 0
        }
        let app = fold(context.appName)
        return app.count >= 3 && fold(item.title).contains(app) ? 1 : 0
    }

    public static func rank(_ items: [VaultItem], query: String, context: FrontContext, limit: Int = 8) -> [RankedItem] {
        let tokens = fold(query).split(separator: " ").map(String.init)
        let scored: [(item: VaultItem, direct: Bool, context: Int, title: Int)] = items.compactMap { item in
            let title = fold(item.title)
            let shown = ([title, fold(item.login)] + item.urls.map(fold)).joined(separator: " ")
            let haystack = shown + " " + fold(item.keywords)
            guard tokens.allSatisfy(haystack.contains) else { return nil }
            let titleScore = tokens.first.map { title.hasPrefix($0) ? 2 : (title.contains($0) ? 1 : 0) } ?? 0
            return (item, tokens.allSatisfy(shown.contains), contextScore(item, context), titleScore)
        }
        return scored.sorted { a, b in
            // what was typed shows in the row or its address: ahead of hits hidden in a note
            if a.direct != b.direct { return a.direct }
            if a.context != b.context { return a.context > b.context }
            if a.title != b.title { return a.title > b.title }
            if a.item.favorite != b.item.favorite { return a.item.favorite }
            if a.item.usageCount != b.item.usageCount { return a.item.usageCount > b.item.usageCount }
            if a.item.lastUsed != b.item.lastUsed { return a.item.lastUsed > b.item.lastUsed }
            return fold(a.item.title) < fold(b.item.title)
        }
        .prefix(limit)
        .map { RankedItem(item: $0.item, matchesContext: $0.context > 0) }
    }
}
