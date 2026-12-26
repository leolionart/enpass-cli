import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CompanionCore
@testable import EnpassAutoFill

private let site = VaultItem(uuid: "1", title: "GitHub", login: "me", urls: ["https://github.com/login", "www.github.com"], hasTOTP: true)
private let gist = VaultItem(uuid: "2", title: "Gist", login: "docs", urls: ["gist.github.com"])
private let other = VaultItem(uuid: "3", title: "Ngân hàng", login: "0901", urls: ["bank.example"])
private let binned = VaultItem(uuid: "4", title: "Old", login: "old", urls: ["github.com"], trashed: true)

private func service(open: @escaping () -> Bool = { true }) -> AutoFillService {
    AutoFillService(unlocked: open, items: { [gist, site, other, binned] }, secret: { "\($1) of \($0)" })
}

@Test func autoFillGivesOnlyWhatIsSavedForTheSite() {
    let service = service()
    var filled: [String] = []
    service.onFill = { filled.append($0.uuid + $1.rawValue) }
    let sites = ["https://github.com"]
    #expect(service.handle(AutoFillRequest(action: "list", sites: sites)).items?.map(\.uuid) == ["1", "2"])
    #expect(service.handle(AutoFillRequest(action: "list", sites: sites, field: .totp)).items?.map(\.uuid) == ["1"])
    #expect(service.handle(AutoFillRequest(action: "list")).items == [])
    let reply = service.handle(AutoFillRequest(action: "fill", sites: sites, uuid: "1"))
    #expect(reply.login == "me" && reply.value == "password of 1")
    #expect(service.handle(AutoFillRequest(action: "fill", sites: sites, field: .totp, uuid: "1")).value == "totp of 1")
    // no code, in the trash, unknown
    #expect(service.handle(AutoFillRequest(action: "fill", sites: sites, field: .totp, uuid: "2")).code == "no_match")
    #expect(service.handle(AutoFillRequest(action: "fill", sites: sites, uuid: "4", confirmed: true)).code == "no_match")
    #expect(service.handle(AutoFillRequest(action: "fill", sites: sites)).code == "no_match")
    #expect(filled == ["1password", "1totp"])
}

@Test func autoFillAsksBeforeUsingAnEntryOfAnotherSite() {
    let service = service()
    for sites in [["https://github.com"], ["https://bank.example.evil.com"], []] {
        let refused = service.handle(AutoFillRequest(action: "fill", sites: sites, uuid: "3"))
        #expect(refused.code == "other" && refused.value == nil)
    }
    #expect(service.handle(AutoFillRequest(action: "search", sites: ["https://github.com"], query: "ngan")).items?.map(\.other) == [true])
    #expect(service.handle(AutoFillRequest(action: "search", sites: ["https://bank.example"], query: "ngan")).items?.map(\.other) == [false])
    #expect(service.handle(AutoFillRequest(action: "fill", uuid: "3", confirmed: true)).value == "password of 3")
}

@Test func lockedVaultGivesNothingToAutoFill() {
    let service = service(open: { false })
    var unlocks = 0
    service.onUnlock = { unlocks += 1 }
    for action in ["status", "list", "search", "fill"] {
        #expect(service.handle(AutoFillRequest(action: action, sites: ["https://github.com"], uuid: "1", query: "g", confirmed: true)) == .refuse("locked", "Vault đang khóa."))
    }
    #expect(unlocks == 0 && service.handle(AutoFillRequest(action: "unlock")).ok && unlocks == 1)
}

@Test func suggestionsHoldNamesOnly() {
    let all = AutoFillSuggestion.all([site, other, binned, VaultItem(uuid: "5", title: "No account", login: "", urls: ["x.com"])])
    #expect(all == [.init(uuid: "1", host: "github.com", label: "me", field: .password), .init(uuid: "1", host: "github.com", label: "me", field: .totp),
                    .init(uuid: "3", host: "bank.example", label: "0901", field: .password)])
}

/// This test is not signed as the extension, so it stands in for any other program on the Mac.
@Test func onlyTheSignedExtensionIsAnswered() throws {
    #expect(SignedPeer(identifier: "a.b", team: nil) == nil)
    #expect(SignedPeer(identifier: "a\" or true", team: "ABCDE12345") == nil)
    let peer = try #require(SignedPeer(identifier: "a.b.autofill", team: "ABCDE12345"))
    #expect(!peer.accepts(token: Data()))

    let base = "/tmp/af-\(UUID().uuidString.prefix(8))"
    let closed = AgentServer(path: base + "c", peer: peer, autoFill: service())
    // the same service without the check, to show that the refusal comes from it
    let answering = service()
    var tokens: [Int] = []
    let open = AgentServer(path: base + "o", raw: { data, peer in
        tokens.append(peer.token.count)
        return try? JSONEncoder().encode(answering.handle(JSONDecoder().decode(AutoFillRequest.self, from: data)))
    })
    try closed.start()
    try open.start()
    defer { closed.stop(); open.stop() }
    let request = AutoFillRequest(action: "fill", sites: ["https://github.com"], uuid: "1")
    #expect(AutoFillClient(path: base + "c").send(request).code == "failed")
    #expect(AutoFillClient(path: base + "o").send(request).value == "password of 1")
    #expect(tokens == [32])
    #expect(AutoFillClient(path: base + "none").send(request).code == "not_running")
}

