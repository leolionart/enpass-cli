import Darwin
import Foundation

public struct AgentRequest: Codable, Equatable {
    public var query: String
    public var login: String?
    /// `password`, `login` or `totp` of one entry, `list` for the names, `create` for a new entry,
    /// `icons` for the names with their icons, or `set_icons` to change those,
    /// or `tidy` to move entries to the trash,
    /// or `rename` to give entries other titles,
    /// or `merge` to put keys of one service into one entry,
    /// or `edit` and `trash` for one entry by exact title, or `sync`.
    public var field: String
    /// For a new entry.
    public var value: String?
    public var url: String?
    public var note: String?
    /// For `set_icons`.
    public var changes: [IconChange]?
    public var pictures: [Data]?
    /// Also change entries that have a picture of their own.
    public var replace: Bool?
    /// For `tidy`.
    public var tidy: [TidyEntry]?
    /// For `rename`.
    public var rename: [RenameEntry]?
    /// For `merge`, whose pictures are in `pictures`.
    public var merge: [KeyMerge]?

    public init(query: String, login: String? = nil, field: String, value: String? = nil, url: String? = nil, note: String? = nil) {
        self.query = query
        self.login = login
        self.field = field
        self.value = value
        self.url = url
        self.note = note
    }
}

/// Gives one entry a picture, by its place in the list of pictures.
public struct IconChange: Codable, Equatable {
    public var uuid: String
    public var picture: Int

    public init(uuid: String, picture: Int) {
        self.uuid = uuid
        self.picture = picture
    }
}

/// One entry for the trash, and the entry with the same value that stays.
public struct TidyEntry: Codable, Equatable {
    public var uuid: String
    public var sameAs: String?

    enum CodingKeys: String, CodingKey {
        case uuid, sameAs = "same_as"
    }

    public init(uuid: String, sameAs: String? = nil) {
        self.uuid = uuid
        self.sameAs = sameAs
    }
}

/// Another title for one entry.
public struct RenameEntry: Codable, Equatable {
    public var uuid: String
    public var title: String

    public init(uuid: String, title: String) {
        self.uuid = uuid
        self.title = title
    }
}

/// The entries `title/key` that become fields of one entry `title`.
public struct KeyMerge: Codable, Equatable {
    public var title: String
    public var keys: [String]
    /// Place in the pictures of the request.
    public var picture: Int?

    public init(title: String, keys: [String], picture: Int? = nil) {
        self.title = title
        self.keys = keys
        self.picture = picture
    }
}

/// What an agent needs to choose a picture for an entry. No secret in it.
private struct IconEntry: Encodable {
    let uuid, title, login, category, icon: String
    let hosts: [String]
    /// Has a picture that was attached to it.
    let own: Bool

