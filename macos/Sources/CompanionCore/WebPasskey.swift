import CryptoKit
import Foundation

/// What a page asks of a passkey, passed on by the extension. Everything in it is the page's word.
public struct PasskeyOptions: Codable, Equatable {
    public var site: String?
    public var siteName: String?
    /// As base64url, like every binary value here.
    public var challenge: String
    public var userHandle: String?
    public var userName: String?
    public var displayName: String?
    /// Signing in: the only passkeys the site accepts. Creating: those that must not exist yet.
    public var credentials: [String]?
    /// "required", "preferred" or "discouraged".
    public var verify: String?

    public init(site: String? = nil, siteName: String? = nil, challenge: String, userHandle: String? = nil, userName: String? = nil,
                displayName: String? = nil, credentials: [String]? = nil, verify: String? = nil) {
        self.site = site
        self.siteName = siteName
        self.challenge = challenge
        self.userHandle = userHandle
        self.userName = userName
        self.displayName = displayName
        self.credentials = credentials
        self.verify = verify
    }
}

/// What the page gets back.
public struct PasskeyAnswer: Codable, Equatable {
    public var credential: String
    public var clientData: String
    public var authenticatorData: String
    public var attestation: String?
    public var publicKey: String?
    public var signature: String?
    public var userHandle: String?
}

/// A passkey in the vault that can sign in to a site.
public struct PasskeyMatch: Codable, Equatable {
    public var uuid: String
    public var item: String
    public var title: String
    public var user: String
    public var credential: String
    public var userHandle: String
    public var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case uuid, item, title, user, credential
        case userHandle = "user_handle"
        case createdAt = "created_at"
    }

    public init(uuid: String, item: String, title: String, user: String, credential: String, userHandle: String = "", createdAt: Int64 = 0) {
        self.userHandle = userHandle
        self.createdAt = createdAt
        self.uuid = uuid
        self.item = item
        self.title = title
        self.user = user
        self.credential = credential
    }
}

/// To the helper, which alone touches private keys.
public struct PasskeyRequest: Codable, Equatable {
    public var uuid = ""
    public var item = ""
    public var title = ""
    public var url = ""
    public var site: String
    public var siteName = ""
    public var userHandle = Data()
    public var userName = ""
    public var displayName = ""
    public var device = ""
    public var clientDataHash: Data
    public var verified: Bool

    enum CodingKeys: String, CodingKey {
        case uuid, item, title, url, site, device, verified
        case siteName = "site_name"
        case userHandle = "user_handle"
        case userName = "user_name"
        case displayName = "display_name"
        case clientDataHash = "client_data_hash"
    }
}

public struct PasskeyResult: Codable, Equatable {
    public var item: String
    public var credential: Data
    public var authenticatorData: Data
    public var attestation: Data?
    public var publicKey: Data?
    public var signature: Data?
    public var userHandle: Data?

    enum CodingKeys: String, CodingKey {
        case item, credential, attestation, signature
        case authenticatorData = "authenticator_data"
        case publicKey = "public_key"
        case userHandle = "user_handle"
    }
}

/// What the user is asked before a passkey is made or used.
public enum PasskeyQuestion {
    /// `entries` could hold the new passkey, the most fitting first.
    /// `within` is the site in the address bar when another one asks in a frame of it.
    case create(site: String, user: String, entries: [VaultItem], within: String?)
    case exists(site: String, title: String)
    case signIn(site: String, passkeys: [PasskeyMatch], within: String?)
    /// The site says it no longer accepts these. `use` removes them.
    case gone(site: String, passkeys: [PasskeyMatch])
    /// The site now calls the account `user`. `use` changes the name.
    case renamed(site: String, passkey: PasskeyMatch, user: String)
}

public enum PasskeyChoice: Equatable {
    case cancel
    /// Leave it to the browser: a security key, a phone, another manager.
    case elsewhere
    /// The number of the entry or passkey offered; nil for a new entry.
    case use(Int?)
}

enum WebPasskey {
    /// The site a passkey belongs to, if this page may speak for it: its own host or a parent up to the registrable domain.
    static func site(_ asked: String?, page: String) -> String? {
        guard let address = URLComponents(string: page), let host = address.host?.lowercased(), !host.isEmpty else { return nil }
        guard address.scheme == "https" || (address.scheme == "http" && (host == "localhost" || host.hasSuffix(".localhost"))) else { return nil }
        // an address is not a domain
        guard !host.contains(":"), !host.split(separator: ".").allSatisfy({ Int($0) != nil }) else { return nil }
        guard let asked = asked?.lowercased(), asked != host else { return host }
        guard host.hasSuffix("." + asked), let own = SiteMatch.site(of: host), asked == own || asked.hasSuffix("." + own) else { return nil }
        return asked
    }

