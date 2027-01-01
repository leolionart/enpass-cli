import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import CompanionCore

let github = VaultItem(uuid: "1", title: "GitHub", login: "me@example.com", urls: ["https://github.com/login"])
let bank = VaultItem(uuid: "2", title: "Ngân hàng Đông Á", login: "0901", urls: ["ebank.dongabank.com.vn"], usageCount: 50)
let work = VaultItem(uuid: "3", title: "GitHub", login: "work@example.com")

@Test func hostsAndDomains() {
    #expect(Matching.host(of: "www.GitHub.com/login") == "github.com")
    #expect(Matching.registrableDomain("ebank.dongabank.com.vn") == "dongabank.com.vn")
    #expect(Matching.registrableDomain("gist.github.com") == "github.com")
    #expect(Matching.registrableDomain("192.168.1.10") == "192.168.1.10")
}

@Test func searchIgnoresDiacriticsAndNeedsEveryWord() {
    let none = FrontContext()
    #expect(Matching.rank([github, bank], query: "ngan dong", context: none).map(\.item) == [bank])
    #expect(Matching.rank([github, bank], query: "github nothing", context: none).isEmpty)
}

@Test func currentSiteRanksFirstAndLookalikesDoNotMatch() {
    let onBank = Matching.rank([github, bank], query: "", context: FrontContext(appName: "Safari", pageURL: "https://www.dongabank.com.vn/x"))
    #expect(onBank.first?.item == bank && onBank.first?.matchesContext == true)
    for fake in ["https://github.com.evil.example/", "https://notgithub.com/"] {
        let ranked = Matching.rank([github], query: "", context: FrontContext(pageURL: fake))
        #expect(ranked.first?.matchesContext == false)
    }
}

@Test func sealedPasswordOpensOnlyWithTheSameKey() throws {
    let key = P256.KeyAgreement.PrivateKey()
    let (ephemeral, box) = try QuickUnlock.seal("mật khẩu", to: key.publicKey)
    let peer = try P256.KeyAgreement.PublicKey(x963Representation: ephemeral)
    #expect(try QuickUnlock.open(box, secret: key.sharedSecretFromKeyAgreement(with: peer)) == "mật khẩu")
    let other = P256.KeyAgreement.PrivateKey()
    #expect(throws: (any Error).self) { try QuickUnlock.open(box, secret: other.sharedSecretFromKeyAgreement(with: peer)) }
}

@Test func agentNeedsExactTitleAndApproval() {
    var asked = 0
    var answer = Approval.deny
    let service = AgentService(items: { [github, bank, work] }, secret: { uuid, _ in "secret-\(uuid)" },
                               approve: { _, _, _ in asked += 1; return answer })
    let script = Caller(pid: 1, chain: ["/bin/enpass-cli"], identity: AgentIdentity(name: "Codex"), program: "script:/codex")
    let request = AgentRequest(query: "ngân hàng đông á", login: nil, field: "password")

    #expect(service.handle(AgentRequest(query: "Git", field: "password"), from: script).ok == false)
    #expect(service.handle(AgentRequest(query: "GitHub", field: "password"), from: script).ok == false)
    #expect(asked == 0)
    #expect(service.handle(request, from: script) == AgentResponse(ok: false, error: "denied by user"))

    answer = .once
    #expect(service.handle(request, from: script).value == "secret-2")
    answer = .alwaysEntry
    #expect(service.handle(request, from: script).value == "secret-2")
    #expect(service.handle(request, from: script).value == "secret-2")
    #expect(asked == 3)

    // a program that only borrows the agent's name asks again
    answer = .deny
    let impostor = Caller(pid: 2, chain: ["/bin/enpass-cli"], identity: AgentIdentity(name: "Codex"), program: "script:/tmp/codex")
    #expect(service.handle(request, from: impostor).ok == false)
    service.grants.revokeAll()
    #expect(service.handle(request, from: script).ok == false)
    #expect(asked == 5)
}

/// Real helper, real socket, real `enpass-cli request`, against the repository's test vault.
@Test(.enabled(if: ProcessInfo.processInfo.environment["ENPASS_HELPER"] != nil))
func endToEndAgainstTestVault() throws {
    let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENPASS_HELPER"]!)
    let vault = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../test").standardized.path
    let client = HelperClient(executable: helper, vaultPath: vault)

    #expect(throws: (any Error).self) { try client.unlock(password: "wrong") }
    #expect(!client.isUnlocked)
    try client.unlock(password: "absolutely-No-clue")
    let items = try client.list()
    #expect(items.count == 1)
    let expected = try client.secret(uuid: items[0].uuid)
    #expect(!expected.isEmpty)

    let socket = "/tmp/enpass-test-\(getpid()).sock"
    let service = AgentService(items: client.list, secret: { uuid, _ in try client.secret(uuid: uuid) }, approve: { _, _, _ in .once })
    let server = AgentServer(path: socket, handler: service.handle)
    try server.start()
    defer { server.stop() }

    let process = Process()
    let pipe = Pipe()
    process.executableURL = helper
    process.arguments = ["request", items[0].title]
    process.environment = ["ENPASS_AGENT_SOCKET": socket, "HOME": NSHomeDirectory()]
    process.standardOutput = pipe
    try process.run()
    let printed = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    #expect(printed == expected + "\n")

    client.lock()
    #expect(throws: (any Error).self) { try client.list() }
}

@Test func agentsGetWhatIsSharedWithEveryone() throws {
    var asked = 0, records: [AccessRecord] = []
    let grants = GrantStore()
    let key = VaultItem(uuid: "k", title: "n8n/api-key", login: "api-key")
    let service = AgentService(items: { [github, key] }, secret: { uuid, _ in "secret-\(uuid)" },
                               approve: { _, _, _ in asked += 1; return .deny }, grants: grants)
    service.onAccess = { records.append($0) }
    // a plain shell, which can hold no grant of its own
    let shell = Caller(pid: 1, chain: ["/bin/zsh"])
    func get(_ title: String) -> AgentResponse { service.handle(AgentRequest(query: title, field: "password"), from: shell) }
    func names() throws -> [String?]? {
        guard let value = service.handle(AgentRequest(query: "", field: "list"), from: shell).value else { return nil }
        return try JSONDecoder().decode([[String: String]].self, from: Data(value.utf8)).map { $0["title"] }
    }
    #expect(!get("GitHub").ok && !get("n8n/api-key").ok)
    #expect(try names() == nil)
    #expect(asked == 2)

    grants.share(reading: .scriptKeys)
    #expect(get("n8n/api-key").value == "secret-k")
    #expect(try names() == ["n8n/api-key"])
    #expect(asked == 2)
    #expect(!get("GitHub").ok)
    #expect(asked == 3)

    grants.share(reading: .everything)
    #expect(get("GitHub").ok && get("n8n/api-key").ok)
    #expect(try names() == ["GitHub", "n8n/api-key"])
    #expect(asked == 3)
    // browsers are asked about by themselves
    #expect(!grants.allows(agent: "Trình duyệt Chrome", program: "team:X:chrome", entry: "browser"))

    // switched off beats every grant
    service.isBlocked = { true }
    #expect(!get("GitHub").ok)
    #expect(try names() == nil)
    #expect(records.last?.outcome == .blocked)
    service.isBlocked = { false }

    var opened = false, reminders = 0
    service.isUnlocked = { opened }
    service.awaitUnlock = { _ in reminders += 1; return false }
    #expect(!get("GitHub").ok)
    #expect(records.last?.outcome == .locked)
    service.awaitUnlock = { _ in reminders += 1; opened = true; return true }
    #expect(get("GitHub").ok && get("GitHub").ok)
    #expect(reminders == 2)

    grants.share(reading: nil)
    #expect(!get("GitHub").ok)
    #expect(asked == 4)
}

