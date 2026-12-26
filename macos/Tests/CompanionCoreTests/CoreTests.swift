import CryptoKit
import Foundation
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
