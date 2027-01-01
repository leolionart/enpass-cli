import Foundation

/// The browser extension.
public enum BrowserExtension {
    /// Loaded from the app's folder; follows from the key in its manifest.
    public static let id = "lcgmklkoidokgfpbfmhbkcdpffbhkjjk"
    /// Given by the Chrome Web Store.
    public static let storeId = "fopjonnicgpcfcadmknnkapkkakegfpp"
    public static let store = URL(string: "https://chromewebstore.google.com/detail/companion-for-enpass/\(storeId)")!
    static let origins = [id, storeId].map { "chrome-extension://\($0)/" }
    static let host = "com.github.leolionart.enpass_companion"
}

/// Which saved addresses may be used on which page. Stricter than ranking: it decides who gets a secret.
public enum SiteMatch: Equatable {
    /// The saved site itself or a part of it.
    case exact
    /// Another part of the same site, such as mail.example.com for accounts.example.com.
    case related

    /// Under these anyone can have a subdomain, so two of them are never the same site.
    private static let shared: Set<String> = [
        "github.io", "gitlab.io", "pages.dev", "workers.dev", "vercel.app", "netlify.app", "web.app", "firebaseapp.com", "appspot.com",
        "run.app", "herokuapp.com", "onrender.com", "fly.dev", "surge.sh", "glitch.me", "replit.app", "repl.co", "blogspot.com",
        "wordpress.com", "weebly.com", "wixsite.com", "webflow.io", "myshopify.com", "cloudfront.net", "amazonaws.com", "azurewebsites.net",
        "cloudapp.net", "windows.net", "azurestaticapps.net", "r2.dev", "ngrok.io", "ngrok.app", "ngrok-free.app", "trycloudflare.com",
        "ts.net", "duckdns.org", "ddns.net", "synology.me", "lovable.app", "framer.app", "notion.site", "streamlit.app", "hf.space",
    ]
    private static let vietnamese: Set<String> = ["name", "info", "health"]

    /// The site a host belongs to, nil when the host is itself a suffix or cannot have parts.
    static func site(of host: String) -> String? {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2, !host.contains(":"), !labels.allSatisfy({ Int($0) != nil }) else { return nil }
        // how deep the customers of these sit differs, so there a host only ever matches itself
        if (2...labels.count).contains(where: { shared.contains(labels.suffix($0).joined(separator: ".")) }) { return host }
        // co.uk, com.vn, go.th: a short second level under a country is taken for a suffix. When that is
        // wrong, related pages are not offered; nothing is ever offered to the wrong site.
        let second = labels[labels.count - 2]
        let isSuffix = labels[labels.count - 1].count == 2 && (second.count <= 3 || (labels.last == "vn" && vietnamese.contains(second)))
        let keep = isSuffix ? 3 : 2
        if labels.count < keep { return host } // abc.vn: a site of its own, without related ones
        return labels.suffix(keep).joined(separator: ".")
    }

    private static func isLocal(_ host: String) -> Bool { host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".localhost") }

    public static func of(page: String, saved: String) -> SiteMatch? {
        guard let page = URLComponents(string: page), let scheme = page.scheme?.lowercased(),
              let pageHost = Matching.host(of: page.string ?? ""), let savedHost = Matching.host(of: saved) else { return nil }
        if scheme != "https" {
            // anyone on the network can pose as a plain http page, unless it was saved as one
            guard scheme == "http", isLocal(pageHost) || (saved.lowercased().hasPrefix("http://") && pageHost == savedHost) else { return nil }
        }
        if pageHost == savedHost { return .exact }
        guard let site = site(of: savedHost), site == self.site(of: pageHost) else { return nil }
        return pageHost.hasSuffix("." + savedHost) ? .exact : .related
    }

    public static func best(page: String, item: VaultItem) -> (match: SiteMatch, host: String)? {
        var related: (SiteMatch, String)?
        for url in item.urls {
            guard let match = of(page: page, saved: url), let host = Matching.host(of: url) else { continue }
            if match == .exact { return (match, host) }
            related = related ?? (match, host)
        }
        return related
    }
}