/// Apple signs the program that runs the tests, so what it is signed as can be asked for here.
@Test(.enabled(if: SignedPeer.ownTeam != nil)) func whoIsAskingIsReadFromTheSignature() throws {
    for (requirement, answered) in [("anchor apple", true), ("anchor apple and identifier \"a.b.autofill\"", false)] {
        let path = "/tmp/af-\(UUID().uuidString.prefix(8))"
        let server = AgentServer(path: path, peer: try #require(SignedPeer(requirement: requirement)), autoFill: service())
        try server.start()
        defer { server.stop() }
        #expect(AutoFillClient(path: path).send(AutoFillRequest(action: "status")).ok == answered)
    }
}

/// Answers at once, like the app would, and records what was asked.
private final class Fake {
    var open = true
    var running = true
    var sent: [AutoFillRequest] = []
    var held: [() -> Void]?
    var finished: [String] = []
    var launched = 0
    lazy var service = CompanionCoreTests.service(open: { [unowned self] in open })
    lazy var picker = PickerModel(send: { [unowned self] request, answer in
        sent.append(request)
        let reply = running ? service.handle(request) : AutoFillReply(ok: false, code: "not_running")
        if held != nil { held?.append { answer(reply) } } else { answer(reply) }
    }, launch: { [unowned self] in launched += 1 }, finish: { [unowned self] in finished.append("\($0.rawValue) \($1) \($2)") }, cancel: {})
}

@MainActor @Test func pickerWaitsForTheVaultThenFillsTheSuggestion() {
    let fake = Fake()
    fake.running = false
    fake.picker.start(.password, sites: ["https://github.com"], chosen: "1")
    #expect(fake.picker.stage == .notRunning)
    fake.picker.openApp()
    #expect(fake.launched == 1)
    fake.running = true
    fake.open = false
    fake.picker.start(.password, sites: ["https://github.com"], chosen: "1")
    fake.picker.start(.password, sites: ["https://github.com"], chosen: "1")
    #expect(fake.picker.stage == .locked && fake.sent.filter { $0.action == "unlock" }.count == 1) // asks by itself once
    #expect(fake.finished.isEmpty)
    fake.open = true
    fake.picker.start(.password, sites: ["https://github.com"], chosen: "1")
    #expect(fake.finished == ["password me password of 1"])
    fake.picker.stop()
}

@MainActor @Test func pickerShowsWhereADoubtfulEntryBelongs() {
    let fake = Fake()
    fake.picker.start(.password, sites: ["https://github.com"])
    #expect(fake.picker.items.map(\.uuid) == ["1", "2"])
    fake.picker.move(-1)
    #expect(fake.picker.selection == 1)
    fake.picker.query = "ngan"
    fake.picker.chooseSelected()
    #expect(fake.picker.doubtful?.host == "bank.example" && fake.finished.isEmpty)
    fake.picker.chooseSelected() // Return again does not get past the warning
    #expect(fake.finished.isEmpty)
    fake.picker.confirm()
    #expect(fake.finished == ["password 0901 password of 3"])
    fake.picker.stop()
}

@MainActor @Test func returnDoesNotFillRowsOfAnEarlierSearch() {
    let fake = Fake()
    fake.picker.start(.password, sites: ["https://github.com"])
    fake.held = []
    fake.picker.query = "gist"
    fake.picker.chooseSelected()
    #expect(!fake.sent.contains { $0.action == "fill" })
    let answers = fake.held ?? []
    fake.held = nil
    answers.forEach { $0() }
    fake.picker.chooseSelected()
    #expect(fake.finished == ["password docs password of 2"])
    // locking while the list is open goes back to unlocking, without asking by itself
    fake.open = false
    let before = fake.sent.filter { $0.action == "unlock" }.count
    fake.picker.query = "g"
    #expect(fake.picker.stage == .locked && fake.picker.items.isEmpty && fake.sent.filter { $0.action == "unlock" }.count == before)
    fake.picker.stop()
}

/// Set AUTOFILL_SHOTS to a folder to look at the extension, which macOS only runs when signed for it.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AUTOFILL_SHOTS"] != nil)) func drawPicker() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AUTOFILL_SHOTS"]!)
    func shot(_ name: String, _ fake: Fake, dark: Bool = false) throws {
        let view = NSHostingView(rootView: PickerView(picker: fake.picker).background(Color(nsColor: .windowBackgroundColor)))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = NSRect(x: 0, y: 0, width: 420, height: 440)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        fake.picker.stop()
    }
    let list = Fake()
    list.picker.start(.password, sites: ["https://github.com"])
    try shot("list", list)
    let locked = Fake()
    locked.open = false
    locked.picker.start(.totp, sites: ["https://github.com"])
    try shot("locked", locked, dark: true)
    let doubt = Fake()
    doubt.picker.start(.password, sites: ["https://github.com"])
    doubt.picker.query = "ngan"
    doubt.picker.chooseSelected()
    try shot("doubt", doubt)
}