@Test func scriptKeysAreToldByTheirTitle() {
    for title in ["n8n/api-key", "n8n.example/api_key"] { #expect(Grant.isScriptKey(title)) }
    for title in ["GitHub", "https://a.example", "a/b/c", "/a", "a/", "Bank / Visa", "a b/c"] { #expect(!Grant.isScriptKey(title)) }
}

@Test func agentsAddEntriesButNeverChangeOne() {
    var asked = 0, answer = false, written: [ItemEdit] = [], records: [AccessRecord] = []
    let service = AgentService(items: { [github] }, secret: { _, _ in "" }, approve: { _, _, _ in .deny })
    service.approveNew = { _, _, _ in asked += 1; return answer }
    service.write = { written.append($0); return "new" }
    service.onAccess = { records.append($0) }
    let shell = Caller(pid: 1, chain: [])
    func add(_ title: String, _ value: String? = "s3cret") -> AgentResponse {
        service.handle(AgentRequest(query: title, login: "key", field: "create", value: value, note: "n"), from: shell)
    }
    // reading everything does not include writing
    service.grants.share(reading: .everything)
    #expect(!add("n8n/key").ok)
    #expect(asked == 1 && written.isEmpty)
    answer = true
    #expect(add("n8n/key").ok)
    #expect(written.first?.title == "n8n/key" && written.first?.category == "password" && written.first?.uuid == "")
    #expect(written.first?.fields.contains { $0.type == "password" && $0.value == "s3cret" } == true)

    #expect(!add("github").ok && !add(" ").ok && !add("a/b", "").ok && !add("a/b", nil).ok)
    #expect(asked == 2 && written.count == 1)

    service.grants.add(.shared(.adding))
    #expect(add("a/b").ok)
    service.confirmWrite = { false }
    #expect(!add("a/c").ok)
    #expect(asked == 2 && written.count == 2)
    #expect(!records.contains { "\($0)".contains("s3cret") })
}

@Test func aKeyIsStoredOnlyOnce() {
    let token = String(repeating: "k", count: 24)
    let kept = VaultItem(uuid: "k", title: "n8n.example/api-key", login: "api-key", hasPassword: true)
    let login = VaultItem(uuid: "l", title: "GitHub", login: "me", hasPassword: true)
    let secrets = ["k": token, "l": String(repeating: "p", count: 24)]
    var written = 0
    let service = AgentService(items: { [kept, login] }, secret: { uuid, _ in secrets[uuid]! }, approve: { _, _, _ in .deny })
    service.approveNew = { _, _, _ in true }
    service.write = { _ in written += 1; return "new" }
    func add(_ value: String) -> AgentResponse {
        service.handle(AgentRequest(query: "other/key", field: "create", value: value), from: Caller(pid: 1, chain: []))
    }
    // without the right to see names, the answer does not tell one
    #expect(!add(token).ok && add(token).error?.contains("n8n") == false && written == 0)
    service.grants.share(reading: .scriptKeys)
    #expect(add(token).error?.contains("n8n.example/api-key") == true && written == 0)
    // the password of a person's entry is nobody's business
    #expect(add(secrets["l"]!).ok && add("short").ok && written == 2)
}

@Test func agentsTidyOnlyAfterAQuestion() {
    func key(_ uuid: String, _ title: String) -> VaultItem { VaultItem(uuid: uuid, title: title, login: "x", hasPassword: true) }
    let all = [key("a", "n8n/api-key"), key("b", "n8n.old/KEY"), key("c", "tg/bot"), key("d", "GitHub")]
    let secrets = ["a": "same", "b": "same", "c": "other", "d": "same"]
    var asked: [[String?]] = [], answer = false, written: [[String]] = []
    let service = AgentService(items: { all }, secret: { uuid, _ in secrets[uuid]! }, approve: { _, _, _ in .deny })
    service.approveTidy = { list, _ in asked.append(list.map { $0.kept?.uuid }); return answer }
    service.writeTidy = { written.append($0) }
    func tidy(_ entries: [TidyEntry]) -> AgentResponse {
        var request = AgentRequest(query: "", field: "tidy")
        request.tidy = entries
        return service.handle(request, from: Caller(pid: 1, chain: []))
    }
    let pair = [TidyEntry(uuid: "b", sameAs: "a"), TidyEntry(uuid: "c")]
    #expect(!tidy(pair).ok && asked.isEmpty)
    service.grants.share(reading: .scriptKeys)
    #expect(!tidy(pair).ok && asked == [["a", nil]] && written.isEmpty)
    answer = true
    #expect(tidy(pair).ok && written == [["b", "c"]])
    // a wrong claim, a kept entry that leaves too, itself, twice, unknown, out of sight
    for wrong in [[TidyEntry(uuid: "c", sameAs: "a")], [TidyEntry(uuid: "b", sameAs: "a"), TidyEntry(uuid: "a", sameAs: "b")],
                  [TidyEntry(uuid: "a", sameAs: "a")], [TidyEntry(uuid: "a"), TidyEntry(uuid: "a")], [TidyEntry(uuid: "z")],
                  [TidyEntry(uuid: "d")], [TidyEntry(uuid: "a", sameAs: "d")], []] {
        #expect(!tidy(wrong).ok)
    }
    #expect(asked.count == 2 && written.count == 1)
}

@Test func agentsRenameOnlyAfterAQuestion() {
    var set = VaultItem(uuid: "s", title: "google application", login: "", hasPassword: false)
    set.keyFields = [KeyField(uid: 1, label: "client-id")]
    let all = [set, VaultItem(uuid: "a", title: "n8n:old/KEY", login: "x", hasPassword: true), VaultItem(uuid: "b", title: "n8n.x/api-key", login: "x", hasPassword: true),
               VaultItem(uuid: "p", title: "My Bank", login: "x", hasPassword: true)]
    var asked: [[String]] = [], answer = false, written: [[RenameEntry]] = []
    let service = AgentService(items: { all }, secret: { _, _ in "" }, approve: { _, _, _ in .deny })
    service.approveRename = { list, _ in asked.append(list.map { "\($0.item.title) > \($0.title)" }); return answer }
    service.writeRename = { written.append($0) }
    func rename(_ entries: [(String, String)]) -> AgentResponse {
        var request = AgentRequest(query: "", field: "rename")
        request.rename = entries.map { RenameEntry(uuid: $0.0, title: $0.1) }
        return service.handle(request, from: Caller(pid: 1, chain: []))
    }
    let good = [("s", "google.application"), ("a", "n8n.old/api-key")]
    #expect(!rename(good).ok && asked.isEmpty)
    service.grants.share(reading: .scriptKeys)
    #expect(!rename(good).ok && asked == [["google application > google.application", "n8n:old/KEY > n8n.old/api-key"]] && written.isEmpty)
    answer = true
    #expect(rename(good).ok && written.count == 1)
    // two entries may trade places in one list
    #expect(rename([("a", "n8n.x/api-key"), ("b", "n8n.y/api-key")]).ok && written.count == 2)
    // taken, taken by a field, twice, unknown, out of sight, not a name for a key, nothing
    for wrong in [[("a", "n8n.x/api-key")], [("s", "google.application"), ("a", "google.application/client-id")], [("a", "x/token"), ("b", "x/token")],
                  [("a", "x/token"), ("a", "y/token")], [("z", "x/token")], [("p", "bank/password")], [("a", "Has Spaces")], [("a", "x/token\n")], [("a", "a/b/c")], []] {
        #expect(!rename(wrong).ok)
    }
    #expect(asked.count == 3 && written.count == 2)
}

@Test func agentsChangePicturesOnlyAfterAQuestion() throws {
    var own = work
    own.icon = #"{"fav":"","image":{"file":""},"type":2,"uuid":"mine"}"#
    var asked: [[String]] = [], answer = false, written: [[IconChange]] = []
    let service = AgentService(items: { [github, bank, own] }, secret: { _, _ in "" }, approve: { _, _, _ in .deny })
    service.approveIcons = { changes, _ in asked.append(changes.map(\.item.uuid)); return answer }
    service.writeIcons = { changes, _ in written.append(changes) }
    let shell = Caller(pid: 1, chain: [])
    func set(_ uuids: [String], picture: Int = 0, replace: Bool? = nil) -> AgentResponse {
        var request = AgentRequest(query: "", field: "set_icons")
        request.changes = uuids.map { IconChange(uuid: $0, picture: picture) }
        request.pictures = [Data([1])]
        request.replace = replace
        return service.handle(request, from: shell)
    }
    let listing = AgentRequest(query: "", field: "icons")
    #expect(!service.handle(listing, from: shell).ok)

    // no lasting permission covers it
    service.grants.share(reading: .everything)
    service.grants.add(.shared(.adding))
    #expect(!set(["1"]).ok)
    #expect(asked == [["1"]] && written.isEmpty)
    answer = true
    #expect(set(["1", "3"]).value == "1 changed, 1 kept their own picture")
    #expect(set(["1", "3"], replace: true).ok)
    #expect(written.map { $0.map(\.uuid) } == [["1"], ["1", "3"]])
    #expect(set(["3"]).ok && asked.count == 3)
    #expect(!set(["1", "nobody"]).ok && !set(["1", "1"]).ok && !set(["1"], picture: 1).ok && !set([]).ok)
    #expect(asked.count == 3 && written.count == 2)

    let entries = try JSONSerialization.jsonObject(with: Data(#require(service.handle(listing, from: shell).value).utf8)) as? [[String: Any]]
    #expect(entries?.map { $0["own"] as? Bool } == [false, false, true])
    #expect(entries?.first?["hosts"] as? [String] == ["github.com"])
}

/// The whole way: command, socket, app core, helper, a copy of the test vault.
@Test func repeatedKeysReachTheTrashThroughTheCommand() throws {
    guard let path = ProcessInfo.processInfo.environment["ENPASS_HELPER"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../test")
    for name in ["vault.enpassdb", "vault.json"] {
        try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: root.appendingPathComponent(name))
    }
    let client = HelperClient(executable: URL(fileURLWithPath: path), vaultPath: root.path, backupDirectory: root.appendingPathComponent("backups"))
    try client.unlock(password: "absolutely-No-clue")
    func add(_ title: String, _ value: String) throws -> String {
        try client.save(BrowserService.create(title: title, login: "key", password: value, url: ""))
    }
    let kept = try add("a.b/api-key", "same"), copy = try add("a.b/KEY", "same"), other = try add("c.d/api-key", "other")
    let service = AgentService(items: client.list, secret: { uuid, _ in try client.secret(uuid: uuid) }, approve: { _, _, _ in .deny })
    service.grants.share(reading: .scriptKeys)
    service.approveTidy = { _, _ in true }
    service.writeTidy = client.trash
    let socket = "/tmp/enpass-tidy-\(getpid()).sock"
    let server = AgentServer(path: socket, handler: service.handle)
    try server.start()
    defer { server.stop() }
    func tidy(_ uuid: String, sameAs: String) throws -> Int32 {
        let file = root.appendingPathComponent("tidy.json")
        try JSONEncoder().encode([TidyEntry(uuid: uuid, sameAs: sameAs)]).write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["tidy", file.path]
        process.environment = ["ENPASS_AGENT_SOCKET": socket, "HOME": NSHomeDirectory()]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    #expect(try tidy(other, sameAs: kept) != 0)
    #expect(try tidy(copy, sameAs: kept) == 0)
    #expect(try client.list().filter(\.trashed).map(\.uuid) == [copy])
    try client.rename([RenameEntry(uuid: other, title: "c.d/token")])
    #expect(try client.list().first { $0.uuid == other }?.title == "c.d/token" && client.secret(uuid: other) == "other")
    // back again, several at once, and into a folder
    try client.change(BulkEdit(uuids: [copy], trashed: false))
    let folder = try client.addFolder("Work")
    try client.change(BulkEdit(uuids: [copy, other], favorite: true, addFolder: folder))
    #expect(try client.list().filter { $0.favorite && $0.folders == [folder] }.count == 2)
}

@Test func oneKeyOfASetNeverOpensTheOthers() throws {
    var set = VaultItem(uuid: "g", title: "google", login: "", category: "password")
    set.keyFields = [KeyField(uid: 1, label: "client-id"), KeyField(uid: 2, label: "refresh-token")]
    let own = VaultItem(uuid: "o", title: "Google", login: "me")
    var asked: [String] = [], answer = Approval.deny, records: [AccessRecord] = []
    let service = AgentService(items: { [own, set] }, secret: { uuid, _ in "first-\(uuid)" }, approve: { item, _, _ in asked.append(item.title); return answer })
    service.reveal = { "\($0)-\($1)" }
    service.onAccess = { records.append($0) }
    let codex = Caller(pid: 1, chain: [], identity: AgentIdentity(name: "Codex"), program: "script:/codex")
    func get(_ name: String, _ field: String = "password", login: String? = nil) -> AgentResponse {
        service.handle(AgentRequest(query: name, login: login, field: field), from: codex)
    }
    #expect(!get("google/client-id").ok && asked == ["google/client-id"])
    answer = .alwaysEntry
    #expect(get("google/client-id").value == "g-1")
    answer = .deny
    #expect(get("google/client-id").value == "g-1" && asked.count == 2)
    #expect(!get("google/refresh-token").ok && asked.last == "google/refresh-token")
    #expect(!get("google/other").ok && !get("google/client-id", "totp").ok && !get("google/client-id", login: "x").ok && asked.count == 3)

    // allowing the keys of scripts covers sets, and still not the person's own entry of that name
    service.grants.share(reading: .scriptKeys)
    #expect(get("google/refresh-token", login: "refresh-token").value == "g-2" && get("google/refresh-token", "login").value == "refresh-token")
    #expect(asked.count == 3 && !get("google").ok)
    let names = try #require(get("", "list").value)
    #expect(names.contains("client-id") && !names.contains("Google"))
    #expect(records.contains { $0.title == "google/refresh-token" })
    // the same key is not added again
    service.approveNew = { _, _, _ in true }
    service.write = { _ in "new" }
    #expect(!service.handle(AgentRequest(query: "google/client-id", field: "create", value: "x"), from: codex).ok)
    service.reveal = { _, _ in String(repeating: "k", count: 24) }
    #expect(service.handle(AgentRequest(query: "a/key", field: "create", value: String(repeating: "k", count: 24)), from: codex).error?.contains("google/client-id") == true)
}

/// The whole way: keys are merged by the command and still read by their old names.
@Test func mergedKeysKeepTheirNames() throws {
    guard let path = ProcessInfo.processInfo.environment["ENPASS_HELPER"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../test")
    for name in ["vault.enpassdb", "vault.json"] {
        try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: root.appendingPathComponent(name))
    }
    let client = HelperClient(executable: URL(fileURLWithPath: path), vaultPath: root.path, backupDirectory: root.appendingPathComponent("backups"))
    try client.unlock(password: "absolutely-No-clue")
    // nothing to repair: no write, so no backup either
    #expect(try client.repairPictures() == 0)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("backups").path))
    for key in ["client-id", "refresh-token"] {
        var edit = BrowserService.create(title: "google/\(key)", login: key, password: "value of \(key)", url: "")
        edit.category = "password"
        try client.save(edit)
    }
    let service = AgentService(items: client.list, secret: { uuid, _ in try client.secret(uuid: uuid) }, approve: { _, _, _ in .deny })
    var asked = 0, answer = false
    service.reveal = client.reveal
    service.approveMerge = { list, _ in asked += list.count; return answer }
    service.writeMerge = client.merge
    let socket = "/tmp/enpass-merge-\(getpid()).sock"
    let server = AgentServer(path: socket, handler: service.handle)
    try server.start()
    defer { server.stop() }
    func run(_ arguments: [String], direct: Bool = false) throws -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = (direct ? ["-vault", root.path, "-nonInteractive", "-log", "error"] : []) + arguments
        process.environment = ["ENPASS_AGENT_SOCKET": socket, "HOME": NSHomeDirectory(), "MASTERPW": "absolutely-No-clue", "ENPASS_MASTER_PASSWORD": "absolutely-No-clue"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let printed = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus == 0 ? printed.trimmingCharacters(in: .newlines) : nil
    }
    let file = root.appendingPathComponent("merge.json")
    try Data(#"[{"title":"google","keys":["client-id","refresh-token"]}]"#.utf8).write(to: file)
    #expect(try run(["merge", file.path]) == nil && asked == 0)
    service.grants.share(reading: .scriptKeys)
    #expect(try run(["merge", file.path]) == nil && asked == 1)
    answer = true
    #expect(try run(["merge", file.path]) == "2 keys are now in 1 entries")
    #expect(try client.list().filter(\.trashed).count == 2)
    #expect(try run(["request", "google/refresh-token"]) == "value of refresh-token")
    #expect(try run(["request", "google/client-id"]) == "value of client-id")
    // and without the app
    #expect(try run(["pass", "google/refresh-token"], direct: true) == "value of refresh-token")
    #expect(try run(["-json", "show", "google/client-id"], direct: true)?.contains("value of client-id") == true)
}

/// Pictures go the whole way: command, socket, app core, helper, a copy of the test vault.
@Test func picturesReachTheVaultThroughTheCommand() throws {
    guard let path = ProcessInfo.processInfo.environment["ENPASS_HELPER"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../test")
    for name in ["vault.enpassdb", "vault.json"] {
        try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: root.appendingPathComponent(name))
    }
    let client = HelperClient(executable: URL(fileURLWithPath: path), vaultPath: root.path, backupDirectory: root.appendingPathComponent("backups"))
    try client.unlock(password: "absolutely-No-clue")
    let uuid = try #require(client.list().first?.uuid)
    let service = AgentService(items: client.list, secret: { _, _ in "" }, approve: { _, _, _ in .deny })
    var received = 0
    service.approveIcons = { changes, _ in received = changes.first?.picture.count ?? 0; return true }
    service.writeIcons = client.setIcons
    let socket = "/tmp/enpass-icons-\(getpid()).sock"
    let server = AgentServer(path: socket, handler: service.handle)
    try server.start()
    defer { server.stop() }

    // larger than one read of the socket
    let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data((0..<150_000).map { _ in UInt8.random(in: 0...255) })
    try picture.write(to: root.appendingPathComponent("p.png"))
    let file = root.appendingPathComponent("icons.json")
    try JSONSerialization.data(withJSONObject: [["uuid": uuid, "picture": "p.png"]]).write(to: file)
    let process = Process()
    let errors = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["icons", "set", file.path]
    process.environment = ["ENPASS_AGENT_SOCKET": socket, "HOME": NSHomeDirectory()]
    process.standardError = errors
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    let printed = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    // everything arrives; the test vault has no picture made by Enpass, so nothing is written
    #expect(received == picture.count)
    #expect(process.terminationStatus == 2 && printed.contains("set a picture for one entry in Enpass itself first"))
    client.lock()
}

@Test func vaultFolderIsFoundFromItselfOrAParent() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)").path
    let vault = root + "/Vaults/primary"
    try FileManager.default.createDirectory(atPath: vault, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: root) }

    #expect(VaultLocation.normalize(root) == nil)
    #expect(VaultLocation.check(vault) == .missing)
    FileManager.default.createFile(atPath: vault + "/vault.enpassdb", contents: Data(count: 32))
    FileManager.default.createFile(atPath: vault + "/vault.json", contents: Data("{}".utf8))
    #expect(VaultLocation.normalize(root) == vault)
    #expect(VaultLocation.normalize(vault) == vault)
    #expect(VaultLocation.check(vault) == .ready)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: vault + "/vault.json")
    #expect(VaultLocation.check(vault) == .denied)
    #expect(VaultLocation.resolve(chosen: "/x", home: root) == "/x")
}

@Test func welcomeFollowsWhatIsOnTheMac() throws {
    func step(_ answered: Bool, _ found: Bool, _ readable: Bool, _ unlocked: Bool) -> WelcomeStep {
        .current(answered: answered, found: found, readable: readable, unlocked: unlocked)
    }
    #expect(step(false, false, false, false) == .hello)
    #expect(step(true, false, false, false) == .create)
    // the vault turns up while Enpass is making it
    #expect(step(true, true, false, false) == .access)
    #expect(step(true, true, true, false) == .unlock)
    #expect(step(true, true, true, true) == .extras)
    // no permission is asked for before the question
    #expect(step(false, true, false, false) == .hello)
    // a vault that was read and then moved away is looked for again
    #expect(step(true, false, true, false) == .create)

    let folder = NSTemporaryDirectory() + UUID().uuidString
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    FileManager.default.createFile(atPath: folder + "/vault.enpassdb", contents: Data(count: 32), attributes: [.posixPermissions: 0o000])
    #expect(!VaultLocation.exists(folder)) // half made
    FileManager.default.createFile(atPath: folder + "/vault.json", contents: Data(), attributes: [.posixPermissions: 0o000])
    #expect(VaultLocation.exists(folder))
}

@Test func iconsComeFromLocalFilesAndCannotEscape() {
    var item = VaultItem(uuid: "1", title: "GitHub", login: "", urls: ["https://gist.github.com/x"])
    item.icon = #"{"fav":"../../secret","image":{"file":"../../etc/passwd"},"type":1,"uuid":""}"#
    let none = IconLocator.Favorites([])
    let paths = IconLocator.candidates(for: item, support: "/s", favorites: none)
    #expect(paths.allSatisfy { $0.hasPrefix("/s/") && !$0.contains("..") })
    #expect(paths.contains("/s/icons/item/web/github.com@2x.png"))
    // the generic login picture is skipped in favour of the site's own
    item.icon = ItemKind.of("login").iconJSON
    #expect(!IconLocator.candidates(for: item, support: "/s", favorites: none).contains { $0.contains("misc/login") })
    item.icon = ItemKind.of("note").iconJSON
    #expect(IconLocator.candidates(for: item, support: "/s", favorites: none).first == "/s/icons/item/misc/secure_note@2x.png")
}

@Test func theChosenIconWins() {
    var item = VaultItem(uuid: "1", title: "x", login: "", urls: ["https://github.com"])
    let none = IconLocator.Favorites([]), start = ItemKind.of("login").iconJSON
    func first() -> String? { IconLocator.candidates(for: item, support: "/s", favorites: none).first }
    item.icon = IconLocator.builtIn(start, file: "misc/bank")
    #expect(item.icon == #"{"fav":"","image":{"file":"misc/bank"},"type":4,"uuid":""}"#)
    #expect(first() == "/s/icons/item/misc/bank@2x.png")
    item.icon = IconLocator.website(item.icon, host: "example.org")
    #expect(IconLocator.hosts(for: item) == ["example.org", "github.com"])
    #expect(first() != nil)
    item.icon = IconLocator.own(item.icon, uuid: "p")
    #expect(IconLocator.hasOwnPicture(item))
    item.icon = IconLocator.automatic(item.icon, kind: ItemKind.of("login"))
    #expect(!IconLocator.hasOwnPicture(item) && IconLocator.reference(item.icon)?.type == 1)
    // a vault may hold anything there
    #expect(IconLocator.reference(#"{"type":"x","uuid":"u"}"#)?.uuid == "u")
    #expect(IconLocator.builtInFiles(["web/a.com.png", "misc/bank.png", "misc/bank@2x.png", "misc", "x.png", "misc/readme.txt"]) == ["misc/bank", "web/a.com"])
}

@Test func anyImageBecomesASmallSquare() throws {
    func image(_ width: Int, _ height: Int, _ type: String) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // noise, the hardest to compress
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for index in 0..<(context.bytesPerRow * height) { bytes[index] = index % 4 == 3 ? 255 : UInt8.random(in: 0...255) }
        let out = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(out, type as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(target))
        return out as Data
    }
    func side(_ data: Data) throws -> [Int] {
        let made = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        return [made.width, made.height]
    }
    let wide = try #require(PictureMaker.make(image(900, 300, "public.jpeg")))
    #expect(try wide.png.count <= PictureMaker.limit && side(wide.png) == [256, 256] && !wide.isSmall)
    let noisy = try #require(PictureMaker.make(image(1024, 1024, "public.png")))
    #expect(noisy.png.count <= PictureMaker.limit)
    let small = try #require(PictureMaker.make(image(40, 20, "public.png")))
    #expect(try small.isSmall && side(small.png) == [40, 40])
    #expect(PictureMaker.make(Data("text".utf8)) == nil && PictureMaker.make(Data()) == nil)
}

@Test func savedFaviconsMatchAnyHostOfTheSite() {
    let favorites = IconLocator.Favorites(["login.example.com.vn", "www.shop.vn", "other.org"])
    func first(_ urls: [String], title: String = "x", icon: String = "") -> String? {
        var item = VaultItem(uuid: "1", title: title, login: "", urls: urls)
        item.icon = icon
        return IconLocator.candidates(for: item, support: "/s", favorites: favorites).first { $0.hasPrefix("/s/fav/") }
    }
    #expect(first(["https://accounts.example.com.vn/a"]) == "/s/fav/login.example.com.vn")
    #expect(first(["shop.vn"]) == "/s/fav/www.shop.vn")
    #expect(first([], title: "other.org") == "/s/fav/other.org")
    #expect(first([], icon: #"{"fav":"https://other.org/path"}"#) == "/s/fav/other.org")
    #expect(first(["https://notexample.com.vn"]) == nil)
}

@Test func websitesAreOnlyAskedWhenPublic() {
    for host in ["github.com", "ebank.example.com.vn"] { #expect(WebIcons.isPublic(host)) }
    for host in ["192.168.1.1", "router.local", "nas", "a.lan", "10.0.0.5", "x..com"] { #expect(!WebIcons.isPublic(host)) }
}

@Test func declaredIconsAreReadFromThePage() {
    let html = """
    <link rel="stylesheet" href="/a.css"><link rel="icon" sizes="32x32" href="/i32.png">
    <link href='https://cdn.example.com/touch.png?a=1&amp;b=2' rel='apple-touch-icon'>
    <link rel=mask-icon href=/m.svg><link rel="shortcut icon" href="http://insecure.example.com/x.ico">
    """
    let links = WebIcons.links(in: html, base: URL(string: "https://example.com/")!).map(\.absoluteString)
    #expect(links == ["https://cdn.example.com/touch.png?a=1&b=2", "https://example.com/i32.png"])
}

@Test func generatedPasswordsUseEveryChosenClass() {
    for _ in 0..<50 {
        let password = PasswordGenerator.make(length: 16)
        #expect(password.count == 16)
        #expect(password.contains { $0.isNumber } && password.contains { $0.isUppercase } && password.contains { !$0.isLetter && !$0.isNumber })
    }
    #expect(PasswordGenerator.make(length: 12, digits: false, symbols: false).allSatisfy { $0.isLetter })
}

/// Create, read, change and trash through the real helper, on a copy of the test vault.
@Test(.enabled(if: ProcessInfo.processInfo.environment["ENPASS_HELPER"] != nil))
func editingThroughTheHelper() throws {
    let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENPASS_HELPER"]!)
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../test").standardized
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("edit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let vault = work.appendingPathComponent("vault")
    try FileManager.default.copyItem(at: source, to: vault)

    let client = HelperClient(executable: helper, vaultPath: vault.path, backupDirectory: work.appendingPathComponent("backups"))
    try client.unlock(password: "absolutely-No-clue")
    let id = try client.save(ItemEdit(title: "Ví dụ", note: "dòng 1\ndòng 2", fields: [
        FieldEdit(uid: 10, type: "username", value: "me"),
        FieldEdit(uid: 11, type: "password", value: "một", secret: true),
        FieldEdit(uid: 102, type: "totp", value: "JBSWY3DPEHPK3PXP", secret: true),
    ]))
    var detail = try client.detail(uuid: id)
    #expect(detail.note == "dòng 1\ndòng 2" && detail.item.login == "me" && detail.item.hasTOTP)
    #expect(detail.fields.first { $0.uid == 11 }?.value == "")
    #expect(try client.oneTimeCode(uuid: id).code.count == 6)

    try client.save(ItemEdit(uuid: id, revision: detail.item.revision, title: "Ví dụ 2", note: detail.note,
                             fields: [FieldEdit(uid: 11, type: "password", value: "hai", secret: true)]))
    detail = try client.detail(uuid: id)
    #expect(try client.secret(uuid: id) == "hai" && detail.item.title == "Ví dụ 2")
    #expect(try client.history(uuid: id, field: 11).map(\.value) == ["một"])

    try client.setTrashed(uuid: id, true)
    #expect(try client.list().first { $0.uuid == id }?.trashed == true)
    try client.purge(uuid: id)
    #expect(try client.list().contains { $0.uuid == id } == false)
    let backups = try FileManager.default.contentsOfDirectory(atPath: work.appendingPathComponent("backups").path)
    #expect(backups.count == 4)
}

@Test func sortsByNameDateAndUse() {
    var old = VaultItem(uuid: "1", title: "Đà Lạt", login: "")
    var new = VaultItem(uuid: "2", title: "anh", login: "", usageCount: 3)
    let middle = VaultItem(uuid: "3", title: "Em", login: "")
    old.createdAt = 100
    new.createdAt = 200
    old.revision = 900
    let items = [middle, old, new]
    #expect(ItemSort.name.sorted(items).map(\.uuid) == ["2", "1", "3"])
    #expect(ItemSort.name.sorted(items, reversed: true).map(\.uuid) == ["3", "1", "2"])
    #expect(ItemSort.created.sorted(items).map(\.uuid) == ["2", "1", "3"])
    #expect(ItemSort.modified.sorted(items).first?.uuid == "1")
    #expect(ItemSort.mostUsed.sorted(items).first?.uuid == "2")
}

@Test func entriesThatTieGoNewestFirst() {
    // new pictures give many entries the same date; the names must not decide then
    func entry(_ uuid: String, _ title: String, created: Int64, modified: Int64, used: Int64 = 0) -> VaultItem {
        var item = VaultItem(uuid: uuid, title: title, login: "", lastUsed: used)
        item.createdAt = created
        item.revision = modified
        return item
    }
    let items = [entry("old", "A", created: 100, modified: 500, used: 300), entry("newer", "B", created: 200, modified: 500),
                 entry("new", "C", created: 600, modified: 600)]
    #expect(ItemSort.modified.sorted(items).map(\.uuid) == ["new", "newer", "old"])
    #expect(ItemSort.modified.sorted(items, reversed: true).map(\.uuid) == ["old", "newer", "new"])
    #expect(ItemSort.mostUsed.sorted(items).map(\.uuid) == ["new", "newer", "old"])
    // just made comes before used long ago
    #expect(ItemSort.lastUsed.sorted(items).map(\.uuid) == ["new", "old", "newer"])
}

@Test func searchKeepsTheChosenOrder() {
    var items = ["Key một", "Key hai", "Zeta"].enumerated().map { VaultItem(uuid: "\($0)", title: $1, login: "") }
    for (index, date) in [100, 200, 300].enumerated() { items[index].revision = Int64(date) }
    items[2].keywords = "key"
    let index = SearchIndex(items)
    #expect(index.find(query: "key", sort: .modified, reversed: false) { _ in true }.map(\.uuid) == ["1", "0", "2"])
    #expect(index.find(query: "key", sort: .modified, reversed: true) { _ in true }.map(\.uuid) == ["0", "1", "2"])
    #expect(index.find(query: "key", sort: .modified, reversed: false) { $0.uuid != "1" }.map(\.uuid) == ["0", "2"])
}

@Test func usageIsKeptAcrossLaunchesAndAddedToTheVaultCount() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = UsageLog(directory: folder)
    log.record("1", at: Date(timeIntervalSince1970: 500))
    log.record("1", at: Date(timeIntervalSince1970: 600))
    let used = UsageLog(directory: folder).apply(to: [VaultItem(uuid: "1", title: "A", login: "", usageCount: 5, lastUsed: 100)])
    #expect(used[0].usageCount == 7)
    #expect(used[0].lastUsed == 600)
    #expect(ItemSort.lastUsed.sorted(used).count == 1)
}

@Test func searchReadsNotesAndFoldersButRanksNamesFirst() {
    var noted = VaultItem(uuid: "1", title: "Zeta", login: "")
    noted.keywords = "API key cho home-lab"
    let named = VaultItem(uuid: "2", title: "Openroute Key", login: "")
    let other = VaultItem(uuid: "3", title: "Alpha Token", login: "")
    let found = Matching.rank([noted, other, named], query: "key", context: FrontContext())
    #expect(found.map(\.id) == ["2", "1"])
    #expect(Matching.rank([noted, other], query: "home zeta", context: FrontContext()).map(\.id) == ["1"])
}

@Test func agentIsNamedFromTheProcessChain() {
    let chain = [
        ProcessFacts(path: "/Applications/X.app/Contents/MacOS/enpass-helper"),
        ProcessFacts(path: "/bin/zsh", args: ["/bin/zsh", "-c", "enpass-agent request x"]),
        ProcessFacts(path: "/Users/me/.local/share/claude/versions/2.1.355", args: ["claude", "--verbose"]),
        ProcessFacts(path: "/usr/local/bin/node", args: ["Clisbot Daemon "]),
    ]
    let claude = AgentIdentity.identify(chain)
    #expect(claude.identity.name == "Claude Code")
    #expect(claude.identity.via == "Clisbot")
    #expect(claude.index == 2)

    let codex = [chain[0], ProcessFacts(path: "/usr/local/bin/node", args: ["node", "/opt/lib/bin/codex.js"])]
    #expect(AgentIdentity.identify(codex).identity.name == "Codex")
    let script = [chain[0], chain[1], ProcessFacts(path: "/usr/bin/python3", args: ["python3", "/tmp/deploy.py"])]
    #expect(AgentIdentity.identify(script).identity.name == "deploy.py")
    #expect(AgentIdentity.identify([chain[0], chain[1]]).identity.name == "Shell")
}

@Test func everyRequestIsLoggedAndAGrantCoversTheAgentEverywhere() throws {
    var asked = 0
    var records: [AccessRecord] = []
    let other = VaultItem(uuid: "9", title: "Other", login: "")
    let service = AgentService(items: { [github, other] }, secret: { _, _ in "s3cret-value" },
                               approve: { _, _, _ in asked += 1; return .alwaysAll })
    service.onAccess = { records.append($0) }
    let one = Caller(pid: 1, chain: ["/bin/a"], identity: AgentIdentity(name: "Claude Code", project: "/one"), program: "team:X:claude")
    let two = Caller(pid: 2, chain: ["/bin/b"], identity: AgentIdentity(name: "Claude Code", project: "/two"), program: "team:X:claude")
    _ = service.handle(AgentRequest(query: github.title, field: "password"), from: one)
    _ = service.handle(AgentRequest(query: other.title, field: "password"), from: one)
    _ = service.handle(AgentRequest(query: github.title, field: "password"), from: two)
    _ = service.handle(AgentRequest(query: "nothing", field: "password"), from: one)

    #expect(asked == 1)
    #expect(records.map(\.outcome) == [.approved, .reused, .reused, .noMatch])
    #expect(service.grants.all.map(\.entry) == [nil])

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = AccessLog(directory: folder, limit: 3)
    records.forEach(log.add)
    #expect(AccessLog(directory: folder).records.count == 3)
    #expect(!(try String(contentsOf: folder.appendingPathComponent("access.json"), encoding: .utf8)).contains("s3cret-value"))
    let summaries = AccessLog.summarize(records)
    #expect(summaries.map(\.project).sorted() == ["/one", "/two"])
    #expect(summaries.map(\.total).reduce(0, +) == 4)
    #expect(summaries.map(\.allowed).reduce(0, +) == 3)
}

@Test func grantsSurviveARestartButNotTampering() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("grants-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    var locked = false
    let seal: (Data) throws -> String = { data in
        if locked { throw HelperError("locked") }
        return "vault-key:" + data.base64EncodedString()
    }
    let store = GrantStore(file: file, seal: seal)
    store.add(Grant(agent: "Codex", program: "script:/codex", entry: nil, title: ""))
    store.add(Grant(agent: "Shell", program: "", entry: nil, title: ""))

    let restarted = GrantStore(file: file, seal: seal)
    #expect(restarted.all.isEmpty)
    restarted.load()
    #expect(restarted.all.map(\.agent) == ["Codex"])

    let forged = GrantStore(file: file, seal: { _ in "another key" })
    forged.load()
    #expect(forged.all.isEmpty)

    // revoking while locked sticks
    locked = true
    restarted.revoke(restarted.all[0].id)
    locked = false
    restarted.load()
    #expect(restarted.all.isEmpty)
    let again = GrantStore(file: file, seal: seal)
    again.load()
    #expect(again.all.isEmpty)
}

/// Uses the real helper to seal.
@Test(.enabled(if: ProcessInfo.processInfo.environment["ENPASS_HELPER"] != nil))
func helperSealsOnlyWhenUnlocked() throws {
    let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENPASS_HELPER"]!)
    let vault = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../test").standardized.path
    let client = HelperClient(executable: helper, vaultPath: vault)
    #expect(throws: (any Error).self) { try client.seal(Data("x".utf8)) }
    try client.unlock(password: "absolutely-No-clue")
    let first = try client.seal(Data("x".utf8))
    #expect(first.count == 64)
    #expect(try client.seal(Data("x".utf8)) == first)
    #expect(try client.seal(Data("y".utf8)) != first)
    client.lock()
}

@Test func keptSearchTextFollowsChangedEntries() {
    let index = SearchIndex([github, bank])
    var renamed = github
    renamed.title = "Codeberg"
    var used = bank
    used.usageCount = 99
    let next = SearchIndex([renamed, used, work], reusing: index)
    let none = FrontContext()
    #expect(next.rank(query: "codeberg", context: none, limit: 5).map(\.item) == [renamed])
    #expect(next.rank(query: "ngan dong", context: none, limit: 5).first?.item.usageCount == 99)
    #expect(next.rank(query: "github", context: none, limit: 5) { $0.uuid != "3" }.map(\.id) == ["1"])
    #expect(next.rank(query: "", context: none, limit: .max) == Matching.rank([renamed, used, work], query: "", context: none, limit: 10))
}

private func keys(_ code: Int, _ modifiers: Int, _ key: String = "") -> KeyCombo { KeyCombo(keyCode: code, modifiers: modifiers, key: key) }

@Test func standardShortcutsAreValidAndLabelled() {
    let shortcuts = Shortcuts()
    for action in ShortcutAction.allCases { #expect(shortcuts.problem(with: action.standard, for: action) == nil) }
    #expect(ShortcutAction.allCases.map { shortcuts[$0].label } == ["⌥⌘\\", "↩", "⌘↩", "⌥↩", "⌘T", "⌘C", "⇧⌘C", "⌘E"])
    #expect(keys(96, 0).label == "F5" && keys(96, 0).menuKey == "\u{F708}")
}

@Test func panelKeysFollowChangedShortcuts() throws {
    var shortcuts = Shortcuts()
    #expect(shortcuts.panelAction(for: keys(76, KeyCombo.command)) == .fillBoth) // keypad Enter
    #expect(shortcuts.panelAction(for: keys(8, KeyCombo.control, "c")) == .copyPassword)
    #expect(shortcuts.panelAction(for: ShortcutAction.openPanel.standard) == nil)
    shortcuts[.copyPassword] = keys(35, KeyCombo.command, "p")
    #expect(shortcuts.panelAction(for: keys(35, KeyCombo.command)) == .copyPassword)
    #expect(shortcuts.panelAction(for: keys(8, KeyCombo.command, "c")) == nil)
    #expect(shortcuts.panelAction(for: keys(8, KeyCombo.control, "c")) == nil)

    let saved = try JSONEncoder().encode(shortcuts.changed)
    #expect(Shortcuts(changed: try JSONDecoder().decode([String: KeyCombo].self, from: saved)) == shortcuts)
    shortcuts[.copyPassword] = ShortcutAction.copyPassword.standard
    #expect(shortcuts.changed.isEmpty)
}

@Test func unusableShortcutsAreRefused() {
    var shortcuts = Shortcuts()
    #expect(shortcuts.problem(with: keys(17, KeyCombo.command, "t"), for: .edit)?.contains("Điền mã OTP") == true)
    #expect(shortcuts.problem(with: keys(9, KeyCombo.command, "v"), for: .edit) != nil)
    #expect(shortcuts.problem(with: keys(8, KeyCombo.command, "c"), for: .openPanel) != nil)
    #expect(shortcuts.problem(with: keys(0, KeyCombo.option, "a"), for: .fillCode) != nil)
    #expect(shortcuts.problem(with: keys(36, KeyCombo.shift), for: .edit) != nil)
    #expect(shortcuts.problem(with: keys(36, KeyCombo.shift), for: .fillCode) == nil)
    // a key that was given up is free for another action
    shortcuts[.fillCode] = keys(36, KeyCombo.shift)
    #expect(shortcuts.problem(with: keys(17, KeyCombo.command, "t"), for: .edit) == nil)
}

@Test func secretsOnlyGoToTheSavedSite() {
    func match(_ page: String, _ saved: String) -> SiteMatch? { SiteMatch.of(page: page, saved: saved) }
    #expect(match("https://github.com/login", "github.com") == .exact)
    #expect(match("https://login.example.com/", "https://example.com") == .exact)
    #expect(match("https://mail.example.com/", "https://accounts.example.com") == .related)
    #expect(match("https://example.com/", "https://accounts.example.com") == .related)
    #expect(match("https://ebank.abcbank.com.vn/", "abcbank.com.vn") == .exact)
    for (page, saved) in [
        ("https://github.com.evil.example/", "github.com"), ("https://notgithub.com/", "github.com"),
        ("https://evil.github.io/", "https://me.github.io"), ("https://evil.github.io/", "github.io"),
        ("https://evil.com.vn/", "bank.com.vn"), ("https://evil.co.uk/", "bank.co.uk"), ("https://evil.com.vn/", "com.vn"),
        ("https://b.s3.amazonaws.com/", "https://a.s3.amazonaws.com"), ("https://10.0.0.2/", "https://10.0.0.1"),
        ("http://github.com/", "https://github.com"), ("http://github.com/", "github.com"),
        ("http://sub.router.lan/", "http://router.lan"), ("javascript:alert(1)", "github.com"), ("https://github.com@evil.example/", "github.com"),
    ] { #expect(match(page, saved) == nil, "\(page) \(saved)") }
    #expect(match("http://router.lan/", "http://router.lan") == .exact)
    #expect(match("http://localhost:3000/", "localhost") == .exact)
}

@Test func browsersNeedPermissionAndGetOnlyWhatWasAsked() {
    var open = false, answers = [false, true], asked = 0, filled: [[String]] = []
    let grants = GrantStore()
    let entry = VaultItem(uuid: "1", title: "GitHub", login: "me", urls: ["https://github.com"], hasTOTP: true)
    let service = BrowserService(unlocked: { open }, items: { [entry, bank] }, secret: { "\($1) of \($0)" },
                                 approve: { _ in asked += 1; return answers.removeFirst() }, grants: grants)
    service.onFill = { _, fields, _ in filled.append(fields) }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    let page = "https://github.com/login"
    let list = BrowserRequest(action: "list", url: page)
    #expect(service.handle(list, from: chrome).code == "locked" && asked == 0)
    open = true
    // a page getting the focus never brings up the question
    let passive = BrowserRequest(action: "list", url: page, passive: true)
    #expect(service.handle(passive, from: chrome).code == "unapproved" && asked == 0)
    #expect(service.handle(list, from: chrome).code == "denied")
    #expect(service.handle(list, from: chrome).items?.map(\.uuid) == ["1"])
    let reply = service.handle(BrowserRequest(action: "fill", url: page, uuid: "1", fields: ["login", "password"]), from: chrome)
    #expect(reply.login == "me" && reply.password == "password of 1" && reply.totp == nil && filled == [["login", "password"]])
    #expect(service.handle(BrowserRequest(action: "fill", url: page, uuid: "2", fields: ["password"]), from: chrome).code == "no_match")
    var copied: [String] = []
    service.onCopy = { item, field, _ in copied.append(item.uuid + field) }
    let copy = service.handle(BrowserRequest(action: "copy", url: page, uuid: "1", fields: ["password"]), from: chrome)
    #expect(copy.ok && copy.password == nil && copied == ["1password"])
    #expect(service.handle(BrowserRequest(action: "copy", url: page, uuid: "2", fields: ["password"]), from: chrome).code == "no_match" && copied.count == 1)
    #expect(asked == 2)
    #expect(service.handle(passive, from: chrome).items?.first?.code == true)
    service.onHello = { peer, version in peer.name + version }
    #expect(service.handle(BrowserRequest(action: "hello", version: "1"), from: chrome).version == "Google Chrome1")
    // the permission is for filling only, and only for that program
    #expect(!grants.allows(agent: "Trình duyệt Google Chrome", program: chrome.program, entry: "1"))
    answers = [false]
    #expect(service.handle(list, from: BrowserPeer(name: "Google Chrome", program: "path:/tmp/fake")).code == "denied")
}

@Test func typingTheCodeFromTheAppConnectsABrowser() throws {
    var open = false
    var codes: [String?] = []
    var paired: [String] = []
    let grants = GrantStore()
    let service = BrowserService(unlocked: { open }, items: { [github] }, secret: { _, _ in "s" }, approve: { _ in Issue.record("asked in a dialog"); return false }, grants: grants)
    service.onPairing = { codes.append($1) }
    service.onPaired = { paired.append($0.name) }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    let start = Date()
    func pair(_ pin: String? = nil, from peer: BrowserPeer? = nil, after seconds: TimeInterval = 0) -> BrowserReply {
        var request = BrowserRequest(action: "pair")
        request.pin = pin
        return service.handle(request, from: peer ?? chrome, now: start.addingTimeInterval(seconds))
    }
    func isConnected(_ peer: BrowserPeer) -> Bool {
        service.handle(BrowserRequest(action: "list", url: "https://connect.invalid/", passive: true), from: peer).ok
    }
    func wrong(_ code: String) -> String { code == "000000" ? "000001" : "000000" }
    #expect(pair().code == "locked" && codes.isEmpty)
    open = true
    #expect(pair("000000").code == "expired_code") // none was asked for

    let reply = pair()
    let first = try #require(codes.last ?? nil)
    #expect(first.count == 6 && reply.state == "code")
    #expect(!String(decoding: try JSONEncoder().encode(reply), as: UTF8.self).contains(first)) // only the screen shows it
    // another program, too late, cancelled in the app
    #expect(pair(first, from: BrowserPeer(name: "Google Chrome", program: "path:/tmp/fake")).code == "expired_code")
    #expect(pair(first, after: 121).code == "expired_code")
    service.cancelPairing()
    #expect(pair(first).code == "expired_code" && !isConnected(chrome))

    // guessing ends the code, also for the right one
    _ = pair()
    let guessed = try #require(codes.last ?? nil)
    for _ in 1...4 { #expect(pair(wrong(guessed)).code == "wrong_code") }
    #expect(pair(wrong(guessed)).code == "expired_code" && codes.last == .some(nil))
    #expect(pair(guessed).code == "expired_code" && !isConnected(chrome))

    _ = pair()
    let last = try #require(codes.last ?? nil)
    #expect(pair(last).ok && codes.last == .some(nil) && paired == ["Google Chrome"] && isConnected(chrome))
    #expect(!isConnected(BrowserPeer(name: "Google Chrome", program: "path:/tmp/fake")))
    let shown = codes.count
    #expect(pair().state == nil && codes.count == shown) // connected already: no code
}

@Test func passkeysBelongToTheSiteInTheAddressBar() {
    func site(_ asked: String?, _ page: String) -> String? { WebPasskey.site(asked, page: page) }
    #expect(site(nil, "https://login.example.com/") == "login.example.com")
    #expect(site("example.com", "https://login.example.com/") == "example.com")
    #expect(site("b.example.com", "https://a.b.example.com/") == "b.example.com")
    #expect(site("localhost", "http://localhost:8080/") == "localhost")
    // another site, a part of it, a suffix many share, no secure connection, an address
    for (asked, page) in [("example.com", "https://notexample.com/"), ("login.example.com", "https://example.com/"), ("com", "https://example.com/"),
                          ("co.uk", "https://evil.co.uk/"), ("com.vn", "https://shop.com.vn/"), ("github.io", "https://me.github.io/"),
                          ("example.com", "http://example.com/"), ("1.1", "https://1.1.1.1/"), ("", "https://example.com/")] {
        #expect(site(asked, page) == nil, "\(asked) on \(page)")
    }
    let data = WebPasskey.clientData("webauthn.get", challenge: "AAECAwQFBgcICQoLDA0ODw", page: "https://a.example:8443/x?token=1")
    #expect(data == Data(#"{"type":"webauthn.get","challenge":"AAECAwQFBgcICQoLDA0ODw","origin":"https://a.example:8443","crossOrigin":false}"#.utf8))
    #expect(WebPasskey.clientData("webauthn.get", challenge: #"","origin":"x"#, page: "https://a.example/") == nil)
}

@Test func everyPasskeyIsAskedFor() throws {
    let mine = PasskeyMatch(uuid: "p1", item: "1", title: "GitHub", user: "me", credential: "AAAA")
    var signed: [PasskeyRequest] = [], made: [PasskeyRequest] = []
    var choice = PasskeyChoice.use(0), asked = 0, verified = 0
    let grants = GrantStore()
    let service = BrowserService(unlocked: { true }, items: { [github] }, secret: { _, _ in "s" }, approve: { _ in true }, grants: grants)
    service.passkeys = { $0 == "github.com" ? [mine] : [] }
    service.askPasskey = { _, _ in asked += 1; return choice }
    service.verifyUser = { _ in verified += 1; return true }
    service.confirmWrite = { true }
    let result = PasskeyResult(item: "1", credential: Data([1]), authenticatorData: Data([2]))
    service.signPasskey = { signed.append($0); return result }
    service.createPasskey = { made.append($0); return result }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    func ask(_ action: String, page: String = "https://github.com/", known: [String]? = nil, verify: String? = nil) -> BrowserReply {
        var request = BrowserRequest(action: action, url: page)
        request.passkey = PasskeyOptions(site: "github.com", siteName: "Git\nHub", challenge: "AAECAwQFBgcICQoLDA0ODw", userHandle: "AQID", userName: "me",
                                         credentials: known, verify: verify)
        return service.handle(request, from: chrome)
    }
    #expect(ask("passkey_get").code == "unapproved" && asked == 0)
    _ = service.handle(BrowserRequest(action: "list", url: "https://github.com/"), from: chrome) // allows the browser

    #expect(ask("passkey_get").ok && asked == 1 && signed.last?.uuid == "p1" && signed.last?.verified == true && verified == 0)
    #expect(ask("passkey_get", verify: "discouraged").ok && signed.last?.verified == false)
    // the vault is open: no password of the Mac on top of the question
    #expect(ask("passkey_get", verify: "required").ok && signed.last?.verified == true && verified == 0 && asked == 3)
    #expect(ask("passkey_get", known: ["BBBB"]).code == "none" && asked == 3) // nothing to show, nothing told
    #expect(ask("passkey_get", page: "https://evil.example/").code == "unsupported" && asked == 3)
    #expect(ask("passkey_create").ok && made.last?.item == "1" && made.last?.siteName == "GitHub" && made.last?.userHandle == Data([1, 2, 3]))
    choice = .use(nil)
    #expect(ask("passkey_create").ok && made.last?.item == "" && made.last?.url == "https://github.com")
    #expect(ask("passkey_create", known: ["AAAA"]).code == "exists" && made.count == 2)
    choice = .elsewhere
    #expect(ask("passkey_create").code == "elsewhere" && ask("passkey_get").code == "elsewhere")
    choice = .cancel
    #expect(ask("passkey_create").code == "cancelled" && ask("passkey_get").code == "cancelled")
    choice = .use(0)
    service.canVerifyEasily = { true }
    service.verifyUser = { _ in verified += 1; return false }
    #expect(ask("passkey_create", verify: "required").code == "cancelled" && verified == 1)
    service.canVerifyEasily = { false }
    // the browser gave up while the question was open
    var request = BrowserRequest(action: "passkey_create", url: "https://github.com/")
    request.passkey = PasskeyOptions(challenge: "AAECAwQFBgcICQoLDA0ODw", userHandle: "AQID", userName: "me")
    var clock = [Date(), Date().addingTimeInterval(115)]
    #expect(service.passkey(request, from: chrome, now: { clock.removeFirst() }).code == "error")
    #expect(made.count == 2 && signed.count == 3)
}

@Test func websitesChangePasskeysOnlyWhenAgreed() {
    let old = PasskeyMatch(uuid: "p1", item: "1", title: "GitHub", user: "me", credential: "AAAA", userHandle: "AQID")
    let current = PasskeyMatch(uuid: "p2", item: "1", title: "GitHub", user: "me", credential: "BBBB", userHandle: "AQID")
    let other = PasskeyMatch(uuid: "p3", item: "2", title: "Work", user: "work", credential: "CCCC", userHandle: "BAUG")
    var stored = [old, current, other], questions: [PasskeyQuestion] = [], removed: [[String]] = [], renamed: [String] = []
    var choice = PasskeyChoice.cancel, mayWrite = true
    func service() -> BrowserService {
        let service = BrowserService(unlocked: { true }, items: { [github] }, secret: { _, _ in "s" }, approve: { _ in true }, grants: GrantStore())
        service.passkeys = { $0 == "github.com" ? stored : [] }
        service.askPasskey = { question, _ in questions.append(question); return choice }
        service.confirmWrite = { mayWrite }
        service.removePasskeys = { uuids in removed.append(uuids); stored.removeAll { uuids.contains($0.uuid) } }
        service.renamePasskey = { renamed.append("\($0) \($1)") }
        return service
    }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    var browser = service()
    func tell(_ action: String, page: String = "https://github.com/", handle: String? = nil, known: [String]? = nil, user: String? = nil, display: String? = nil) -> BrowserReply {
        var request = BrowserRequest(action: action, url: page)
        request.passkey = PasskeyOptions(site: "github.com", challenge: "", userHandle: handle, userName: user, displayName: display, credentials: known)
        return browser.handle(request, from: chrome)
    }
    func allow() { _ = browser.handle(BrowserRequest(action: "list", url: "https://github.com/"), from: chrome) }
    #expect(tell("passkey_unknown", known: ["AAAA"]).code == "unapproved")
    allow()

    // nothing to do, another site, or not readable: no question, and the same answer
    #expect(tell("passkey_unknown", known: ["DDDD"]).ok && tell("passkey_unknown", page: "https://evil.example/", known: ["AAAA"]).ok)
    #expect(tell("passkey_accepted", handle: "AQID", known: ["AAAA", "BBBB"]).ok && tell("passkey_accepted", handle: "AQID", known: ["AAAA", "?"]).ok)
    #expect(tell("passkey_accepted", handle: "AQID").ok && tell("passkey_accepted", known: []).ok)
    #expect(tell("passkey_renamed", handle: "AQID", user: "new", display: "me").ok)
    #expect(questions.isEmpty)

    // refused once is not asked again
    #expect(tell("passkey_unknown", known: ["AAAA"]).ok && tell("passkey_unknown", known: ["AAAA"]).ok && tell("passkey_accepted", handle: "AQID", known: ["BBBB"]).ok)
    #expect(questions.count == 1 && removed.isEmpty)

    browser = service()
    allow()
    choice = .use(nil)
    mayWrite = false
    #expect(tell("passkey_unknown", known: ["AAAA"]).ok && removed.isEmpty)

    browser = service()
    allow()
    mayWrite = true
    questions = []
    #expect(tell("passkey_accepted", handle: "AQID", known: ["BBBB"]).ok && removed == [["p1"]]) // not another account's
    guard case .gone("github.com", let gone)? = questions.last else { Issue.record("not asked"); return }
    #expect(gone == [old])
    #expect(tell("passkey_renamed", handle: "AQID", user: "new\nname").ok && renamed == ["p2 newname"])
}

@Test func embeddedPasskeysTellWhereTheyAre() throws {
    let mine = PasskeyMatch(uuid: "p1", item: "1", title: "Bank", user: "me", credential: "AAAA")
    var questions: [PasskeyQuestion] = []
    let service = BrowserService(unlocked: { true }, items: { [] }, secret: { _, _ in "s" }, approve: { _ in true }, grants: GrantStore())
    service.passkeys = { $0 == "bank.example" ? [mine] : [] }
    service.askPasskey = { question, _ in questions.append(question); return .use(0) }
    service.signPasskey = { _ in PasskeyResult(item: "1", credential: Data([1]), authenticatorData: Data([2])) }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    _ = service.handle(BrowserRequest(action: "list", url: "https://bank.example/"), from: chrome)
    func ask(_ action: String, top: String?, page: String = "https://bank.example/") -> BrowserReply {
        var request = BrowserRequest(action: action, url: page)
        request.top = top
        request.passkey = PasskeyOptions(site: "bank.example", challenge: "AAECAwQFBgcICQoLDA0ODw", verify: "discouraged")
        return service.handle(request, from: chrome)
    }
    func clientData(_ reply: BrowserReply) -> String { reply.passkey.flatMap { WebPasskey.decode($0.clientData) }.map { String(decoding: $0, as: UTF8.self) } ?? "" }
    let inside = ask("passkey_embedded_get", top: "https://shop.example/cart?token=1")
    #expect(clientData(inside) == #"{"type":"webauthn.get","challenge":"AAECAwQFBgcICQoLDA0ODw","origin":"https://bank.example","crossOrigin":true,"topOrigin":"https://shop.example"}"#)
    guard case .signIn("bank.example", [mine], within: "shop.example")? = questions.last else { Issue.record("not told"); return }
    #expect(clientData(ask("passkey_get", top: nil)).hasSuffix(#""crossOrigin":false}"#))
    // one without the other is a mistake, and the page around cannot speak for the frame
    #expect(ask("passkey_embedded_get", top: nil).code == "unsupported" && ask("passkey_get", top: "https://shop.example").code == "unsupported")
    #expect(ask("passkey_embedded_get", top: "https://bank.example", page: "https://shop.example/").code == "unsupported")
    #expect(questions.count == 2)
}

@Test func passkeyChosenInTheMenuIsConfirmedOnce() {
    let mine = PasskeyMatch(uuid: "p1", item: "1", title: "GitHub", user: "me", credential: "AAAA", createdAt: 5)
    let other = PasskeyMatch(uuid: "p2", item: "2", title: "Work", user: "work", credential: "BBBB")
    var asked = 0, verified = 0, signed: [String] = [], choice = PasskeyChoice.use(0)
    let service = BrowserService(unlocked: { true }, items: { [github] }, secret: { _, _ in "s" }, approve: { _ in true }, grants: GrantStore())
    service.passkeys = { $0 == "github.com" ? [mine, other] : [] }
    service.askPasskey = { _, _ in asked += 1; return choice }
    service.verifyUser = { _ in verified += 1; return true }
    service.signPasskey = { signed.append($0.uuid); return PasskeyResult(item: "1", credential: Data([1]), authenticatorData: Data([2])) }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    func ask(_ action: String, page: String = "https://github.com/", uuid: String? = nil, known: [String]? = nil, verify: String? = nil) -> BrowserReply {
        var request = BrowserRequest(action: action, url: page, uuid: uuid)
        request.passkey = PasskeyOptions(site: "github.com", challenge: "AAECAwQFBgcICQoLDA0ODw", credentials: known, verify: verify)
        return service.handle(request, from: chrome)
    }
    #expect(ask("passkey_list").code == "unapproved")
    _ = service.handle(BrowserRequest(action: "list", url: "https://github.com/"), from: chrome)
    #expect(ask("passkey_list").passkeys == [.init(uuid: "p1", title: "GitHub", user: "me", host: "github.com", created: 5),
                                             .init(uuid: "p2", title: "Work", user: "work", host: "github.com", created: 0)])
    #expect(ask("passkey_list", known: ["BBBB"]).passkeys?.map(\.uuid) == ["p2"] && ask("passkey_list", page: "https://evil.example/").passkeys == [])
    #expect(asked == 0)

    // a touch is the one confirmation; without Touch ID it is the question
    service.canVerifyEasily = { true }
    #expect(ask("passkey_get", uuid: "p2", verify: "required").ok && asked == 0 && verified == 1)
    service.canVerifyEasily = { false }
    #expect(ask("passkey_get", uuid: "p1", verify: "required").ok && asked == 1 && verified == 1 && signed == ["p2", "p1"])
    #expect(ask("passkey_get", uuid: "p1", known: ["BBBB"]).code == "none" && ask("passkey_get", uuid: "zz").code == "none")
    choice = .cancel
    #expect(ask("passkey_get", uuid: "p1").code == "cancelled" && signed.count == 2)
}

@Test func partnersAreEntriesOfTheSameSite() {
    func item(_ id: String, _ title: String, _ login: String, _ url: String, password: Bool = true, passkey: Bool = false, trashed: Bool = false) -> VaultItem {
        VaultItem(uuid: id, title: title, login: login, urls: url.isEmpty ? [] : [url], trashed: trashed, hasPassword: password, hasPasskey: passkey)
    }
    let lone = item("k", "github.com", "me", "https://github.com", password: false, passkey: true)
    let mine = item("p", "GitHub", "me", "https://www.github.com/login"), work = item("w", "A GitHub", "work", "github.com")
    let all = [item("x", "Other", "me", "https://other.example"), work, lone, mine,
               item("t", "GitHub", "me", "https://github.com", trashed: true), item("n", "GITHUB.com", "", "")]
    #expect(lone.partners(in: all).map(\.uuid) == ["p", "w", "n"])
    #expect(item("e", "Nothing", "", "").partners(in: all).isEmpty)
    #expect(VaultItem.staying(lone, mine).0 == mine && VaultItem.staying(mine, lone).0 == mine)
}

/// App, helper and a copy of the test vault.
@Test func mergingGoesThroughTheHelper() throws {
    guard let path = ProcessInfo.processInfo.environment["ENPASS_HELPER"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("merge-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../test")
    for name in ["vault.enpassdb", "vault.json"] {
        try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: root.appendingPathComponent(name))
    }
    let client = HelperClient(executable: URL(fileURLWithPath: path), vaultPath: root.path, backupDirectory: root.appendingPathComponent("backups"))
    try client.unlock(password: "absolutely-No-clue")
    let kept = try client.save(BrowserService.create(title: "Kept", login: "me", password: "one", url: "https://a.example"))
    let gone = try client.save(BrowserService.create(title: "Gone", login: "me", password: "two", url: "https://a.example"))
    try client.merge(gone, into: kept)
    let items = try client.list()
    #expect(items.first { $0.uuid == gone }?.trashed == true && items.first { $0.uuid == kept }?.trashed == false)
    #expect(try client.secret(uuid: kept) == "one")
    #expect(try client.detail(uuid: kept).fields.filter { $0.type == "password" && $0.hasValue }.count == 2)
    #expect(throws: (any Error).self) { try client.merge(gone, into: kept) }
}

@Test func googleIsAlwaysVerified() {
    let mine = PasskeyMatch(uuid: "p1", item: "1", title: "Google", user: "me", credential: "AAAA")
    var signed: [PasskeyRequest] = []
    let service = BrowserService(unlocked: { true }, items: { [] }, secret: { _, _ in "s" }, approve: { _ in true }, grants: GrantStore())
    service.passkeys = { _ in [mine] }
    service.askPasskey = { _, _ in .use(0) }
    service.verifyUser = { _ in true }
    service.signPasskey = { signed.append($0); return PasskeyResult(item: "1", credential: Data([1]), authenticatorData: Data([2])) }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    for (page, site) in [("https://accounts.google.com/", "google.com"), ("https://example.com/", "example.com")] {
        _ = service.handle(BrowserRequest(action: "list", url: page), from: chrome)
        var request = BrowserRequest(action: "passkey_get", url: page)
        request.passkey = PasskeyOptions(site: site, challenge: "AAECAwQFBgcICQoLDA0ODw", verify: "discouraged")
        #expect(service.handle(request, from: chrome).ok)
    }
    #expect(signed.map(\.verified) == [true, false])
}

/// Adding to permissions that were not read yet would replace the saved ones.
@Test func pairingWaitsForSavedPermissions() {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let grants = GrantStore(file: file, seal: { _ in "mac" })
    let service = BrowserService(unlocked: { true }, items: { [] }, secret: { _, _ in "" }, approve: { _ in false }, grants: grants)
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    #expect(service.handle(BrowserRequest(action: "pair"), from: chrome).code == "locked")
    grants.load()
    #expect(service.handle(BrowserRequest(action: "pair"), from: chrome).state == "code")
}

@Test func newBrowsersAreConnectedByThemselves() throws {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: support) }
    for folder in ["Google/Chrome", "Arc/User Data", "Dia/User Data"] {
        try FileManager.default.createDirectory(at: support.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    let helper = support.appendingPathComponent("helper")
    try Data().write(to: helper)
    let link = BrowserLink(support: support, helper: helper)
    let (chrome, arc, dia) = (link.present[0], link.present[1], link.present[2])
    let gone = BrowserLink(support: support, helper: URL(fileURLWithPath: "/gone/helper"))
    try gone.connect(dia)
    link.connectNew(except: [arc.id])
    #expect(link.isConnected(chrome) && !link.isConnected(arc) && link.isConnected(dia))
    // another copy of the app that is still there keeps its browsers
    let copy = support.appendingPathComponent("copy")
    try Data().write(to: copy)
    BrowserLink(support: support, helper: copy).connectNew(except: [])
    #expect(link.isConnected(chrome) && !link.isConnected(arc))
}

@Test func browserConnectionIsWrittenAndRemoved() throws {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: support) }
    try FileManager.default.createDirectory(at: support.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
    let link = BrowserLink(support: support, helper: URL(fileURLWithPath: "/Applications/X.app/Contents/MacOS/enpass-helper"))
    #expect(link.present.map(\.name) == ["Google Chrome"])
    let chrome = link.present[0]
    #expect(!link.isConnected(chrome))
    try link.connect(chrome)
    #expect(link.isConnected(chrome))
    let elsewhere = BrowserLink(support: support, helper: URL(fileURLWithPath: "/elsewhere"))
    #expect(!elsewhere.isConnected(chrome))

    // a file from before the store version is completed, one of another copy of the app is left alone
    let file = try #require(FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.pathExtension == "json" })
    let store = ",\n    \"chrome-extension://\(BrowserExtension.storeId)/\""
    let old = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: store, with: "")
    #expect(!old.contains(BrowserExtension.storeId) && old.contains(BrowserExtension.id))
    try old.write(to: file, atomically: true, encoding: .utf8)
    elsewhere.refresh()
    #expect(try String(contentsOf: file, encoding: .utf8) == old)
    #expect(!link.isConnected(chrome))
    link.refresh()
    #expect(link.isConnected(chrome))
    try link.disconnect(chrome)
    #expect(!link.isConnected(chrome))
}

/// The id is what the browser and the app both check, so it must follow from the shipped key.
@Test func extensionIdMatchesItsKey() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../extension/manifest.json")
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: file.standardized)) as? [String: Any]
    let key = try #require(Data(base64Encoded: manifest?["key"] as? String ?? ""))
    let id = SHA256.hash(data: key).prefix(16).flatMap { [$0 >> 4, $0 & 15] }.map { String(UnicodeScalar(97 + $0)) }.joined()
    #expect(id == BrowserExtension.id)
}