/// The browser on the other end of the socket.
public struct BrowserPeer: Equatable {
    public let name: String
    /// What it is signed as, or its path, so another program using its name gets nothing.
    public let program: String
    /// Its extension came from the Chrome Web Store, which also updates it.
    public let fromStore: Bool

    public init(name: String, program: String, fromStore: Bool = false) {
        self.name = name
        self.program = program
        self.fromStore = fromStore
    }

    /// Only our own helper, started for our extension, speaks for a browser: the one that started it.
    static func of(pid: pid_t, helper: String) -> BrowserPeer? {
        func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        guard real(Processes.path(pid)) == real(helper),
              let origin = Processes.arguments(pid).args.dropFirst().first, BrowserExtension.origins.contains(origin),
              let parent = Processes.parent(pid), parent > 1 else { return nil }
        let path = Processes.path(parent)
        let app = path.components(separatedBy: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        let program = Processes.program(parent, ProcessFacts(path: path, args: [path]), directory: "/")
        return program.isEmpty ? nil : BrowserPeer(name: app ?? (path as NSString).lastPathComponent, program: program,
                                                    fromStore: origin == "chrome-extension://\(BrowserExtension.storeId)/")
    }
}

public struct BrowserRequest: Codable, Equatable {
    public var action: String
    public var url: String?
    public var uuid: String?
    public var fields: [String]?
    /// Asked by the page rather than by the user, so it never brings up a dialog.
    public var passive: Bool?
    /// The extension's own version, sent with `hello`.
    public var version: String?
    /// What was typed on the page, for `check`; `save` sends the offer back with the title and account the user settled on.
    public var login: String?
    public var password: String?
    public var offer: String?
    public var title: String?
    /// What to look for in the whole vault, for `search`.
    public var query: String?
    /// With `fill`: the user chose an entry of another site and agreed to add this one to it.
    public var link: Bool?
    /// With `pair`: the code the app showed, typed in the browser. Without it a new code is asked for.
    public var pin: String?
    /// With the `passkey_` actions.
    public var passkey: PasskeyOptions?
    /// With `passkey_embedded_`: the site in the address bar, which shows the one that asks in a frame.
    public var top: String?

    public init(action: String, url: String? = nil, uuid: String? = nil, fields: [String]? = nil, passive: Bool? = nil, version: String? = nil) {
        self.passive = passive
        self.version = version
        self.action = action
        self.url = url
        self.uuid = uuid
        self.fields = fields
    }
}

public struct BrowserReply: Codable, Equatable {
    public struct Entry: Codable, Equatable {
        public var uuid: String
        public var title: String
        public var login: String
        public var host: String
        public var exact: Bool
        /// Found by searching and not saved for this page.
        public var other: Bool?
        public var password: Bool
        /// Has a one-time code.
        public var code: Bool
    }

    public var ok: Bool
    public var code: String?
    public var error: String?
    public var items: [Entry]?
    public var login: String?
    public var password: String?
    public var totp: String?
    /// Of the extension the app has ready, in reply to `hello`.
    public var version: String?
    /// The typed password differs from the vault: the app keeps it under this id until the user decides.
    public var offer: String?
    /// "new", "update", in which case `items` starts with the entry to update, or "locked": not compared yet.
    /// In reply to `pair`, "code": the app now shows the code to type.
    public var state: String?
    public var title: String?
    public var passkey: PasskeyAnswer?
    /// In reply to `passkey_list`.
    public var passkeys: [PasskeyEntry]?

    public struct PasskeyEntry: Codable, Equatable {
        public var uuid: String
        public var title: String
        public var user: String
        public var host: String
        public var created: Int64
    }

    init(ok: Bool, code: String? = nil, error: String? = nil) {
        self.ok = ok
        self.code = code
        self.error = error
    }

