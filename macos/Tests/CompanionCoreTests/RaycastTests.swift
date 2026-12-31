import Foundation
import Testing
@testable import CompanionCore

private let hub = VaultItem(uuid: "1", title: "GitHub", login: "me", urls: ["https://github.com/login"], hasTOTP: true)
private let savings = VaultItem(uuid: "2", title: "Ngân hàng", login: "0901", urls: ["bank.example"])
private let binned = VaultItem(uuid: "3", title: "GitHub cũ", login: "old", trashed: true)

private func service(open: @escaping () -> Bool = { true }, approve: @escaping () -> Bool = { true }, grants: GrantStore = GrantStore()) -> RaycastService {
    RaycastService(unlocked: open, items: { [savings, hub, binned] }, approve: approve, grants: grants)
}

@Test func raycastGetsNothingBeforeTheUserAgrees() {
    var asked = 0, answer = false
    let grants = GrantStore()
    // what agents may have does not count for Raycast
    grants.share(reading: .everything)
    let service = service(approve: { asked += 1; return answer }, grants: grants)
    service.fill = { _, _ in Issue.record("filled"); return nil }
    service.copy = { _, _ in Issue.record("copied"); return nil }
    for action in ["search", "icons", "fill", "copy"] {
        let reply = service.handle(RaycastRequest(action: action, uuid: "1", what: "password"))
        #expect(reply.code == "unapproved" && reply.items == nil)
    }
    #expect(asked == 0)
    #expect(service.handle(RaycastRequest(action: "connect")).code == "unapproved")
    answer = true
    #expect(service.handle(RaycastRequest(action: "connect")).ok && service.handle(RaycastRequest(action: "connect")).ok)
    #expect(asked == 2)
    #expect(service.handle(RaycastRequest(action: "search")).items?.count == 2)
    grants.all.filter { $0.shared == nil }.forEach { grants.revoke($0.id) }
    #expect(service.handle(RaycastRequest(action: "search")).code == "unapproved")
}

@Test func raycastFindsNamesAndTheAppDoesTheRest() {
    let service = service()
    var done: [String] = [], looks: [Bool] = []
    service.context = { looks.append($0); return FrontContext(appName: "Safari", pageURL: "https://github.com/x") }
    service.fill = { done.append("fill \($0.uuid) \($1)"); return nil }
    service.copy = { _, _ in "không được" }
    _ = service.handle(RaycastRequest(action: "connect"))

    let all = service.handle(RaycastRequest(action: "search", fresh: true))
    #expect(all.items?.map(\.uuid) == ["1", "2"] && all.items?.map(\.here) == [true, false])
    #expect(service.handle(RaycastRequest(action: "search", query: "ngan hang")).items?.map(\.uuid) == ["2"])
    #expect(service.handle(RaycastRequest(action: "search", what: "totp")).items?.map(\.uuid) == ["1"])
    #expect(looks == [true, false, false])

    #expect(service.handle(RaycastRequest(action: "fill", uuid: "1", what: "both")).ok)
    #expect(service.handle(RaycastRequest(action: "fill", uuid: "1", what: "signin")).ok)
    #expect(service.handle(RaycastRequest(action: "copy", uuid: "1", what: "both")).code == "failed")
    #expect(service.handle(RaycastRequest(action: "copy", uuid: "1", what: "signin")).code == "failed")
    #expect(service.handle(RaycastRequest(action: "copy", uuid: "1", what: "totp")).error == "không được")
    #expect(service.handle(RaycastRequest(action: "fill", uuid: "1", what: "note")).code == "failed")
    #expect(service.handle(RaycastRequest(action: "fill", uuid: "3", what: "password")).code == "no_match")
    #expect(done == ["fill 1 both", "fill 1 signin"])

    service.icons = { Dictionary(uniqueKeysWithValues: $0.map { ($0.uuid, Data($0.title.utf8)) }) }
    var icons = RaycastRequest(action: "icons")
    icons.uuids = ["1", "3", "9"]
    #expect(service.handle(icons).icons == ["1": Data("GitHub".utf8)])
}

@Test func lockedVaultGivesNothingToRaycast() {
    var open = true, unlocks = 0
    let service = service(open: { open })
    service.onUnlock = { unlocks += 1 }
    _ = service.handle(RaycastRequest(action: "connect"))
    open = false
    for action in ["connect", "search", "icons", "fill", "copy"] {
        #expect(service.handle(RaycastRequest(action: action, uuid: "1", what: "password")) == .refuse("locked", "Vault đang khóa."))
    }
    #expect(unlocks == 0 && service.handle(RaycastRequest(action: "unlock")).ok && unlocks == 1)
}

@Test func onlyRaycastItselfIsAnswered() throws {
    let path = "/tmp/enpass-raycast-\(getpid()).sock"
    let server = AgentServer(path: path, raycast: service())
    try server.start()
    defer { server.stop() }
    // this test is not Raycast, so the connection closes without a word
    #expect(AutoFillClient(path: path).send(AutoFillRequest(action: "open")).error == "Enpass Companion không trả lời.")
}