@Test func syncResultReadsAndExplainsItself() throws {
    let json = #"{"incoming":2,"outgoing":1,"removed_here":1,"removed_there":0,"other":0,"attachments":3,"needs_confirmation":false}"#
    let result = try JSONDecoder().decode(SyncResult.self, from: Data(json.utf8))
    #expect(result.incoming == 2 && result.removedHere == 1 && !result.changesNothing)
    #expect(result.summary.contains("Nhận về 2 mục, gửi lên 1 mục.") && result.summary.contains("3 tệp đính kèm"))
    #expect(SyncResult().changesNothing)
}

@Test func syncFileIsFoundInGoogleDrive() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let folder = home.appendingPathComponent("Library/CloudStorage/GoogleDrive-a@b.c/Drive của tôi/Enpass")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    #expect(SyncFile.find(home: home.path).isEmpty)
    try Data().write(to: folder.appendingPathComponent(SyncFile.name))
    #expect(SyncFile.find(home: home.path) == [folder.appendingPathComponent(SyncFile.name).path])
}

@Test func browserSavesOnlyWhatTheUserAgreedTo() throws {
    var secrets = ["1": "old"], written: [ItemEdit] = [], mayWrite = false, open = true
    let entry = VaultItem(uuid: "1", title: "GitHub", login: "Me@x.com", urls: ["https://github.com"], hasTOTP: false)
    let gist = VaultItem(uuid: "3", title: "Docs", login: "docs@x.com", urls: ["https://docs.github.com"], hasTOTP: false)
    let service = BrowserService(unlocked: { open }, items: { [entry, gist, bank] }, secret: { uuid, _ in secrets[uuid] ?? "" },
                                 approve: { _ in true }, grants: GrantStore())
    service.confirmWrite = { mayWrite }
    service.write = { written.append($0); return "new" }
    service.detail = { _ in
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        json["note"] = "n"
        json["passkeys"] = [Any]()
        json["fields"] = [["uid": 11, "type": "password", "label": "PIN", "value": "", "secret": true, "has_value": true, "order": 1, "history_count": 0] as [String: Any]]
        return try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: json))
    }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    let page = "https://github.com/session?token=1"
    func check(_ login: String, _ password: String) -> BrowserReply {
        var request = BrowserRequest(action: "check", url: page, passive: true)
        request.login = login
        request.password = password
        return service.handle(request, from: chrome)
    }
    func save(_ offer: String?, uuid: String? = nil, from peer: BrowserPeer? = nil) -> BrowserReply {
        var request = BrowserRequest(action: "save", uuid: uuid)
        request.offer = offer
        return service.handle(request, from: peer ?? chrome)
    }
    #expect(check("me@x.com", "p").code == "unapproved")
    _ = service.handle(BrowserRequest(action: "list", url: page), from: chrome)
    #expect(check("me@x.com", "old").offer == nil) // already there
    let changed = check("me@x.com", "p2")
    #expect(changed.state == "update" && changed.items?.map(\.uuid) == ["1"] && changed.password == nil)
    #expect(check("docs@x.com", "p2").state == "new") // saved for another part of the site
    let fresh = check("other@x.com", "p3")
    #expect(fresh.state == "new" && fresh.title == "github.com" && fresh.items?.map(\.uuid) == ["1"]) // to choose, never by itself

    // an entry without an account is the one to update, after one that names it
    let plain = VaultItem(uuid: "4", title: "Plain", login: "", urls: ["https://github.com"], hasTOTP: false)
    let loose = BrowserService(unlocked: { true }, items: { [plain, entry] }, secret: { _, _ in "old" }, approve: { _ in true }, grants: GrantStore())
    _ = loose.handle(BrowserRequest(action: "list", url: page), from: chrome)
    for (login, first) in [("someone@x.com", ["4", "1"]), ("me@x.com", ["1", "4"])] {
        var request = BrowserRequest(action: "check", url: page, passive: true)
        request.login = login
        request.password = "p2"
        let reply = loose.handle(request, from: chrome)
        #expect(reply.state == "update" && reply.items?.map(\.uuid) == first)
    }

    #expect(save(fresh.offer).code == "denied" && written.isEmpty)
    mayWrite = true
    #expect(save(fresh.offer, from: BrowserPeer(name: "Google Chrome", program: "path:/tmp/x")).code == "unapproved")
    #expect(save(fresh.offer, uuid: "2").code == "no_match" && written.isEmpty)
    #expect(save(fresh.offer).ok && save(fresh.offer).code == "expired")
    #expect(written.count == 1 && written[0].uuid.isEmpty && written[0].fields.contains { $0.type == "password" && $0.value == "p3" && $0.secret })
    #expect(written[0].fields.contains { $0.type == "url" && $0.value == "https://github.com" })
    open = false
    #expect(save(changed.offer, uuid: "1").code == "locked")
    open = true
    #expect(save(changed.offer, uuid: "1").ok)
    #expect(written[1].uuid == "1" && written[1].title == "GitHub" && written[1].note == "n"
        && written[1].fields == [FieldEdit(uid: 11, type: "password", label: "PIN", value: "p2", secret: true)])
}