    static func refuse(_ code: String, _ error: String) -> BrowserReply { BrowserReply(ok: false, code: code, error: error) }
}

/// Decides what a browser gets: entries saved for the page being looked at, and nothing else.
public final class BrowserService {
    private let unlocked: () -> Bool
    let items: () throws -> [VaultItem]
    private let secret: (_ uuid: String, _ field: String) throws -> String
    private let approve: (BrowserPeer) -> Bool
    private let grants: GrantStore
    /// The extension is loaded and reaches the app. Returns the version it should have.
    public var onHello: (_ peer: BrowserPeer, _ version: String) -> String? = { _, _ in nil }
    /// The user asked to see the app.
    public var onOpen: () -> Void = {}
    /// The user asked to open the vault, to save what is held.
    public var onUnlock: () -> Void = {}
    public var onCopy: (_ item: VaultItem, _ field: String, _ peer: BrowserPeer) -> Void = { _, _, _ in }
    public var onFill: (_ item: VaultItem, _ fields: [String], _ peer: BrowserPeer) -> Void = { _, _, _ in }

    /// For saving: reads and writes entries, and asks once before the first write ever.
    public var detail: (_ uuid: String) throws -> ItemDetail = { _ in throw HelperError("không đọc được mục") }
    public var write: (ItemEdit) throws -> String = { _ in throw HelperError("không ghi được vào vault") }
    public var confirmWrite: () -> Bool = { false }
    public var makePassword: () -> String = { "" }

    /// Passkeys. Every use is asked for, and `verifyUser` checks by touch that the person at the Mac is its owner.
    public var passkeys: (_ site: String) throws -> [PasskeyMatch] = { _ in [] }
    public var createPasskey: (PasskeyRequest) throws -> PasskeyResult = { _ in throw HelperError("không ghi được vào vault") }
    public var signPasskey: (PasskeyRequest) throws -> PasskeyResult = { _ in throw HelperError("không đọc được passkey") }
    public var askPasskey: (PasskeyQuestion, BrowserPeer) -> PasskeyChoice = { _, _ in .cancel }
    public var verifyUser: (_ site: String) -> Bool = { _ in false }
    /// Whether there is Touch ID. Without it the open vault and the answer in the app have to do.
    public var canVerifyEasily: () -> Bool = { false }
    public var onPasskey: (_ uuid: String, _ site: String, _ isNew: Bool, _ peer: BrowserPeer) -> Void = { _, _, _, _ in }
    public var onPasskeyProblem: (String) -> Void = { _ in }
    let askingPasskey = NSLock()
    public var removePasskeys: (_ uuids: [String]) throws -> Void = { _ in throw HelperError("không ghi được vào vault") }
    public var renamePasskey: (_ uuid: String, _ user: String) throws -> Void = { _, _ in throw HelperError("không ghi được vào vault") }
    /// A website had a passkey removed or renamed, and the user agreed.
    public var onPasskeyChange: (_ item: String, _ site: String, _ removed: Bool, _ peer: BrowserPeer) -> Void = { _, _, _, _ in }
    /// What the user did not want changed, so that a website cannot keep asking. Used while holding `askingPasskey`.
    var refusedSignals: Set<String> = []

    /// A page was added to an entry.
    public var onLink: (_ item: VaultItem, _ host: String, _ peer: BrowserPeer) -> Void = { _, _, _ in }
    private var index = SearchIndex([])
    public var onSave: (_ uuid: String, _ title: String, _ isNew: Bool, _ peer: BrowserPeer) -> Void = { _, _, _, _ in }

    private struct Offer {
        let url: String
        var login: String
        let password: String
        let program: String
        let made: Date
    }

    /// Kept while the vault is locked too: it can be the only copy of a password just set on a website.
    private var offers: [String: Offer] = [:]
    private let guardOffers = NSLock()
    private let offerLifetime: TimeInterval

    private struct Pairing {
        let program: String
        let code: String
        let made: Date
        var tries = 0
    }

    /// One browser at a time. Cancelled from the main thread, used on the socket's.
    private var pairing: Pairing?
    private let guardPairing = NSLock()
    public static let pairingLifetime: TimeInterval = 120
    static let pairingTries = 5
    /// Shows the code the user has to type in this browser, or takes it away when nil.
    public var onPairing: (_ peer: BrowserPeer, _ code: String?) -> Void = { _, _ in }
    public var onPaired: (_ peer: BrowserPeer) -> Void = { _ in }

