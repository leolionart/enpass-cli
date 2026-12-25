import Foundation

/// Finds an entry's picture: first among the images Enpass keeps on this Mac.
public enum IconLocator {
    public struct Reference: Decodable {
        public struct Image: Decodable { public var file: String? }
        public var fav: String?
        public var image: Image?
        public var uuid: String?
    }

    public static func reference(_ json: String) -> Reference? {
        try? JSONDecoder().decode(Reference.self, from: Data(json.utf8))
    }

    public static func supportDirectory(home: String) -> String {
        home + "/Library/Containers/in.sinew.Enpass-Desktop/Data/Library/Application Support/Enpass"
    }

    /// Favicons Enpass saved (named after their host), looked up by exact name or by site.
    public struct Favorites {
        private let names: Set<String>
        private let bySite: [String: String]

        public init(_ names: [String]) {
            self.names = Set(names)
            // the shortest name of a site is the closest to the site itself
            let ordered = names.sorted { ($0.count, $0) < ($1.count, $1) }
            bySite = Dictionary(ordered.map { (Matching.registrableDomain($0.lowercased()), $0) }, uniquingKeysWith: { first, _ in first })
        }

        func find(_ host: String) -> [String] {
            var found = [host, "www." + host].filter(names.contains)
            if let same = bySite[Matching.registrableDomain(host)], !found.contains(same) { found.append(same) }
            return found
        }
    }

    /// The hosts an entry is about, from its addresses, its favicon hint or a title that is a domain.
    public static func hosts(for item: VaultItem) -> [String] {
        let fav = reference(item.icon)?.fav ?? ""
        let title = item.title.contains(".") && !item.title.contains(" ") && !item.title.contains("@") ? item.title : ""
        var seen = Set<String>()
        return (item.urls + [fav, title])
            .compactMap(Matching.host(of:))
            .filter { $0.contains(".") && !$0.hasPrefix(".") && !$0.contains("..") && seen.insert($0).inserted }
    }

    /// Paths to try, best first. Values from the vault can never leave `support`.
    public static func candidates(for item: VaultItem, support: String, favorites: Favorites) -> [String] {
        var paths: [String] = []
        func packed(_ file: String) {
            guard !file.isEmpty, !file.contains(".."), !file.hasPrefix("/") else { return }
            paths += ["\(support)/icons/item/\(file)@2x.png", "\(support)/icons/item/\(file).png"]
        }

        let file = reference(item.icon)?.image?.file ?? ""
        let generic = ["misc/login", "misc/password_1", "misc/password_2"].contains(file)
        let hosts = hosts(for: item)
        for host in hosts { paths += favorites.find(host).map { "\(support)/fav/\($0)" } }
        if !generic { packed(file) }
        for host in hosts {
            packed("web/" + host)
            packed("web/" + Matching.registrableDomain(host))
        }
        return paths
    }
}

/// Icons asked from the website itself, when this Mac has none. No third party is involved.
public enum WebIcons {
    /// Internal and numeric addresses are never contacted.
    public static func isPublic(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let top = labels.last, !labels.contains(""), top.contains(where: \.isLetter) else { return false }
        return !["local", "lan", "internal", "home", "localhost", "localdomain", "test", "arpa", "invalid"].contains(String(top))
            && !host.contains(":")
    }

    /// The icons a page declares, the large touch icons first.
    public static func links(in html: String, base: URL) -> [URL] {
        func attribute(_ name: String, _ tag: String) -> String? {
            let pattern = "\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = expression.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
            return (1...3).compactMap { Range(match.range(at: $0), in: tag).map { String(tag[$0]) } }.first
        }

        guard let tags = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: .caseInsensitive) else { return [] }
        var found: [(url: URL, score: Int)] = []
        for match in tags.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            guard let rel = attribute("rel", tag)?.lowercased(), rel.contains("icon"), !rel.contains("mask-icon"),
                  let href = attribute("href", tag)?.replacingOccurrences(of: "&amp;", with: "&"),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL, url.scheme == "https" else { continue }
            let size = attribute("sizes", tag).flatMap { Int($0.lowercased().split(separator: "x").first ?? "") } ?? 0
            found.append((url, (rel.contains("apple-touch") ? 1000 : 0) + min(size, 512)))
        }
        return found.sorted { $0.score > $1.score }.map(\.url)
    }

    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral // no cookies, nothing kept
        settings.timeoutIntervalForRequest = 8
        settings.timeoutIntervalForResource = 15
        return URLSession(configuration: settings)
    }()

    private static func get(_ url: URL) async -> (data: Data, url: URL)? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count > 0, data.count < 2_000_000 else { return nil }
        return (data, response.url ?? url)
    }

    /// The first declared or conventional icon that `accept` recognises as an image.
    public static func fetch(host: String, accept: (Data) -> Bool) async -> Data? {
        var hosts = [host]
        let site = Matching.registrableDomain(host)
        if site != host { hosts.append(site) }
        for name in hosts where isPublic(name) {
            guard let root = URL(string: "https://\(name)/") else { continue }
            var candidates: [URL] = []
            if let page = await get(root) {
                candidates = links(in: String(decoding: page.data.prefix(600_000), as: UTF8.self), base: page.url)
            }
            candidates = Array(candidates.prefix(4)) + ["apple-touch-icon.png", "favicon.ico"].map { root.appendingPathComponent($0) }
            for url in candidates {
                if let icon = await get(url), accept(icon.data) { return icon.data }
            }
        }
        return nil
    }
}