    init(_ item: VaultItem) {
        uuid = item.uuid
        title = item.title
        login = item.login
        category = item.category
        icon = item.icon
        hosts = IconLocator.hosts(for: item)
        own = IconLocator.hasOwnPicture(item)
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
    /// Asks about new pictures, always: no grant covers them.
    public var approveIcons: ([(item: VaultItem, picture: Data)], Caller) -> Bool = { _, _ in false }
    public var writeIcons: ([IconChange], [Data]) throws -> Void = { _, _ in throw HelperError("không ghi được vào vault") }
    public var onIcons: (_ uuids: [String]) -> Void = { _ in }
    /// Asks about entries for the trash, always: no grant covers them. `kept` holds the same value, compared here.
    public var approveTidy: ([(item: VaultItem, kept: VaultItem?)], Caller) -> Bool = { _, _ in false }
    public var writeTidy: (_ uuids: [String]) throws -> Void = { _ in throw HelperError("không ghi được vào vault") }
    public var onTidy: (_ uuids: [String]) -> Void = { _ in }
    /// Asks about other titles, always: no grant covers them.
    public var approveRename: ([(item: VaultItem, title: String)], Caller) -> Bool = { _, _ in false }
    public var writeRename: ([RenameEntry]) throws -> Void = { _ in throw HelperError("không ghi được vào vault") }
    public var onRename: (_ uuids: [String]) -> Void = { _ in }
    /// The value of one field of an entry.
    public var reveal: (_ uuid: String, _ field: Int64) throws -> String = { _, _ in throw HelperError("không đọc được trường này") }
    /// Asks about keys that become one entry, always: no grant covers them.
    public var approveMerge: ([(title: String, keys: [VaultItem], picture: Data?)], Caller) -> Bool = { _, _ in false }
    /// Returns the first new entry.
    public var writeMerge: ([KeySet]) throws -> String = { _ in throw HelperError("không ghi được vào vault") }
    public var onMerge: (_ uuid: String, _ count: Int) -> Void = { _, _ in }
    public var onCreate: (_ uuid: String, _ title: String) -> Void = { _, _ in }
    /// Asks about a change to one entry, always: no grant covers it. The names of what changes, never the values.
    public var approveEdit: (VaultItem, [String], Caller) -> Bool = { _, _, _ in false }
    public var detail: (_ uuid: String) throws -> ItemDetail = { _ in throw HelperError("không đọc được mục này") }
    public var onEdit: (_ uuid: String, _ title: String) -> Void = { _, _ in }
    /// Merges with the synced copy and says what happened.
    public var sync: () throws -> String = { throw HelperError("chưa kết nối nơi đồng bộ trong Enpass Companion") }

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
        guard ["password", "login", "totp", "list", "create", "icons", "set_icons", "tidy", "rename", "merge", "edit", "trash", "sync"].contains(request.field) else {
            return finish(.failed, .refuse("field must be password, login or totp"))
        }
        if request.field == "list" || request.field == "icons" { title = "Danh sách mục" }
        if request.field == "set_icons" { title = "Hình của \(request.changes?.count ?? 0) mục" }
        if request.field == "tidy" { title = "Bỏ \(request.tidy?.count ?? 0) mục vào thùng rác" }
        if request.field == "rename" { title = "Đổi tên \(request.rename?.count ?? 0) mục" }
        if request.field == "merge" { title = "Gộp key: \((request.merge ?? []).map(\.title).joined(separator: ", "))" }
        if request.field == "sync" { title = "Đồng bộ" }
        if isBlocked() { return finish(.blocked, .refuse("agents are switched off in Enpass Companion")) }
        if !isUnlocked(), !awaitUnlock(caller) { return finish(.locked, .refuse("the vault is locked, open Enpass Companion and unlock it")) }

        let open = grants.open(agent: caller.identity.name, program: caller.program)
        if request.field == "list" || request.field == "icons" {
            guard open.keys else { return finish(.denied, .refuse("the list of entries is only for agents that are let in without asking: Enpass Companion, Settings, Agent")) }
            do {
                let known = try items().filter { !$0.trashed && (open.everything || Self.holdsKeys($0)) }
                if request.field == "icons" {
                    return finish(.reused, AgentResponse(ok: true, value: String(decoding: try JSONEncoder().encode(known.map(IconEntry.init)), as: UTF8.self)))
                }
                // a key set is listed by its keys, which is what can be asked for
                let names = known.flatMap { item in
                    guard let keys = item.keyFields, !keys.isEmpty else { return [["title": item.title, "login": item.login, "category": item.category]] }
                    return keys.map { ["title": "\(item.title)/\($0.label)", "login": $0.label, "category": item.category] }
                }
                return finish(.reused, AgentResponse(ok: true, value: String(decoding: try JSONEncoder().encode(names), as: UTF8.self)))
            } catch {
                return finish(.failed, .refuse(error.localizedDescription))
            }
        }
        if request.field == "set_icons" {
            let pictures = request.pictures ?? []
            guard let changes = request.changes, !changes.isEmpty, Set(changes.map(\.uuid)).count == changes.count,
                  changes.allSatisfy({ pictures.indices.contains($0.picture) }) else {
                return finish(.failed, .refuse("give each entry one picture"))
            }
            do {
                let known = Dictionary(try items().filter { !$0.trashed }.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
                guard changes.allSatisfy({ known[$0.uuid] != nil }) else { return finish(.noMatch, .refuse("no entry with one of these identifiers")) }
                // a picture the user chose stays unless replacing it was asked for
                let wanted = changes.filter { request.replace == true || !IconLocator.hasOwnPicture(known[$0.uuid]!) }
                if !wanted.isEmpty {
                    guard approveIcons(wanted.map { (known[$0.uuid]!, pictures[$0.picture]) }, caller), confirmWrite() else {
                        return finish(.denied, .refuse("denied by user"))
                    }
                    try writeIcons(wanted, pictures)
                    onIcons(wanted.map(\.uuid))
                }
                return finish(.approved, AgentResponse(ok: true, value: "\(wanted.count) changed, \(changes.count - wanted.count) kept their own picture"))
            } catch {
                return finish(.failed, .refuse(error.localizedDescription))
            }
        }
        if request.field == "tidy" {
            // only what this agent may see the names of
            guard open.keys else { return finish(.denied, .refuse("only for agents that are let in without asking: Enpass Companion, Settings, Agent")) }
            let wanted = request.tidy ?? []
            let leaving = Set(wanted.map(\.uuid))
            guard !wanted.isEmpty, leaving.count == wanted.count else { return finish(.failed, .refuse("give each entry once")) }
            do {
                let known = Dictionary(try items().filter { !$0.trashed && (open.everything || Self.holdsKeys($0)) }.map { ($0.uuid, $0) },
                                       uniquingKeysWith: { first, _ in first })
                var list: [(item: VaultItem, kept: VaultItem?)] = []
                for entry in wanted {
                    guard let item = known[entry.uuid] else { return finish(.noMatch, .refuse("no entry with one of these identifiers")) }
                    guard let same = entry.sameAs, !same.isEmpty else { list.append((item, nil)); continue }
                    guard let kept = known[same], !leaving.contains(same) else {
                        return finish(.noMatch, .refuse("the entry that “\(item.title)” repeats has to stay"))
                    }
                    guard item.hasPassword, kept.hasPassword, try secret(item.uuid, "password") == secret(kept.uuid, "password") else {
                        return finish(.failed, .refuse("“\(item.title)” and “\(kept.title)” do not hold the same value"))
                    }
                    list.append((item, kept))
                }
                guard approveTidy(list, caller), confirmWrite() else { return finish(.denied, .refuse("denied by user")) }
                try writeTidy(wanted.map(\.uuid))
                onTidy(wanted.map(\.uuid))
                return finish(.approved, AgentResponse(ok: true, value: "\(wanted.count) moved to the trash"))
            } catch {
                return finish(.failed, .refuse(error.localizedDescription))
            }
        }
        if request.field == "sync" {
            do {
                return finish(.reused, AgentResponse(ok: true, value: try sync()))
            } catch {
                return finish(.failed, .refuse(error.localizedDescription))
            }
        }
        if request.field == "edit" || request.field == "trash" { return change(request, from: caller, finish) }
        if request.field == "rename" { return rename(request, from: caller, open: open, finish) }
        if request.field == "merge" { return merge(request, from: caller, allowed: open.keys, finish) }
        if request.field == "create" {
            title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 200, let value = request.value, !value.isEmpty else {
                return finish(.failed, .refuse("a new entry needs a title and a password"))
            }
            do {
                guard try !items().contains(where: { !$0.trashed && $0.title.caseInsensitiveCompare(title) == .orderedSame }), try keys(named: title).isEmpty else {
                    return finish(.noMatch, .refuse("an entry with that title exists already, change it in the app"))
                }
                if let twin = try keyHolding(value) {
                    // the name only for those who may see it
                    return finish(.noMatch, .refuse(open.keys ? "that value is stored already as “\(twin)”, use that entry"
                                                              : "that value is stored already under another name"))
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
            if matches.isEmpty, request.field != "totp" {
                let found = try keys(named: request.query).filter { request.login == nil || $0.key.label.caseInsensitiveCompare(request.login!) == .orderedSame }
                if found.count > 1 { return finish(.noMatch, .refuse("several fields of that entry have this name")) }
                if let (item, key) = found.first {
                    title = "\(item.title)/\(key.label)"
                    // asked about and allowed by itself: one key never opens the others
                    let place = "\(item.uuid)#\(key.uid)"
                    let granted = open.keys || grants.allows(agent: caller.identity.name, program: caller.program, entry: place)
                    if !granted {
                        var shown = item
                        shown.title = title
                        shown.login = ""
                        let answer = approve(shown, request.field, caller)
                        if answer == .deny { return finish(.denied, .refuse("denied by user")) }
                        remember(answer, place, title, caller)
                    }
                    let value = request.field == "login" ? key.label : try reveal(item.uuid, key.uid)
                    return finish(granted ? .reused : .approved, AgentResponse(ok: true, value: value))
                }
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
                remember(answer, item.uuid, item.title, caller)
            }
            let value = request.field == "login" ? item.login : try secret(item.uuid, request.field)
            return finish(granted ? .reused : .approved, AgentResponse(ok: true, value: value))
        } catch {
            return finish(.failed, .refuse(error.localizedDescription))
        }
    }
}

extension AgentService {
    /// People reuse passwords, but a token this long is the same key.
    static let shortestToken = 20

    /// The name of the key that holds this value already, so that a key has one place to be changed in.
    private func keyHolding(_ value: String) throws -> String? {
        guard value.count >= Self.shortestToken else { return nil }
        for item in try items() where !item.trashed {
            if item.hasPassword, Grant.isScriptKey(item.title), try secret(item.uuid, "password") == value { return item.title }
            for key in item.keyFields ?? [] where try reveal(item.uuid, key.uid) == value { return "\(item.title)/\(key.label)" }
        }
        return nil
    }

    /// Titles only, and only to names a script can ask for.
    private func rename(_ request: AgentRequest, from caller: Caller, open: (everything: Bool, keys: Bool),
                        _ finish: (AccessOutcome, AgentResponse) -> AgentResponse) -> AgentResponse {
        // only what this agent may see the names of
        guard open.keys else { return finish(.denied, .refuse("only for agents that are let in without asking: Enpass Companion, Settings, Agent")) }
        let wanted = request.rename ?? []
        guard !wanted.isEmpty, Set(wanted.map(\.uuid)).count == wanted.count else { return finish(.failed, .refuse("give each entry once")) }
        if let wrong = wanted.first(where: { !Self.isKeyName($0.title) }) {
            return finish(.failed, .refuse("“\(wrong.title.prefix(200))” is not a name for a key, use service/key in lower case"))
        }
        do {
            let all = try items().filter { !$0.trashed }
            let known = Dictionary(all.filter { open.everything || Self.holdsKeys($0) }.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
            var list: [(item: VaultItem, title: String)] = []
            for entry in wanted {
                guard let item = known[entry.uuid] else { return finish(.noMatch, .refuse("no entry with one of these identifiers")) }
                list.append((item, entry.title))
            }
            // every name a script can ask for afterwards belongs to one entry
            let titles = Dictionary(uniqueKeysWithValues: wanted.map { ($0.uuid, $0.title) })
            var owners: [String: Int] = [:]
            for item in all {
                let title = titles[item.uuid] ?? item.title
                for name in Set([title.lowercased()] + (item.keyFields ?? []).map { "\(title)/\($0.label)".lowercased() }) { owners[name, default: 0] += 1 }
            }
            for (item, title) in list {
                if let taken = ([title] + (item.keyFields ?? []).map { "\(title)/\($0.label)" }).first(where: { owners[$0.lowercased(), default: 0] > 1 }) {
                    return finish(.noMatch, .refuse("“\(taken)” is taken already"))
                }
            }
            guard approveRename(list, caller), confirmWrite() else { return finish(.denied, .refuse("denied by user")) }
            try writeRename(wanted)
            onRename(wanted.map(\.uuid))
            return finish(.approved, AgentResponse(ok: true, value: "\(wanted.count) renamed"))
        } catch {
            return finish(.failed, .refuse(error.localizedDescription))
        }
    }

    /// `service/key`, or `service` for an entry with a field for each key, in lower case.
    static func isKeyName(_ title: String) -> Bool {
        title.count <= 200 && title.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)*(/[a-z0-9]+([-_][a-z0-9]+)*)?$"#, options: .regularExpression) != nil
            && !title.hasSuffix("\n")
    }

    /// Whether an entry was made for scripts.
    static func holdsKeys(_ item: VaultItem) -> Bool { Grant.isScriptKey(item.title) || item.keyFields?.isEmpty == false }

    /// The fields of key sets that go by this name, `service/key`.
    private func keys(named name: String) throws -> [(item: VaultItem, key: KeyField)] {
        guard Grant.isScriptKey(name) else { return [] }
        return try items().filter { !$0.trashed }.flatMap { item in
            (item.keyFields ?? []).filter { "\(item.title)/\($0.label)".caseInsensitiveCompare(name) == .orderedSame }.map { (item, $0) }
        }
    }

    /// A new password, website or note for one entry, or that entry to the trash.
    private func change(_ request: AgentRequest, from caller: Caller, _ finish: (AccessOutcome, AgentResponse) -> AgentResponse) -> AgentResponse {
        do {
            var matches = try items().filter { !$0.trashed && $0.title.caseInsensitiveCompare(request.query) == .orderedSame }
            if let login = request.login { matches = matches.filter { $0.login.caseInsensitiveCompare(login) == .orderedSame } }
            guard let item = matches.first else { return finish(.noMatch, .refuse("no entry with that exact title")) }
            guard matches.count == 1 else { return finish(.noMatch, .refuse("several entries match, add the login")) }
            if request.field == "trash" {
                guard approveTidy([(item, nil)], caller), confirmWrite() else { return finish(.denied, .refuse("denied by user")) }
                try writeTidy([item.uuid])
                onTidy([item.uuid])
                return finish(.approved, AgentResponse(ok: true, value: item.title))
            }
            let detail = try detail(item.uuid)
            var fields: [FieldEdit] = []
            var changed: [String] = []
            for (kind, label, value, name) in [("password", "Password", request.value, "mật khẩu"), ("url", "Website", request.url, "địa chỉ trang")] {
                guard let value, !value.isEmpty else { continue }
                // an entry made by Enpass often has empty fields of a kind: the filled one is meant
                let same = detail.fields.filter { $0.type == kind }
                let existing = same.first(where: \.hasValue) ?? same.first
                fields.append(FieldEdit(uid: existing?.uid ?? 0, type: kind, label: existing?.label ?? label, value: value, secret: kind == "password"))
                changed.append(name)
            }
            let note = request.note.flatMap { $0.isEmpty ? nil : $0 }
            if note != nil { changed.append("ghi chú") }
            guard !changed.isEmpty else { return finish(.failed, .refuse("give a new password, url or note")) }
            guard approveEdit(item, changed, caller), confirmWrite() else { return finish(.denied, .refuse("denied by user")) }
            let edit = ItemEdit(uuid: item.uuid, revision: detail.item.revision, title: detail.item.title, note: note ?? detail.note,
                                category: detail.item.category, favorite: detail.item.favorite, fields: fields)
            _ = try write(edit)
            onEdit(item.uuid, item.title)
            return finish(.approved, AgentResponse(ok: true, value: item.title))
        } catch {
            return finish(.failed, .refuse(error.localizedDescription))
        }
    }

    private func remember(_ answer: Approval, _ entry: String, _ title: String, _ caller: Caller) {
        guard answer == .alwaysEntry || answer == .alwaysAll else { return }
        let all = answer == .alwaysAll
        grants.add(Grant(agent: caller.identity.name, program: caller.program, entry: all ? nil : entry, title: all ? "" : title, since: now()))
    }

    private func merge(_ request: AgentRequest, from caller: Caller, allowed: Bool, _ finish: (AccessOutcome, AgentResponse) -> AgentResponse) -> AgentResponse {
        guard allowed else { return finish(.denied, .refuse("only for agents that are let in without asking: Enpass Companion, Settings, Agent")) }
        let wanted = request.merge ?? [], pictures = request.pictures ?? []
        guard !wanted.isEmpty, wanted.allSatisfy({ $0.keys.count > 1 && ($0.picture.map(pictures.indices.contains) ?? true) }) else {
            return finish(.failed, .refuse("give each entry two keys or more"))
        }
        do {
            let known = Dictionary(grouping: try items().filter { !$0.trashed && Grant.isScriptKey($0.title) }, by: \.title)
            var list: [(title: String, keys: [VaultItem], picture: Data?)] = []
            for set in wanted {
                var parts: [VaultItem] = []
                for key in set.keys {
                    guard let found = known["\(set.title)/\(key)"], found.count == 1 else {
                        return finish(.noMatch, .refuse("there has to be exactly one entry “\(set.title)/\(key)”"))
                    }
                    parts.append(found[0])
                }
                list.append((set.title, parts, set.picture.map { pictures[$0] }))
            }
            guard approveMerge(list, caller), confirmWrite() else { return finish(.denied, .refuse("denied by user")) }
            let first = try writeMerge(list.map { KeySet(title: $0.title, uuids: $0.keys.map(\.uuid), picture: $0.picture) })
            onMerge(first, list.count)
            return finish(.approved, AgentResponse(ok: true, value: "\(list.reduce(0) { $0 + $1.keys.count }) keys are now in \(list.count) entries"))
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
    /// Longest request in bytes.
    private let limit: Int
    private var descriptor: Int32 = -1

    public convenience init(path: String, handler: @escaping (AgentRequest, Caller) -> AgentResponse) {
        // pictures come with the request
        self.init(path: path, limit: 4 * 1024 * 1024, raw: { data, peer in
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

    /// For Raycast: anything it did not start gets no answer.
    public convenience init(path: String, raycast: RaycastService) {
        self.init(path: path, raw: { data, peer in
            guard RaycastPeer.accepts(peer) else { return nil }
            let request = try? JSONDecoder().decode(RaycastRequest.self, from: data)
            return try? JSONEncoder().encode(request.map(raycast.handle) ?? .refuse("failed", "Yêu cầu không hợp lệ."))
        })
    }

    /// `raw` gets one request and the process that sent it.
    init(path: String, limit: Int = 16 * 1024, raw: @escaping (Data, Peer) -> Data?) {
        self.path = path
        self.limit = limit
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
        Thread.detachNewThread { [handler, limit] in
            // requests are served one at a time, so only one approval dialog can be open
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 { return }
                Self.serve(client, limit: limit, handler: handler)
                close(client)
            }
        }
    }

    public func stop() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
        unlink(path)
    }

    private static func serve(_ client: Int32, limit: Int, handler: (Data, Peer) -> Data?) {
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
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while data.count < limit {
            let count = read(client, &chunk, chunk.count)
            if count <= 0 { break }
            data.append(contentsOf: chunk[0..<count])
            if chunk[0..<count].contains(0x0A) { break }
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