    /// The user does not want to connect: the code shown is no longer good.
    public func cancelPairing() {
        guardPairing.lock()
        pairing = nil
        guardPairing.unlock()
    }

    /// Typing the code proves that the person at the browser also sees the app, and is their permission for this browser.
    private func pair(_ pin: String?, with peer: BrowserPeer, now: Date) -> BrowserReply {
        if isAllowed(peer) { return BrowserReply(ok: true) }
        guardPairing.lock()
        defer { guardPairing.unlock() }
        guard let pin else {
            let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
            pairing = Pairing(program: peer.program, code: code, made: now)
            onPairing(peer, code)
            var reply = BrowserReply(ok: true)
            reply.state = "code"
            return reply
        }
        guard var current = pairing, current.program == peer.program, now.timeIntervalSince(current.made) < Self.pairingLifetime else {
            return .refuse("expired_code", "Mã đã hết hạn hoặc đã bị hủy.")
        }
        guard current.code == pin else {
            current.tries += 1
            let left = Self.pairingTries - current.tries
            pairing = left > 0 ? current : nil
            if left > 0 { return .refuse("wrong_code", "Mã không đúng, còn \(left) lần thử.") }
            onPairing(peer, nil)
            return .refuse("expired_code", "Sai quá nhiều lần, mã đã bị hủy.")
        }
        pairing = nil
        onPairing(peer, nil)
        allow(peer)
        onPaired(peer)
        return BrowserReply(ok: true)
    }

    private func hold(_ offer: Offer?, as id: String) {
        guardOffers.lock()
        offers[id] = offer
        guardOffers.unlock()
        guard offer != nil else { return }
        // by the clock, not at the next request, which may never come
        DispatchQueue.global().asyncAfter(deadline: .now() + offerLifetime) { [weak self] in
            guard let self else { return }
            self.guardOffers.lock()
            if let kept = self.offers[id], Date().timeIntervalSince(kept.made) >= self.offerLifetime { self.offers[id] = nil }
            self.guardOffers.unlock()
        }
    }

    private func held(_ id: String?, by peer: BrowserPeer) -> Offer? {
        guardOffers.lock()
        defer { guardOffers.unlock() }
        // after sleep the clock above may be late
        guard let id, let offer = offers[id], offer.program == peer.program, Date().timeIntervalSince(offer.made) < offerLifetime else { return nil }
        return offer
    }

    public init(unlocked: @escaping () -> Bool, items: @escaping () throws -> [VaultItem],
                secret: @escaping (_ uuid: String, _ field: String) throws -> String,
                approve: @escaping (BrowserPeer) -> Bool, grants: GrantStore, offerLifetime: TimeInterval = 600) {
        self.offerLifetime = offerLifetime
        self.unlocked = unlocked
        self.items = items
        self.secret = secret
        self.approve = approve
        self.grants = grants
    }

    private static let entry = "browser-fill"

    private func isAllowed(_ peer: BrowserPeer) -> Bool {
        grants.allows(agent: "Trình duyệt \(peer.name)", program: peer.program, entry: Self.entry)
    }

    private func allowed(_ peer: BrowserPeer) -> Bool {
        if isAllowed(peer) { return true }
        // extensions from before the code was introduced
        guard approve(peer) else { return false }
        allow(peer)
        return true
    }

    private func allow(_ peer: BrowserPeer) {
        grants.add(Grant(agent: "Trình duyệt \(peer.name)", program: peer.program, entry: Self.entry, title: "Điền vào trang web khớp địa chỉ đã lưu"))
    }

