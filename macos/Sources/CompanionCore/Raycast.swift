import Foundation

public struct RaycastRequest: Codable, Equatable {
    /// connect, unlock, open, search, icons, fill or copy
    public var action: String
    public var query: String?
    /// With `search`: Raycast was just opened, so look again at what is behind it.
    public var fresh: Bool?
    public var uuid: String?
    /// With `icons`.
    public var uuids: [String]?
    /// With `fill`: password, login, both or totp. With `copy`: password, login or totp. With `search`: totp for entries that have a code.
    public var what: String?

    public init(action: String, query: String? = nil, fresh: Bool? = nil, uuid: String? = nil, what: String? = nil) {
        self.action = action
        self.query = query
        self.fresh = fresh
        self.uuid = uuid
        self.what = what
    }
}

/// Has no place for a secret: the app types and copies by itself, Raycast only hears whether it worked.
public struct RaycastReply: Codable, Equatable {
    public struct Entry: Codable, Equatable {
        public var uuid: String
        public var title: String
        public var login: String
        public var host: String
        public var category: String
        public var favorite: Bool
        /// Belongs to the page or app behind Raycast.
        public var here: Bool
        public var password: Bool
        /// Has a one-time code.
        public var code: Bool
    }

    public var ok: Bool
    /// locked, unapproved, no_match or failed
    public var code: String?
    public var error: String?
    public var items: [Entry]?
    /// PNG pictures by entry. One that is still being read is left out: ask again.
    public var icons: [String: Data]?

    public init(ok: Bool, code: String? = nil, error: String? = nil) {
        self.ok = ok
        self.code = code
        self.error = error
    }

    static func refuse(_ code: String, _ error: String) -> RaycastReply { RaycastReply(ok: false, code: code, error: error) }
}

/// The program that runs Raycast's extensions. Any program can start a copy of it, so Raycast itself must have.
public enum RaycastPeer {
    public static let app = "com.raycast.macos"
    static let team = "SY64MV22J9"
    static let program = "team:\(team):\(app)"
    private static let node = SignedPeer(identifier: "com.raycast.node", team: team)

    static func accepts(_ peer: AgentServer.Peer) -> Bool {
        guard node?.accepts(token: peer.token) == true, let parent = Processes.parent(peer.pid) else { return false }
        return Processes.program(parent, ProcessFacts(path: Processes.path(parent)), directory: "/") == program
    }
}

/// Lets Raycast find entries by name and tell the app to type or copy one.
/// All Raycast extensions share one process, so the permission is Raycast's, not our extension's.
public final class RaycastService {
    static let agent = "Raycast"
    private static let entry = "raycast"

    private let unlocked: () -> Bool
    private let items: () throws -> [VaultItem]
    private let approve: () -> Bool
    private let grants: GrantStore
    private var index = SearchIndex([])

    public var onUnlock: () -> Void = {}
    public var onOpen: () -> Void = {}
    /// What is behind Raycast. True when the command was just opened.
    public var context: (_ fresh: Bool) -> FrontContext = { _ in FrontContext() }
    /// The picture the app itself shows for each of these, as far as it is ready.
    public var icons: ([VaultItem]) -> [String: Data] = { _ in [:] }
    /// These return why nothing was typed or copied, nil when it was.
    public var fill: (_ item: VaultItem, _ what: String) -> String? = { _, _ in "Chưa điền được." }
    public var copy: (_ item: VaultItem, _ what: String) -> String? = { _, _ in "Chưa sao chép được." }

    public init(unlocked: @escaping () -> Bool, items: @escaping () throws -> [VaultItem], approve: @escaping () -> Bool, grants: GrantStore) {
        self.unlocked = unlocked
        self.items = items
        self.approve = approve
        self.grants = grants
    }

    private var isAllowed: Bool { grants.allows(agent: Self.agent, program: RaycastPeer.program, entry: Self.entry) }

    public func handle(_ request: RaycastRequest) -> RaycastReply {
        switch request.action {
        case "open":
            onOpen()
            return RaycastReply(ok: true)
        case "unlock":
            if !unlocked() { onUnlock() }
            return RaycastReply(ok: true)
        default: break
        }
        // a permission added before the saved ones are read would replace them
        guard unlocked(), grants.isLoaded else {
            index = SearchIndex([])
            return .refuse("locked", "Vault đang khóa.")
        }
        if request.action == "connect" {
            if isAllowed { return RaycastReply(ok: true) }
            guard approve() else { return .refuse("unapproved", "Bạn chưa cho phép Raycast.") }
            grants.add(Grant(agent: Self.agent, program: RaycastPeer.program, entry: Self.entry, title: "Tìm tên mục, bảo app điền và sao chép"))
            return RaycastReply(ok: true)
        }
        // never a dialog from here: searches come with every key typed
        guard isAllowed else { return .refuse("unapproved", "Raycast chưa được phép.") }
        do {
            switch request.action {
            case "search": return try search(request)
            case "icons":
                let wanted = Set((request.uuids ?? []).prefix(50))
                var reply = RaycastReply(ok: true)
                reply.icons = icons(try items().filter { !$0.trashed && wanted.contains($0.uuid) })
                return reply
            case "fill", "copy":
                let isFill = request.action == "fill"
                guard let what = request.what, (["password", "login", "totp"] + (isFill ? ["both", "signin"] : [])).contains(what) else {
                    return .refuse("failed", "Yêu cầu không hợp lệ.")
                }
                guard let item = try items().first(where: { $0.uuid == request.uuid && !$0.trashed }) else {
                    return .refuse("no_match", "Không còn mục này trong vault.")
                }
                if let problem = (isFill ? fill : copy)(item, what) { return .refuse("failed", problem) }
                return RaycastReply(ok: true)
            default: return .refuse("failed", "Yêu cầu không hợp lệ.")
            }
        } catch {
            return .refuse("failed", error.localizedDescription)
        }
    }

    private func search(_ request: RaycastRequest) throws -> RaycastReply {
        let query = request.query ?? ""
        guard query.count <= 200 else { return .refuse("failed", "Nội dung tìm quá dài.") }
        let context = context(request.fresh == true)
        index = SearchIndex(try items(), reusing: index)
        var reply = RaycastReply(ok: true)
        reply.items = index.rank(query: query, context: context, limit: 50) { !$0.trashed && (request.what != "totp" || $0.hasTOTP) }.map { ranked in
            let item = ranked.item
            return .init(uuid: item.uuid, title: item.title, login: item.login, host: item.urls.lazy.compactMap(Matching.host(of:)).first ?? "",
                         category: item.category, favorite: item.favorite, here: ranked.matchesContext, password: item.hasPassword, code: item.hasTOTP)
        }
        return reply
    }
}