@Test func searchedEntryIsLinkedToThePageOnlyWhenAgreed() throws {
    var entry = VaultItem(uuid: "1", title: "Cổng nội bộ", login: "me", urls: ["https://old.example.org"])
    let trashed = VaultItem(uuid: "4", title: "Cổng cũ", login: "me", trashed: true)
    var written: [ItemEdit] = [], mayWrite = false, linked: [String] = []
    let service = BrowserService(unlocked: { true }, items: { [entry, bank, trashed] }, secret: { _, _ in "s" }, approve: { _ in true }, grants: GrantStore())
    service.confirmWrite = { mayWrite }
    service.onLink = { _, host, _ in linked.append(host) }
    service.write = { edit in
        written.append(edit)
        entry.urls += edit.fields.compactMap(\.value)
        return edit.uuid
    }
    service.detail = { _ in
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        json["note"] = "n"
        json["passkeys"] = [Any]()
        json["fields"] = [["uid": 13, "type": "url", "label": "", "value": "https://old.example.org", "secret": false, "has_value": true, "order": 1, "history_count": 0] as [String: Any]]
        return try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: json))
    }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    let page = "https://portal.example.com/login?token=1"
    func ask(_ action: String, query: String? = nil, link: Bool? = nil, passive: Bool? = nil) -> BrowserReply {
        var request = BrowserRequest(action: action, url: page, uuid: "1", fields: ["login", "password"], passive: passive)
        request.query = query
        request.link = link
        return service.handle(request, from: chrome)
    }
    #expect(ask("list").items?.isEmpty == true)
    let result = ask("search", query: "cong")
    #expect(result.items?.map(\.uuid) == ["1"] && result.items?.first?.other == true && result.items?.first?.host == "old.example.org")
    #expect(ask("search", query: " ").items?.isEmpty == true)
    #expect(ask("fill").code == "no_match")
    #expect(ask("copy", link: true).code == "no_match" && ask("fill", link: true, passive: true).code == "no_match")
    #expect(ask("fill", link: true).code == "denied" && written.isEmpty)
    mayWrite = true
    #expect(ask("fill", link: true).password == "s")
    #expect(written.count == 1 && written[0].note == "n" && written[0].fields == [FieldEdit(uid: 0, type: "url", value: "https://portal.example.com")])
    #expect(linked == ["portal.example.com"] && ask("list").items?.first?.exact == true)
    #expect(ask("search", query: "cong").items?.first?.other == nil)
    #expect(ask("fill").ok && written.count == 1)
}