    public func handle(_ request: BrowserRequest, from peer: BrowserPeer, now: Date = Date()) -> BrowserReply {
        if request.action == "open" {
            onOpen()
            return BrowserReply(ok: true)
        }
        if request.action == "hello" {
            var reply = BrowserReply(ok: true)
            reply.version = onHello(peer, request.version ?? "")
            return reply
        }
        if request.action == "unlock" {
            if !unlocked() { onUnlock() }
            return BrowserReply(ok: true)
        }
        if request.action == "forget" {
            if let id = request.offer, held(id, by: peer) != nil { hold(nil, as: id) }
            return BrowserReply(ok: true)
        }
        if request.action == "generate" {
            var reply = BrowserReply(ok: true)
            reply.password = makePassword()
            return reply
        }
        guard unlocked() else {
            index = SearchIndex([])
            if request.action == "check" { return keep(request, from: peer) }
            return .refuse("locked", "Vault đang khóa.")
        }
        if request.action == "pair" {
            // a permission added before the saved ones are read would replace them
            guard grants.isLoaded else { return .refuse("locked", "Vault đang mở.") }
            return pair(request.pin, with: peer, now: now)
        }
        if request.action == "save" { return save(request, from: peer) }
        var asked = request
        var offer: Offer?
        if request.action == "recheck" {
            guard let found = held(request.offer, by: peer) else { return Self.expired }
            offer = found
            asked.url = found.url
            asked.passive = true
        }
        let request = asked
        guard let page = request.url else { return .refuse("failed", "Thiếu địa chỉ trang.") }
        if request.passive == true, !isAllowed(peer) { return .refuse("unapproved", "Trình duyệt này chưa được phép.") }
        if request.action == "passkey_list" {
            guard isAllowed(peer) else { return .refuse("unapproved", "Trình duyệt này chưa được phép.") }
            return passkeyList(request)
        }
        if ["passkey_create", "passkey_get", "passkey_embedded_create", "passkey_embedded_get"].contains(request.action) {
            guard isAllowed(peer) else { return .refuse("unapproved", "Trình duyệt này chưa được phép.") }
            return passkey(request, from: peer)
        }
        if ["passkey_unknown", "passkey_accepted", "passkey_renamed"].contains(request.action) {
            guard isAllowed(peer) else { return .refuse("unapproved", "Trình duyệt này chưa được phép.") }
            passkeySignal(request, from: peer)
            // the same whatever happened: the page must not learn what is in the vault
            return BrowserReply(ok: true)
        }
        guard allowed(peer) else { return .refuse("denied", "Bạn đã từ chối cho trình duyệt này điền.") }
        do {
            let found = try items().filter { !$0.trashed && ($0.hasPassword || $0.hasTOTP || !$0.login.isEmpty) }
                .compactMap { item in SiteMatch.best(page: page, item: item).map { (item: item, match: $0.match, host: $0.host) } }
            switch request.action {
            case "search":
                return try search(request.query ?? "", page: page, found: found)
            case "check":
                guard let typed = Self.typed(request, from: peer) else { return .refuse("failed", "Yêu cầu không hợp lệ.") }
                return try check(typed, as: UUID().uuidString, found: found)
            case "recheck":
                guard var offer, let id = request.offer else { return Self.expired }
                if let login = request.login { offer.login = Self.trimmed(login) }
                return try check(offer, as: id, found: found)
            case "list":
                var reply = BrowserReply(ok: true)
                reply.items = Self.entries(Array(found.sorted { a, b in
                    if a.match != b.match { return a.match == .exact }
                    if a.item.favorite != b.item.favorite { return a.item.favorite }
                    if a.item.lastUsed != b.item.lastUsed { return a.item.lastUsed > b.item.lastUsed }
                    return a.item.title < b.item.title
                }.prefix(50)))
                return reply
            case "fill", "copy":
                // checked again: the page decides, not what the extension was told before
                let wanted = request.fields ?? []
                let item: VaultItem
                if let match = found.first(where: { $0.item.uuid == request.uuid })?.item {
                    item = match
                } else if request.action == "fill", request.link == true, request.passive != true, !wanted.isEmpty, let uuid = request.uuid {
                    guard confirmWrite() else { return .refuse("denied", "Bạn chưa cho app ghi vào vault.") }
                    item = try link(uuid, to: page, from: peer)
                } else {
                    return .refuse("no_match", "Mục này không được lưu cho trang đang mở.")
                }
                if request.action == "copy" {
                    // the app puts it on the clipboard: the browser never sees the value
                    guard let field = wanted.first, ["login", "password", "totp"].contains(field) else { return .refuse("failed", "Yêu cầu không hợp lệ.") }
                    onCopy(item, field, peer)
                    return BrowserReply(ok: true)
                }
                var reply = BrowserReply(ok: true)
                var given: [String] = []
                if wanted.contains("login"), !item.login.isEmpty { reply.login = item.login; given.append("login") }
                if wanted.contains("password"), item.hasPassword { reply.password = try secret(item.uuid, "password"); given.append("password") }
                if wanted.contains("totp"), item.hasTOTP { reply.totp = try secret(item.uuid, "totp"); given.append("totp") }
                guard !given.isEmpty else {
                    return .refuse("empty", item.hasPasskey ? "Mục này dùng passkey, hãy bấm nút đăng nhập bằng passkey của trang." : "Mục này không có thông tin mà trang đang hỏi.")
                }
                onFill(item, given, peer)
                return reply
            default:
                return .refuse("failed", "Yêu cầu không hợp lệ.")
            }
        } catch {
            return .refuse("failed", error.localizedDescription)
        }
    }

