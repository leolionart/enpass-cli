import AppKit
import CompanionCore
import LocalAuthentication

/// Asked on the socket thread, shown on the main one, for every passkey made or used.
enum PasskeyDialog {
    static func ask(_ question: PasskeyQuestion, from peer: BrowserPeer) -> PasskeyChoice {
        var choice = PasskeyChoice.cancel
        let answered = DispatchSemaphore(value: 0)
        RunLoop.main.perform {
            choice = show(question, peer)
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

    private static func show(_ question: PasskeyQuestion, _ peer: BrowserPeer) -> PasskeyChoice {
        let alert = NSAlert()
        var options: [String] = []
        /// Before the options there may be "a new entry".
        var offset = 0
        switch question {
        case .create(let site, let user, let entries):
            alert.messageText = "Tạo passkey cho \(site)?"
            alert.informativeText = (user.isEmpty ? "" : "Tài khoản: \(user)\n") + "\(peer.name) đang mở trang này. Passkey được lưu vào vault Enpass."
            alert.addButton(withTitle: "Tạo passkey")
            options = entries.map { "Lưu vào “\($0.title)”" + ($0.login.isEmpty ? "" : " · \($0.login)") } + ["Tạo mục mới"]
            offset = entries.count
        case .exists(let site, let title):
            alert.messageText = "Đã có passkey cho \(site)"
            alert.informativeText = "Passkey của tài khoản này nằm trong mục “\(title)”."
            alert.addButton(withTitle: "OK")
        case .signIn(let site, let passkeys):
            alert.messageText = "Đăng nhập \(site) bằng passkey?"
            alert.informativeText = "\(peer.name) đang mở trang này."
            alert.addButton(withTitle: "Đăng nhập")
            options = passkeys.map { [$0.user, $0.title].filter { !$0.isEmpty }.joined(separator: " · ") }
            offset = options.count
        }
        alert.addButton(withTitle: "Hủy")
        alert.addButton(withTitle: "Dùng cách khác")
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        if !options.isEmpty {
            // not addItems(withTitles:), which drops equal titles
            for option in options { menu.menu?.addItem(NSMenuItem(title: option, action: nil, keyEquivalent: "")) }
            menu.selectItem(at: 0)
            menu.setAccessibilityLabel("Tài khoản")
            alert.accessoryView = menu
        }
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.closable) }) { NSApp.hide(nil) }
        switch response {
        case .alertFirstButtonReturn: return .use(menu.indexOfSelectedItem < offset ? menu.indexOfSelectedItem : nil)
        case .alertThirdButtonReturn: return .elsewhere
        default: return .cancel
        }
    }
}