@Test func passwordTypedWhileLockedIsHeldUntilTheVaultOpens() async throws {
    var open = true, unlocks = 0, written: [ItemEdit] = []
    let entry = VaultItem(uuid: "1", title: "GitHub", login: "me@x.com", urls: ["https://github.com"])
    let grants = GrantStore()
    let service = BrowserService(unlocked: { open }, items: { [entry] }, secret: { _, _ in "old" }, approve: { _ in true }, grants: grants, offerLifetime: 0.6)
    service.confirmWrite = { true }
    service.onUnlock = { unlocks += 1 }
    service.write = { written.append($0); return "new" }
    let chrome = BrowserPeer(name: "Google Chrome", program: "team:X:com.google.Chrome")
    func ask(_ action: String, login: String? = nil, password: String? = nil, offer: String? = nil, from peer: BrowserPeer? = nil) -> BrowserReply {
        var request = BrowserRequest(action: action, url: action == "recheck" ? nil : "https://github.com/login", passive: action == "check")
        request.login = login
        request.password = password
        request.offer = offer
        return service.handle(request, from: peer ?? chrome)
    }
    open = false
    #expect(ask("check", login: "a@x.com", password: "p").code == "unapproved") // known not to be allowed
    open = true
    _ = ask("list")
    open = false
    let held = ask("check", login: "a@x.com", password: "p")
    #expect(held.state == "locked" && held.items?.isEmpty == true && held.title == "github.com" && held.password == nil)
    #expect(ask("recheck", offer: held.offer).code == "locked" && ask("save", offer: held.offer).code == "locked")
    _ = ask("unlock")
    #expect(unlocks == 1)
    let stored = ask("check", login: "me@x.com", password: "old"), changed = ask("check", login: "me@x.com", password: "p2")
    open = true
    _ = ask("unlock")
    #expect(unlocks == 1)
    #expect(ask("recheck", offer: held.offer, from: BrowserPeer(name: "Google Chrome", program: "path:/tmp/x")).code == "expired")
    #expect(ask("recheck", offer: stored.offer).ok && ask("recheck", offer: stored.offer).code == "expired") // already in the vault: let go
    #expect(ask("recheck", offer: changed.offer).state == "update" && ask("recheck", login: "b@x.com", offer: changed.offer).state == "new")
    #expect(ask("recheck", offer: held.offer).state == "new" && ask("save", login: "a@x.com", offer: held.offer).ok)
    #expect(written.count == 1 && written[0].fields.contains { $0.type == "password" && $0.value == "p" })
    try await Task.sleep(for: .seconds(0.8))
    #expect(ask("recheck", offer: changed.offer).code == "expired")
}

