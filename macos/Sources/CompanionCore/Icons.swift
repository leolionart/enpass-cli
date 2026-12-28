import Foundation

/// Finds an entry's picture: first among the images Enpass keeps on this Mac.
public enum IconLocator {
    public struct Reference: Decodable {
        public struct Image: Decodable { public var file: String? }
        public var fav: String?
        public var image: Image?
        public var uuid: String?
        /// Where the picture comes from, one of `Kind`.
        public var type: Int?

        enum CodingKeys: String, CodingKey { case fav, image, uuid, type }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            fav = try values.decodeIfPresent(String.self, forKey: .fav)
            image = try values.decodeIfPresent(Image.self, forKey: .image)
            uuid = try values.decodeIfPresent(String.self, forKey: .uuid)
            type = try? values.decodeIfPresent(Int.self, forKey: .type)
        }
    }

    /// The numbers Enpass uses, as found in vaults it wrote: they are not documented.
    enum Kind { static let automatic = 1, own = 2, website = 3, builtIn = 4 }

    private static func changed(_ json: String, _ change: (inout [String: Any]) -> Void) -> String {
        var icon = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        for (key, value) in ["fav": "", "image": ["file": "misc/login"], "uuid": ""] as [String: Any] where icon[key] == nil { icon[key] = value }
        change(&icon)
        guard let data = try? JSONSerialization.data(withJSONObject: icon, options: [.sortedKeys, .withoutEscapingSlashes]) else { return json }
        return String(decoding: data, as: UTF8.self)
    }

    /// The website's icon when there is one, else that of the entry's kind.
    public static func automatic(_ json: String, kind: ItemKind) -> String {
        changed(json) { $0["type"] = Kind.automatic; $0["uuid"] = ""; $0["image"] = ["file": kind.iconFile] }
    }

    public static func website(_ json: String, host: String) -> String {
        changed(json) { $0["type"] = Kind.website; $0["uuid"] = ""; $0["fav"] = host }
    }

    /// One of the pictures Enpass comes with, such as `misc/bank`.
    public static func builtIn(_ json: String, file: String) -> String {
        changed(json) { $0["type"] = Kind.builtIn; $0["uuid"] = ""; $0["fav"] = ""; $0["image"] = ["file": file] }
    }

    /// A picture that is in the vault already.
    public static func own(_ json: String, uuid: String) -> String {
        changed(json) { $0["type"] = Kind.own; $0["uuid"] = uuid }
    }

    /// The built-in pictures in a list of paths below `icons/item`, each once.
    public static func builtInFiles(_ paths: [String]) -> [String] {
        Set(paths.filter { $0.hasSuffix(".png") && $0.contains("/") }.map {
            String($0.dropLast(4)).replacingOccurrences(of: "@2x", with: "").replacingOccurrences(of: "@3x", with: "")
        }).sorted { ($0.hasPrefix("web/") ? 1 : 0, $0) < ($1.hasPrefix("web/") ? 1 : 0, $1) }
    }

    public static func reference(_ json: String) -> Reference? {
        try? JSONDecoder().decode(Reference.self, from: Data(json.utf8))
    }

    /// A picture attached to this entry, not one that comes with its kind or its website.
    public static func hasOwnPicture(_ item: VaultItem) -> Bool { reference(item.icon)?.uuid?.isEmpty == false }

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
        let icon = reference(item.icon)
        let fav = icon?.fav ?? ""
        // the site chosen for the picture goes before the addresses
        let addresses = icon?.type == Kind.website ? [fav] + item.urls : item.urls + [fav]
        let title = item.title.contains(".") && !item.title.contains(" ") && !item.title.contains("@") ? item.title : ""
        var seen = Set<String>()
        return (addresses + [title])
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

        let icon = reference(item.icon)
        let file = icon?.image?.file ?? ""
        if icon?.type == Kind.builtIn { packed(file) }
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
