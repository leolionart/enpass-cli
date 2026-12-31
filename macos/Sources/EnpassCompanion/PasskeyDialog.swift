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

    /// Who asks is not who the address bar shows.
    private static func frame(_ within: String?) -> String {
        within.map { "\nYêu cầu đến từ khung nhúng trong trang \($0)." } ?? ""
    }

    private static func made(_ passkey: PasskeyMatch) -> String {
        guard passkey.createdAt > 0 else { return "" }
        return "tạo " + Date(timeIntervalSince1970: TimeInterval(passkey.createdAt)).formatted(date: .abbreviated, time: .shortened)
    }

    private static func show(_ question: PasskeyQuestion, _ peer: BrowserPeer, _ model: AppModel) -> PasskeyChoice {
        let cancel = Dialog.Button(title: "Hủy"), other = Dialog.Button(title: "Dùng cách khác", aside: true)
        var dialog: Dialog
        /// Behind these there may be "a new entry".
        var offered = 0
        switch question {
        case .create(let site, let user, let entries, let within):
            offered = entries.count
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Tạo passkey cho \(site)?",
                            text: (user.isEmpty ? "Passkey được lưu vào vault Enpass." : "Cho tài khoản \(user), lưu vào vault Enpass.") + frame(within),
                            rows: entries.map { .init(picture: .item($0), title: $0.title, detail: $0.login) }
                                + [.init(picture: .symbol("plus", .gray), title: "Tạo mục mới")],
                            buttons: [other, cancel, .init(title: "Tạo passkey")], onReturn: 2, onEscape: 1)
        case .exists(let site, let title):
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Đã có passkey cho \(site)",
                            text: "Passkey của tài khoản này nằm trong mục “\(title)”.",
                            buttons: [other, cancel, .init(title: "OK")], onReturn: 2, onEscape: 1)
        case .signIn(let site, let passkeys, let within):
            offered = passkeys.count
            // two for one account look the same but for their age
            let users = passkeys.map(\.user)
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Đăng nhập \(site)?",
                            text: "Dùng passkey trong vault Enpass." + frame(within),
                            rows: passkeys.map { passkey in
                                let item = model.items.first { $0.uuid == passkey.item } ?? VaultItem(uuid: passkey.item, title: passkey.title, login: "")
                                let twice = users.filter { $0 == passkey.user }.count > 1
                                let detail = [passkey.user.isEmpty ? "" : passkey.title, twice ? made(passkey) : ""]
                                return .init(picture: .item(item), title: passkey.user.isEmpty ? passkey.title : passkey.user,
                                             detail: detail.filter { !$0.isEmpty }.joined(separator: " · "))
                            },
                            buttons: [other, cancel, .init(title: "Đăng nhập")], onReturn: 2, onEscape: 1)
        case .gone(let site, let passkeys):
            // Return keeps: the site's word is not enough to lose a way to sign in
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Xóa passkey cũ của \(site)?",
                            text: "Trang báo không còn nhận passkey này. Mật khẩu và phần còn lại của mục vẫn giữ nguyên.",
                            rows: passkeys.map { passkey in
                                let item = model.items.first { $0.uuid == passkey.item } ?? VaultItem(uuid: passkey.item, title: passkey.title, login: "")
                                return .init(picture: .item(item), title: passkey.user.isEmpty ? passkey.title : passkey.user,
                                             detail: [passkey.title, made(passkey)].filter { !$0.isEmpty }.joined(separator: " · "))
                            },
                            choosing: false, buttons: [.init(title: "Xóa passkey", role: .destructive), .init(title: "Giữ lại")], onReturn: 1, onEscape: 1)
            return dialog.ask(icons: model.icons, visiting: true).button == 0 ? .use(nil) : .cancel
        case .renamed(let site, let passkey, let user):
            dialog = Dialog(picture: .app(peer.name, badge: "person.badge.key.fill"), title: "Đổi tên tài khoản passkey?",
                            text: "\(site) báo tài khoản này đã đổi tên. Chỉ tên hiển thị của passkey thay đổi.",
                            facts: [("Mục", passkey.title), ("Tên cũ", passkey.user), ("Tên mới", user)],
                            buttons: [.init(title: "Giữ tên cũ"), .init(title: "Đổi tên")], onReturn: 1, onEscape: 0)
            return dialog.ask(icons: model.icons, visiting: true).button == 1 ? .use(nil) : .cancel
        }
        let answer = dialog.ask(icons: model.icons, visiting: true)
        switch answer.button {
        case 2: return .use(answer.row < offered ? answer.row : nil)
        case 0: return .elsewhere
        default: return .cancel
        }
    }
}