@Test func agentCommandIsLinkedOnlyWhereTheNameIsFree() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    defer { try? files.removeItem(atPath: root) }
    for name in ["/a", "/b"] { try files.createDirectory(atPath: root + name, withIntermediateDirectories: true) }
    let helper = root + "/helper", link = root + "/b/enpass-agent"
    files.createFile(atPath: helper, contents: nil)
    // the first folder has a program of that name, which stays
    files.createFile(atPath: root + "/a/enpass-agent", contents: Data("other".utf8))
    let command = AgentCommand(helper: helper, folders: [root + "/a", root + "/b", root + "/none"])
    #expect(command.state == .missing(link))
    try command.install()
    #expect(command.state == .installed(link))
    #expect(files.contents(atPath: root + "/a/enpass-agent") == Data("other".utf8))
    #expect(AgentCommand(helper: helper, folders: [root + "/a"]).state == .unavailable)

    // a dead link of an app that moved is replaced
    try files.removeItem(atPath: link)
    try files.createSymbolicLink(atPath: link, withDestinationPath: root + "/gone")
    try command.install()
    #expect(command.state == .installed(link))
}

@Test func firstSyncExplainsItself() throws {
    let result = try JSONDecoder().decode(SyncResult.self, from: Data(#"{"incoming":0,"outgoing":3,"removed_here":0,"removed_there":0,"other":0,"attachments":0,"needs_confirmation":true,"first":true}"#.utf8))
    #expect(!result.changesNothing && result.summary.contains("gồm 3 mục"))
    #expect(HelperMessage.explain("x: the WebDAV server does not accept this user name or password").contains("không nhận tài khoản"))
    #expect(HelperMessage.explain("something else") == "something else")
    #expect(!WebDAVSignIn(url: " ", user: "admin", password: "x").isComplete)
}

/// Makes a vault without Enpass and uses it, with the real helper.
@Test(.enabled(if: ProcessInfo.processInfo.environment["ENPASS_HELPER"] != nil))
func vaultIsMadeWithoutEnpass() throws {
    let helper = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ENPASS_HELPER"]!)
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let folder = NewVault.freeFolder(in: home.path)
    #expect(folder.hasSuffix("/Vaults/vault-1"))
    let client = HelperClient(executable: helper, vaultPath: folder, backupDirectory: home.appendingPathComponent("backups"))
    defer { client.lock() }
    #expect(throws: (any Error).self) { try client.makeVault(name: "A", password: "short") }
    #expect(try client.makeVault(name: "A", password: "đủ dài rồi") == nil)
    #expect(VaultLocation.check(folder) == .ready && NewVault.freeFolder(in: home.path).hasSuffix("/vault-2"))

    client.lock()
    try client.unlock(password: "đủ dài rồi")
    #expect(try client.list().isEmpty)
    let sealed = try client.seal(WebDAVSignIn(url: "https://127.0.0.1:1", user: "admin", password: "dav-secret"))
    #expect(!sealed.isEmpty && sealed.range(of: Data("dav-secret".utf8)) == nil)
    do {
        _ = try client.sync(remote: sealed, preview: true, confirmed: false)
        Issue.record("reached a server that is not there")
    } catch {
        #expect(HelperMessage.explain(error.localizedDescription).contains("Không kết nối được"))
    }
}

@Test func changesThroughTheCommandAreAskedEveryTime() {
    let caller = Caller(pid: 1, chain: [])
    var allow = false
    var asked: [[String]] = []
    var trashed: [String] = []
    var synced = 0
    let service = AgentService(items: { [bank] }, secret: { _, _ in "" }, approve: { _, _, _ in .deny })
    service.approveTidy = { _, _ in allow }
    service.writeTidy = { trashed = $0 }
    service.approveEdit = { _, changed, _ in asked.append(changed); return allow }
    service.sync = { synced += 1; return "đã đồng bộ" }

    #expect(!service.handle(AgentRequest(query: bank.title, field: "trash"), from: caller).ok)
    #expect(trashed.isEmpty)
    allow = true
    #expect(service.handle(AgentRequest(query: bank.title, field: "trash"), from: caller).ok)
    #expect(trashed == [bank.uuid])
    #expect(!service.handle(AgentRequest(query: "Ngân hàng", field: "trash"), from: caller).ok)
    // an edit that cannot read the entry writes nothing and does not ask
    #expect(!service.handle(AgentRequest(query: bank.title, field: "edit", value: "new"), from: caller).ok)
    #expect(asked.isEmpty)
    #expect(service.handle(AgentRequest(query: "", field: "sync"), from: caller).value == "đã đồng bộ")
    service.isBlocked = { true }
    #expect(!service.handle(AgentRequest(query: "", field: "sync"), from: caller).ok)
    #expect(synced == 1)
}