    private static func plain(_ letter: Character) -> Bool { letter.isASCII && letter != "\"" && letter != "\\" }

    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Written by hand: sites may compare it byte by byte, and JSONEncoder escapes slashes and picks its own order.
    /// `top` is the page around the frame that asks: the site then knows that it was embedded, and where.
    static func clientData(_ type: String, challenge: String, page: String, top: String? = nil) -> Data? {
        guard let bytes = decode(challenge), bytes.count >= 16, let origin = BrowserService.origin(of: page),
              origin.allSatisfy(plain) else { return nil }
        let start = #"{"type":"\#(type)","challenge":"\#(encode(bytes))","origin":"\#(origin)","crossOrigin":"#
        guard let top else { return Data((start + "false}").utf8) }
        guard let around = BrowserService.origin(of: top), around.allSatisfy(plain) else { return nil }
        return Data((start + #"true,"topOrigin":"\#(around)"}"#).utf8)
    }
}

extension BrowserService {
    static let passkeyDeadline: TimeInterval = 110

    func passkey(_ request: BrowserRequest, from peer: BrowserPeer, now: () -> Date = Date.init) -> BrowserReply {
        let creating = request.action.hasSuffix("_create")
        let embedded = request.action.hasPrefix("passkey_embedded_")
        guard embedded == (request.top != nil) else { return .refuse("unsupported", "Yêu cầu passkey không hợp lệ.") }
        let within = request.top.flatMap { URLComponents(string: $0)?.host }
        guard let page = request.url, let options = request.passkey, let site = WebPasskey.site(options.site, page: page),
              let clientData = WebPasskey.clientData(creating ? "webauthn.create" : "webauthn.get", challenge: options.challenge, page: page, top: request.top) else {
            return .refuse("unsupported", "Yêu cầu passkey không hợp lệ.")
        }
        guard askingPasskey.try() else { return .refuse("busy", "Đang hỏi về một passkey khác.") }
        defer { askingPasskey.unlock() }
        let started = now()
        var ask = PasskeyRequest(site: site, clientDataHash: Data(SHA256.hash(data: clientData)), verified: false)
        /// Chosen in the menu on the page.
        var chosen: PasskeyMatch?
        do {
            let known = Set((options.credentials ?? []).compactMap(WebPasskey.decode).map(WebPasskey.encode))
            let stored = try passkeys(site)
            if creating {
                guard let handle = options.userHandle.flatMap(WebPasskey.decode), (1...64).contains(handle.count) else {
                    return .refuse("unsupported", "Yêu cầu passkey không hợp lệ.")
                }
                if let double = stored.first(where: { known.contains($0.credential) }) {
                    // told to the site only after the user saw it
                    guard askPasskey(.exists(site: site, title: double.title), peer) != .elsewhere else { return .refuse("elsewhere", "") }
                    return .refuse("exists", "Đã có passkey cho tài khoản này.")
                }
                let user = Self.line(options.userName) ?? Self.line(options.displayName) ?? ""
                let entries = try items().filter { !$0.trashed && SiteMatch.best(page: page, item: $0) != nil }.sorted { a, b in
                    let (x, y) = (a.login.caseInsensitiveCompare(user) == .orderedSame, b.login.caseInsensitiveCompare(user) == .orderedSame)
                    return x != y ? x : a.title < b.title
                }
                switch askPasskey(.create(site: site, user: user, entries: entries, within: within), peer) {
                case .cancel: return Self.cancelled
                case .elsewhere: return .refuse("elsewhere", "")
                case .use(let index): ask.item = index.flatMap { entries.indices.contains($0) ? entries[$0].uuid : nil } ?? ""
                }
                guard confirmWrite() else { return Self.cancelled }
                ask.title = Self.line(options.siteName) ?? site
                ask.siteName = ask.title
                ask.url = Self.origin(of: page) ?? ""
                ask.userHandle = handle
                ask.userName = user
                ask.displayName = Self.line(options.displayName) ?? ""
            } else {
                let usable = known.isEmpty ? stored : stored.filter { known.contains($0.credential) }
                guard !usable.isEmpty else { return .refuse("none", "Vault không có passkey cho trang này.") }
                if let uuid = request.uuid {
                    guard let match = usable.first(where: { $0.uuid == uuid }) else { return .refuse("none", "Vault không có passkey này cho trang.") }
                    chosen = match
                    ask.uuid = uuid
                } else {
                    switch askPasskey(.signIn(site: site, passkeys: usable, within: within), peer) {
                    case .cancel: return Self.cancelled
                    case .elsewhere: return .refuse("elsewhere", "")
                    case .use(let index):
                        guard let index, usable.indices.contains(index) else { return Self.cancelled }
                        ask.uuid = usable[index].uuid
                    }
                }
            }
            // Without Touch ID, the open vault is the proof: its owner opened it, and confirms this use in the app.
            // Asking for the password of the Mac as well would prove nothing more. Google wants it done whatever it says.
            var touched = false
            if options.verify != "discouraged" || site == "google.com" {
                if canVerifyEasily() {
                    guard verifyUser(site) else { return Self.cancelled }
                    touched = true
                }
                ask.verified = true
            }
            // the app itself has to hear from the user once, whatever the browser says was chosen
            if let chosen, !touched {
                guard case .use = askPasskey(.signIn(site: site, passkeys: [chosen], within: within), peer) else { return Self.cancelled }
            }
            // the browser stopped waiting: a passkey the site never hears of must not be stored
            guard now().timeIntervalSince(started) < Self.passkeyDeadline else { return .refuse("error", "Đã quá thời gian chờ, hãy thử lại.") }
            let result = try creating ? createPasskey(ask) : signPasskey(ask)
            onPasskey(result.item, site, creating, peer)
            var reply = BrowserReply(ok: true)
            reply.passkey = PasskeyAnswer(credential: WebPasskey.encode(result.credential), clientData: WebPasskey.encode(clientData),
                                          authenticatorData: WebPasskey.encode(result.authenticatorData),
                                          attestation: result.attestation.map(WebPasskey.encode), publicKey: result.publicKey.map(WebPasskey.encode),
                                          signature: result.signature.map(WebPasskey.encode), userHandle: result.userHandle.map(WebPasskey.encode))
            return reply
        } catch {
            onPasskeyProblem(error.localizedDescription)
            return .refuse("error", error.localizedDescription)
        }
    }

    /// For the menu under a sign-in field. Like the accounts in it, these are shown by the extension and never told to the page.
    func passkeyList(_ request: BrowserRequest) -> BrowserReply {
        var reply = BrowserReply(ok: true)
        reply.passkeys = []
        guard let page = request.url, let options = request.passkey, let site = WebPasskey.site(options.site, page: page) else { return reply }
        let known = Set((options.credentials ?? []).compactMap(WebPasskey.decode).map(WebPasskey.encode))
        reply.passkeys = ((try? passkeys(site)) ?? []).filter { known.isEmpty || known.contains($0.credential) }.prefix(20).map {
            .init(uuid: $0.uuid, title: $0.title, user: $0.user, host: site, created: $0.createdAt)
        }
        return reply
    }

    /// A site tells what became of its passkeys (the WebAuthn signal methods). Nothing changes without the user's word,
    /// and what they refuse is not asked again until the app is restarted.
    func passkeySignal(_ request: BrowserRequest, from peer: BrowserPeer) {
        guard let page = request.url, let options = request.passkey, let site = WebPasskey.site(options.site, page: page) else { return }
        guard askingPasskey.try() else { return }
        defer { askingPasskey.unlock() }
        do {
            let named = options.credentials ?? []
            let known = Set(named.compactMap(WebPasskey.decode).map(WebPasskey.encode))
            let handle = options.userHandle.flatMap(WebPasskey.decode).map(WebPasskey.encode) ?? ""
            // one that cannot be read could be the one still in use
            guard named.allSatisfy({ WebPasskey.decode($0)?.isEmpty == false }) else { return }
            let stored = try passkeys(site)

            if request.action == "passkey_renamed" {
                guard !handle.isEmpty, let user = Self.line(options.userName) ?? Self.line(options.displayName) else { return }
                // either name may have been stored when it was made
                let names = [Self.line(options.userName), Self.line(options.displayName)]
                for passkey in stored where passkey.userHandle == handle && !names.contains(passkey.user) {
                    let refusal = "\(passkey.uuid) \(user)"
                    guard !refusedSignals.contains(refusal) else { continue }
                    guard case .use = askPasskey(.renamed(site: site, passkey: passkey, user: user), peer), confirmWrite() else {
                        refusedSignals.insert(refusal)
                        continue
                    }
                    try renamePasskey(passkey.uuid, user)
                    onPasskeyChange(passkey.item, site, false, peer)
                }
                return
            }

            let gone: [PasskeyMatch]
            if request.action == "passkey_unknown" {
                gone = stored.filter { known.contains($0.credential) }
            } else {
                guard !handle.isEmpty, options.credentials != nil else { return }
                gone = stored.filter { $0.userHandle == handle && !known.contains($0.credential) }
            }
            let asked = gone.filter { !refusedSignals.contains($0.uuid) }
            guard !asked.isEmpty else { return }
            guard case .use = askPasskey(.gone(site: site, passkeys: asked), peer), confirmWrite() else {
                refusedSignals.formUnion(asked.map(\.uuid))
                return
            }
            try removePasskeys(asked.map(\.uuid))
            for item in Set(asked.map(\.item)) { onPasskeyChange(item, site, true, peer) }
        } catch {
            onPasskeyProblem(error.localizedDescription)
        }
    }

    private static var cancelled: BrowserReply { .refuse("cancelled", "Bạn đã hủy.") }

    /// One short line, because the page chose it and the user reads it in a dialog.
    private static func line(_ text: String?) -> String? {
        let words = (text ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .format }
        let short = String(String(String.UnicodeScalarView(words)).trimmingCharacters(in: .whitespaces).prefix(100))
        return short.isEmpty ? nil : short
    }
}
