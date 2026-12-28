import Darwin
import Foundation

public struct AgentRequest: Codable, Equatable {
    public var query: String
    public var login: String?
    /// `password`, `login` or `totp` of one entry, `list` for the names, or `create` for a new entry.
    public var field: String
    /// For a new entry.
    public var value: String?
    public var url: String?
    public var note: String?

    public init(query: String, login: String? = nil, field: String, value: String? = nil, url: String? = nil, note: String? = nil) {
        self.query = query
        self.login = login
        self.field = field
        self.value = value
        self.url = url
        self.note = note
    }
}

public struct AgentResponse: Codable, Equatable {
    public var ok: Bool
    public var value: String?
    public var error: String?

    public init(ok: Bool, value: String? = nil, error: String? = nil) {
        self.ok = ok
        self.value = value
        self.error = error
    }

    static func refuse(_ reason: String) -> AgentResponse { AgentResponse(ok: false, error: reason) }
}

/// The process asking, the chain of programs that started it, and who that looks like.
public struct Caller: Equatable {
    public var pid: pid_t
    public var chain: [String]
    public var identity: AgentIdentity
    /// The agent's program, empty when there is nothing a lasting grant could be tied to.
    public var program: String

    public init(pid: pid_t, chain: [String], identity: AgentIdentity = AgentIdentity(), program: String = "") {
        self.program = program
        self.pid = pid
        self.chain = chain
        self.identity = identity
    }

    public static func of(pid: pid_t) -> Caller {
        var pids: [pid_t] = []
        var current = pid
        while current > 1, pids.count < 8 {
            pids.append(current)
            guard let parent = Processes.parent(current) else { break }
            current = parent
        }
        let facts = pids.map { ProcessFacts(path: Processes.path($0), args: Processes.arguments($0).args) }
        var (identity, index) = AgentIdentity.identify(facts)
        var program = ""
        if let index {
            identity.project = Processes.directory(pids[index])
            program = Processes.program(pids[index], facts[index], directory: identity.project)
        }
        let environment = Processes.arguments(pid, environment: ["CLISBOT_AGENT_ID", "CLAUDE_CODE_SESSION_ID"]).environment
        identity.session = String((environment["CLISBOT_AGENT_ID"] ?? environment["CLAUDE_CODE_SESSION_ID"] ?? "").prefix(8))
        return Caller(pid: pid, chain: facts.map(\.path), identity: identity, program: program)
    }
}

public enum Approval: Equatable {
    case deny
    case once
    /// From now on, this agent may have this entry.
    case alwaysEntry
    /// From now on, this agent may have any entry.
    case alwaysAll
}

/// Decides what an agent gets: exactly one entry by exact title, after approval or by a lasting grant.
/// The names of all entries only go to those who may have every entry.
public final class AgentService {
    private let items: () throws -> [VaultItem]
    private let secret: (_ uuid: String, _ field: String) throws -> String
    private let approve: (VaultItem, String, Caller) -> Approval
    private let now: () -> Date
    public let grants: GrantStore

    /// The user let no agent in at all, whatever was granted before.
    public var isBlocked: () -> Bool = { false }
    public var isUnlocked: () -> Bool = { true }
    /// Asks the user to open the vault and waits for it. False when they did not, or do not want to be asked.
    public var awaitUnlock: (Caller) -> Bool = { _ in false }
    /// Asks about a new entry.
    public var approveNew: (_ title: String, _ login: String, Caller) -> Bool = { _, _, _ in false }
    /// Asks once before the first write ever.
    public var confirmWrite: () -> Bool = { true }
    /// Saves a new entry and returns its identifier.
    public var write: (ItemEdit) throws -> String = { _ in throw HelperError("không ghi được vào vault") }
    public var onCreate: (_ uuid: String, _ title: String) -> Void = { _, _ in }

    /// Called once for every request, whatever became of it.
    public var onAccess: ((AccessRecord) -> Void)?

