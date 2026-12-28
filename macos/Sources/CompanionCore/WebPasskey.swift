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

    public init(uuid: String, item: String, title: String, user: String, credential: String) {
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
    case create(site: String, user: String, entries: [VaultItem])
    case exists(site: String, title: String)
    case signIn(site: String, passkeys: [PasskeyMatch])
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

    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Written by hand: sites may compare it byte by byte, and JSONEncoder escapes slashes and picks its own order.
    static func clientData(_ type: String, challenge: String, page: String) -> Data? {
        guard let bytes = decode(challenge), bytes.count >= 16, let origin = BrowserService.origin(of: page),
              origin.allSatisfy({ $0.isASCII && $0 != "\"" && $0 != "\\" }) else { return nil }
        return Data(#"{"type":"\#(type)","challenge":"\#(encode(bytes))","origin":"\#(origin)","crossOrigin":false}"#.utf8)
    }
}

extension BrowserService {
    static let passkeyDeadline: TimeInterval = 110

    func passkey(_ request: BrowserRequest, from peer: BrowserPeer, now: () -> Date = Date.init) -> BrowserReply {
        let creating = request.action == "passkey_create"
        guard let page = request.url, let options = request.passkey, let site = WebPasskey.site(options.site, page: page),
              let clientData = WebPasskey.clientData(creating ? "webauthn.create" : "webauthn.get", challenge: options.challenge, page: page) else {
            return .refuse("unsupported", "Yêu cầu passkey không hợp lệ.")
        }
        guard askingPasskey.try() else { return .refuse("busy", "Đang hỏi về một passkey khác.") }
        defer { askingPasskey.unlock() }
        let started = now()
        var ask = PasskeyRequest(site: site, clientDataHash: Data(SHA256.hash(data: clientData)), verified: false)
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
                switch askPasskey(.create(site: site, user: user, entries: entries), peer) {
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
                switch askPasskey(.signIn(site: site, passkeys: usable), peer) {
                case .cancel: return Self.cancelled
                case .elsewhere: return .refuse("elsewhere", "")
                case .use(let index):
                    guard let index, usable.indices.contains(index) else { return Self.cancelled }
                    ask.uuid = usable[index].uuid
                }
            }
            switch options.verify {
            case "discouraged": break
            case "required":
                guard verifyUser(site) else { return Self.cancelled }
                ask.verified = true
            default:
                if canVerifyEasily() {
                    guard verifyUser(site) else { return Self.cancelled }
                    ask.verified = true
                }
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

    private static var cancelled: BrowserReply { .refuse("cancelled", "Bạn đã hủy.") }

    /// One short line, because the page chose it and the user reads it in a dialog.
    private static func line(_ text: String?) -> String? {
        let words = (text ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .format }
        let short = String(String(String.UnicodeScalarView(words)).trimmingCharacters(in: .whitespaces).prefix(100))
        return short.isEmpty ? nil : short
    }
}