    private static func entries(_ items: [(item: VaultItem, match: SiteMatch, host: String)]) -> [BrowserReply.Entry] {
        items.map { .init(uuid: $0.item.uuid, title: $0.item.title, login: $0.item.login, host: $0.host, exact: $0.match == .exact,
                          password: $0.item.hasPassword, code: $0.item.hasTOTP) }
    }

    /// The address to save for a page: nothing after the host, which may hold tokens.
    static func origin(of page: String) -> String? {
        guard let address = URLComponents(string: page), ["https", "http"].contains(address.scheme?.lowercased()), address.host?.isEmpty == false else { return nil }
        var origin = URLComponents()
        origin.scheme = address.scheme
        origin.host = address.host
        origin.port = address.port
        return origin.string
    }

    /// Looks through the whole vault, because the entry may be saved without the address of this page.
    private func search(_ query: String, page: String, found: [(item: VaultItem, match: SiteMatch, host: String)]) throws -> BrowserReply {
        var reply = BrowserReply(ok: true)
        reply.items = []
        guard query.count <= 200, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return reply }
        index = SearchIndex(try items(), reusing: index)
        let known = Dictionary(found.map { ($0.item.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        reply.items = index.rank(query: query, context: FrontContext(pageURL: page), limit: 30) {
            !$0.trashed && ($0.hasPassword || $0.hasTOTP || !$0.login.isEmpty)
        }.map { ranked in
            if let match = known[ranked.item.uuid] { return Self.entries([match])[0] }
            let host = ranked.item.urls.lazy.compactMap(Matching.host(of:)).first ?? ""
            var entry = Self.entries([(ranked.item, .related, host)])[0]
            entry.other = true
            return entry
        }
        return reply
    }

    /// Adds the page to an entry, so that it is offered there from now on.
    private func link(_ uuid: String, to page: String, from peer: BrowserPeer) throws -> VaultItem {
        guard let url = Self.origin(of: page), let host = Matching.host(of: page),
              try items().contains(where: { $0.uuid == uuid && !$0.trashed }) else { throw HelperError("Không tìm thấy mục này trong vault.") }
        let detail = try detail(uuid)
        let empty = detail.fields.first { $0.type == "url" && !$0.hasValue }
        var edit = Self.edit(detail)
        edit.fields = [FieldEdit(uid: empty?.uid ?? 0, type: "url", label: empty?.label ?? "", value: url)]
        _ = try write(edit)
        guard let item = try items().first(where: { $0.uuid == uuid }), SiteMatch.best(page: page, item: item) != nil else {
            throw HelperError("Không thêm được địa chỉ trang vào mục này.")
        }
        onLink(item, host, peer)
        return item
    }

    /// Everything as it is.
    private static func edit(_ detail: ItemDetail) -> ItemEdit {
        let item = detail.item
        return ItemEdit(uuid: item.uuid, revision: item.revision, title: item.title, note: detail.note, category: item.category,
                        template: item.template, icon: item.icon, favorite: item.favorite)
    }

    private static let expired = BrowserReply.refuse("expired", "Đã quá lâu, app không còn giữ mật khẩu này.")

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func typed(_ request: BrowserRequest, from peer: BrowserPeer) -> Offer? {
        let login = trimmed(request.login ?? "")
        guard let password = request.password, !password.isEmpty, password.count <= 1000, login.count <= 500,
              let page = request.url, let url = origin(of: page) else { return nil }
        return Offer(url: url, login: login, password: password, program: peer.program, made: Date())
    }

    private static func reply(_ offer: Offer, as id: String, state: String, items: [BrowserReply.Entry]) -> BrowserReply {
        var reply = BrowserReply(ok: true)
        reply.offer = id
        reply.state = state
        reply.items = items
        reply.title = Matching.host(of: offer.url) ?? offer.url
        reply.login = offer.login
        return reply
    }

    /// The vault is locked: what was typed is held and compared once it is open.
    private func keep(_ request: BrowserRequest, from peer: BrowserPeer) -> BrowserReply {
        // before the vault was ever opened nobody knows which browsers are allowed; saving asks that again
        if grants.isLoaded, !isAllowed(peer) { return .refuse("unapproved", "Trình duyệt này chưa được phép.") }
        guard let offer = Self.typed(request, from: peer) else { return .refuse("failed", "Yêu cầu không hợp lệ.") }
        let id = UUID().uuidString
        hold(offer, as: id)
        return Self.reply(offer, as: id, state: "locked", items: [])
    }

    /// Compares what was typed with the vault. Nothing is offered when it is already there.
    private func check(_ offer: Offer, as id: String, found: [(item: VaultItem, match: SiteMatch, host: String)]) throws -> BrowserReply {
        let same = offer.login.isEmpty ? found : found.filter { $0.item.login.isEmpty || $0.item.login.caseInsensitiveCompare(offer.login) == .orderedSame }
        if try same.contains(where: { try $0.item.hasPassword && secret($0.item.uuid, "password") == offer.password }) {
            hold(nil, as: id)
            return BrowserReply(ok: true)
        }
        // the same account on another part of the site often has a password of its own, so that one is only a choice
        // an entry that names the account comes before one that has none
        let exact = same.filter { $0.match == .exact }.sorted { !$0.item.login.isEmpty && $1.item.login.isEmpty }
        // some sites take a user name or an email for one account, so the other entries of the page can be chosen too
        let others = found.filter { entry in entry.match == .exact && !same.contains { $0.item.uuid == entry.item.uuid } }
        let candidates = (exact + same.filter { $0.match != .exact } + others).prefix(20)
        hold(offer, as: id)
        return Self.reply(offer, as: id, state: exact.isEmpty ? "new" : "update", items: Self.entries(Array(candidates)))
    }

    /// The user pressed save. The password comes from the offer, never from this request.
    private func save(_ request: BrowserRequest, from peer: BrowserPeer) -> BrowserReply {
        guard isAllowed(peer) else { return .refuse("unapproved", "Trình duyệt này chưa được phép.") }
        guard let id = request.offer, let offer = held(id, by: peer) else { return Self.expired }
        guard confirmWrite() else { return .refuse("denied", "Bạn chưa cho app ghi vào vault.") }
        do {
            let edit: ItemEdit
            if let uuid = request.uuid {
                guard let item = try items().first(where: { $0.uuid == uuid && !$0.trashed }), SiteMatch.best(page: offer.url, item: item) != nil else {
                    return .refuse("no_match", "Mục này không được lưu cho trang đó.")
                }
                edit = Self.update(try detail(uuid), password: offer.password)
            } else {
                let title = (request.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let login = (request.login ?? offer.login).trimmingCharacters(in: .whitespacesAndNewlines)
                edit = Self.create(title: title.isEmpty ? offer.url : title, login: login, password: offer.password, url: offer.url)
            }
            let uuid = try write(edit)
            hold(nil, as: id)
            onSave(uuid, edit.title, request.uuid == nil, peer)
            return BrowserReply(ok: true)
        } catch {
            return .refuse("failed", error.localizedDescription)
        }
    }

    /// Changes the first password of an entry, the one that is filled, and nothing else.
    static func update(_ detail: ItemDetail, password: String) -> ItemEdit {
        var edit = edit(detail)
        let field = detail.fields.first { $0.type == "password" && $0.hasValue } ?? detail.fields.first { $0.type == "password" }
        edit.fields = [FieldEdit(uid: field?.uid ?? 0, type: "password", label: field?.label ?? "", value: password, secret: true)]
        return edit
    }

    static func create(title: String, login: String, password: String, url: String) -> ItemEdit {
        let kind = ItemKind.all.first { $0.id == "login" }
        let isEmail = login.contains("@")
        func field(_ type: String, _ value: String) -> FieldEdit? {
            guard !value.isEmpty else { return nil }
            let known = kind?.fields.first { $0.type == type }
            return FieldEdit(uid: known?.uid ?? 0, type: type, label: known?.label ?? "", value: value, secret: type == "password")
        }
        let hasEmail = kind?.fields.contains { $0.type == "email" } == true
        return ItemEdit(title: title, category: "login", template: "login.default", icon: kind?.iconJSON ?? "",
                        fields: [field(isEmail && hasEmail ? "email" : "username", login), field("password", password), field("url", url)].compactMap { $0 })
    }
}

/// The files that let browsers find the helper and the extension.
public struct BrowserLink {
    public struct Browser: Equatable, Identifiable {
        public let name: String
        let folder: String
        /// How the running browser calls itself, by the name of its app.
        public func isPeer(_ name: String) -> Bool { name == self.name || name.hasPrefix(self.name + " Browser") }
        public var id: String { folder }
    }

    public static let known = [
        Browser(name: "Google Chrome", folder: "Google/Chrome"), Browser(name: "Arc", folder: "Arc/User Data"),
        Browser(name: "Dia", folder: "Dia/User Data"), Browser(name: "Brave", folder: "BraveSoftware/Brave-Browser"),
        Browser(name: "Microsoft Edge", folder: "Microsoft Edge"), Browser(name: "Chromium", folder: "Chromium"),
    ]

    private let support: URL
    private let helper: URL

    public init(support: URL, helper: URL) {
        self.support = support
        self.helper = helper
    }

    private func file(_ browser: Browser) -> URL {
        support.appendingPathComponent(browser.folder).appendingPathComponent("NativeMessagingHosts/\(BrowserExtension.host).json")
    }

    /// Browsers that have been used on this Mac.
    public var present: [Browser] {
        Self.known.filter { FileManager.default.fileExists(atPath: support.appendingPathComponent($0.folder).path) }
    }

    private struct Manifest: Codable, Equatable {
        var name = BrowserExtension.host
        var description = "Enpass Companion"
        var path: String
        var type = "stdio"
        var allowed_origins = BrowserExtension.origins
    }

    private func saved(_ browser: Browser) -> Manifest? {
        try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: file(browser)))
    }

    public func isConnected(_ browser: Browser) -> Bool {
        saved(browser) == Manifest(path: helper.path)
    }

    /// Files written by an earlier version of this app may not allow every extension id.
    public func refresh() {
        for browser in Self.known where saved(browser)?.path == helper.path && !isConnected(browser) {
            try? connect(browser)
        }
    }

    /// Connects browsers that have no file yet, or one of an app that is gone. It gives them nothing:
    /// each still needs the user's permission. A file of another copy of the app is left alone.
    public func connectNew(except declined: Set<String>) {
        for browser in present where !declined.contains(browser.id) {
            if FileManager.default.fileExists(atPath: file(browser).path) {
                guard let path = saved(browser)?.path, !FileManager.default.fileExists(atPath: path) else { continue }
            }
            try? connect(browser)
        }
    }

    public func connect(_ browser: Browser) throws {
        let file = file(browser)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(Manifest(path: helper.path)).write(to: file, options: .atomic)
    }

    public func disconnect(_ browser: Browser) throws {
        let file = file(browser)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