    public init(items: @escaping () throws -> [VaultItem],
                secret: @escaping (_ uuid: String, _ field: String) throws -> String,
                approve: @escaping (VaultItem, String, Caller) -> Approval,
                grants: GrantStore = GrantStore(),
                now: @escaping () -> Date = Date.init) {
        self.items = items
        self.secret = secret
        self.approve = approve
        self.grants = grants
        self.now = now
    }

    public func handle(_ request: AgentRequest, from caller: Caller) -> AgentResponse {
        var title = request.query
        func finish(_ outcome: AccessOutcome, _ response: AgentResponse) -> AgentResponse {
            onAccess?(AccessRecord(time: now(), identity: caller.identity, title: String(title.prefix(200)),
                                   field: String(request.field.prefix(20)), outcome: outcome,
                                   detail: response.error ?? "",
                                   chain: caller.chain.map { ($0 as NSString).lastPathComponent }))
            return response
        }
        guard ["password", "login", "totp", "list", "create"].contains(request.field) else {
            return finish(.failed, .refuse("field must be password, login or totp"))
        }
        if request.field == "list" { title = "Danh sách mục" }
        if isBlocked() { return finish(.blocked, .refuse("agents are switched off in Enpass Companion")) }
        if !isUnlocked(), !awaitUnlock(caller) { return finish(.locked, .refuse("the vault is locked, open Enpass Companion and unlock it")) }

        let open = grants.open(agent: caller.identity.name, program: caller.program)
        if request.field == "list" {
            guard open.keys else { return finish(.denied, .refuse("the list of entries is only for agents that are let in without asking: Enpass Companion, Settings, Agent")) }
            do {
                let names = try items().filter { !$0.trashed && (open.everything || Grant.isScriptKey($0.title)) }
                    .map { ["title": $0.title, "login": $0.login, "category": $0.category] }
                return finish(.reused, AgentResponse(ok: true, value: String(decoding: try JSONEncoder().encode(names), as: UTF8.self)))
            } catch {
                return finish(.failed, .refuse(error.localizedDescription))
            }
        }
        if request.field == "create" {
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 200, let value = request.value, !value.isEmpty else {
                return finish(.failed, .refuse("a new entry needs a title and a password"))
            }
            do {
                guard try !items().contains(where: { !$0.trashed && $0.title.caseInsensitiveCompare(title) == .orderedSame }) else {
                    return finish(.noMatch, .refuse("an entry with that title exists already, change it in the app"))
                }
                let free = grants.shares(.adding)
                guard free || approveNew(title, request.login ?? "", caller), confirmWrite() else { return finish(.denied, .refuse("denied by user")) }
                var edit = BrowserService.create(title: title, login: request.login ?? "", password: value, url: request.url ?? "")
                edit.category = "password"
                edit.note = request.note ?? ""
                onCreate(try write(edit), title)
                return finish(free ? .reused : .approved, AgentResponse(ok: true, value: title))
            } catch {
                return finish(.failed, .refuse(error.localizedDescription))
            }
        }
        do {
            var matches = try items().filter {
                !$0.trashed && ($0.hasPassword || $0.hasTOTP) && $0.title.caseInsensitiveCompare(request.query) == .orderedSame
            }
            if let login = request.login {
                matches = matches.filter { $0.login.caseInsensitiveCompare(login) == .orderedSame }
            }
            guard let item = matches.first else { return finish(.noMatch, .refuse("no entry with that exact title")) }
            guard matches.count == 1 else { return finish(.noMatch, .refuse("several entries match, add the login")) }
            title = item.title

            if request.field == "password" && !item.hasPassword { return finish(.noMatch, .refuse("that entry has no password")) }
            if request.field == "totp" && !item.hasTOTP { return finish(.noMatch, .refuse("that entry has no one-time code")) }

            let granted = open.everything || (open.keys && Grant.isScriptKey(item.title)) || grants.allows(agent: caller.identity.name, program: caller.program, entry: item.uuid)
            if !granted {
                let answer = approve(item, request.field, caller)
                if answer == .deny { return finish(.denied, .refuse("denied by user")) }
                if answer == .alwaysEntry || answer == .alwaysAll {
                    let all = answer == .alwaysAll
                    grants.add(Grant(agent: caller.identity.name, program: caller.program, entry: all ? nil : item.uuid,
                                     title: all ? "" : item.title, since: now()))
                }
            }
            let value = request.field == "login" ? item.login : try secret(item.uuid, request.field)
            return finish(granted ? .reused : .approved, AgentResponse(ok: true, value: value))
        } catch {
            return finish(.failed, .refuse(error.localizedDescription))
        }
    }
}

