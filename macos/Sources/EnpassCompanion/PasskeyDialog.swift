import AppKit
import CompanionCore
import LocalAuthentication

/// Asked on the socket thread, shown on the main one, for every passkey made or used.
enum PasskeyDialog {
    static func ask(_ question: PasskeyQuestion, from peer: BrowserPeer, model: AppModel) -> PasskeyChoice {
        var choice = PasskeyChoice.cancel
        let answered = DispatchSemaphore(value: 0)
        RunLoop.main.perform {
            choice = show(question, peer, model)
            answered.signal()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        answered.wait()
        return choice
    }

    /// Touch ID, or the password of this Mac.
    static func verify(_ site: String) -> Bool {
        var verified = false
        let answered = DispatchSemaphore(value: 0)
        LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "dùng passkey cho \(site)") { ok, _ in
            verified = ok
            answered.signal()
        }
        answered.wait()
        return verified
    }

    private static func show(_ question: PasskeyQuestion, _ peer: BrowserPeer, _ model: AppModel) -> PasskeyChoice {
        let cancel = Dialog.Button(title: "Hủy"), other = Dialog.Button(title: "Dùng cách khác", aside: true)
        var dialog: Dialog
        /// Behind these there may be "a new entry".
        var offered = 0
        switch question {
        case .create(let site, let user, let entries):
            offered = entries.count
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Tạo passkey cho \(site)?",
                            text: user.isEmpty ? "Passkey được lưu vào vault Enpass." : "Cho tài khoản \(user), lưu vào vault Enpass.",
                            rows: entries.map { .init(picture: .item($0), title: $0.title, detail: $0.login) }
                                + [.init(picture: .symbol("plus", .gray), title: "Tạo mục mới")],
                            buttons: [other, cancel, .init(title: "Tạo passkey")], onReturn: 2, onEscape: 1)
        case .exists(let site, let title):
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Đã có passkey cho \(site)",
                            text: "Passkey của tài khoản này nằm trong mục “\(title)”.",
                            buttons: [other, cancel, .init(title: "OK")], onReturn: 2, onEscape: 1)
        case .signIn(let site, let passkeys):
            offered = passkeys.count
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Đăng nhập \(site)?",
                            text: "Dùng passkey trong vault Enpass.",
                            rows: passkeys.map { passkey in
                                let item = model.items.first { $0.uuid == passkey.item } ?? VaultItem(uuid: passkey.item, title: passkey.title, login: "")
                                return .init(picture: .item(item), title: passkey.user.isEmpty ? passkey.title : passkey.user,
                                             detail: passkey.user.isEmpty ? "" : passkey.title)
                            },
                            buttons: [other, cancel, .init(title: "Đăng nhập")], onReturn: 2, onEscape: 1)
        }
        let answer = dialog.ask(icons: model.icons, visiting: true)
        switch answer.button {
        case 2: return .use(answer.row < offered ? answer.row : nil)
        case 0: return .elsewhere
        default: return .cancel
        }
    }
}