/// One JSON request and one JSON answer per connection on a user-only Unix socket.
public final class AgentServer {
    private let path: String
    /// The process on the other end.
    struct Peer {
        let pid: pid_t
        /// The kernel's name for it, for checking what it is signed as.
        let token: Data
    }

    private let handler: (Data, Peer) -> Data?
    private var descriptor: Int32 = -1

    public convenience init(path: String, handler: @escaping (AgentRequest, Caller) -> AgentResponse) {
        self.init(path: path, raw: { data, peer in
            let request = try? JSONDecoder().decode(AgentRequest.self, from: data)
            return try? JSONEncoder().encode(request.map { handler($0, Caller.of(pid: peer.pid)) } ?? .refuse("malformed request"))
        })
    }

    /// For the browser extension, whose messages come through our own helper.
    public convenience init(path: String, helper: String, browser: BrowserService) {
        self.init(path: path, raw: { data, peer in
            var reply = BrowserReply.refuse("failed", "Yêu cầu không hợp lệ.")
            if let peer = BrowserPeer.of(pid: peer.pid, helper: helper), let request = try? JSONDecoder().decode(BrowserRequest.self, from: data) {
                reply = browser.handle(request, from: peer)
            }
            return try? JSONEncoder().encode(reply)
        })
    }

    /// For the AutoFill extension: anything not signed as it gets no answer.
    public convenience init(path: String, peer signed: SignedPeer, autoFill: AutoFillService) {
        self.init(path: path, raw: { data, peer in
            guard signed.accepts(token: peer.token) else { return nil }
            let request = try? JSONDecoder().decode(AutoFillRequest.self, from: data)
            return try? JSONEncoder().encode(request.map(autoFill.handle) ?? .refuse("failed", "Yêu cầu không hợp lệ."))
        })
    }

    /// `raw` gets one request and the process that sent it.
    init(path: String, raw: @escaping (Data, Peer) -> Data?) {
        self.path = path
        handler = raw
    }

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw HelperError("đường dẫn socket quá dài") }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
        }

        unlink(path)
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, size) }
        }
        guard descriptor >= 0, bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 64) == 0 else {
            throw HelperError("không mở được socket cho agent")
        }

        let listener = descriptor
        Thread.detachNewThread { [handler] in
            // requests are served one at a time, so only one approval dialog can be open
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 { return }
                Self.serve(client, handler: handler)
                close(client)
            }
        }
    }

    public func stop() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
        unlink(path)
    }

    private static func serve(_ client: Int32, handler: (Data, Peer) -> Data?) {
        var uid = uid_t()
        var gid = gid_t()
        var pid = pid_t()
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid(),
              getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 else { return }

        var token = audit_token_t()
        var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
        let hasToken = getsockopt(client, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLength) == 0
        let peer = Peer(pid: pid, token: hasToken ? withUnsafeBytes(of: &token) { Data($0) } : Data())

        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while !data.contains(0x0A), data.count < 16 * 1024 {
            let count = read(client, &chunk, chunk.count)
            if count <= 0 { break }
            data.append(contentsOf: chunk[0..<count])
        }

        guard var reply = handler(data, peer) else { return }
        reply.append(0x0A)
        reply.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = write(client, buffer.baseAddress! + sent, buffer.count - sent)
                if count <= 0 { return }
                sent += count
            }
        }
    }
}
