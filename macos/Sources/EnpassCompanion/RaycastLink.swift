import AppKit
import CompanionCore
import SwiftUI

/// The app's side of the Raycast extension: remembers what is behind Raycast, and types there.
final class RaycastLink {
    let service: RaycastService
    private let model: AppModel
    private var context = FrontContext()
    private var seen: (pid: pid_t, at: Date)?
    /// The app used before Raycast, for when Raycast itself counts as the frontmost one.
    private var previous: NSRunningApplication?

    init(model: AppModel, main: MainModel, grants: GrantStore) {
        self.model = model
        service = RaycastService(unlocked: { model.client.isUnlocked }, items: { AppDelegate.onMain { model.items } },
                                 approve: { AppDelegate.onMain(Self.ask) }, grants: grants)
        service.context = { [weak self] fresh in AppDelegate.onMain { self?.look(fresh) ?? FrontContext() } }
        service.icons = { items in AppDelegate.onMain { MainActor.assumeIsolated { Self.draw(items, model.icons) } } }
        func record(_ item: VaultItem, _ what: String, _ detail: String) {
            main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Raycast"), title: item.title,
                                     field: ["both", "signin"].contains(what) ? "login, password" : what, outcome: .reused, detail: detail))
        }
        service.fill = { [weak self] item, what in
            AppDelegate.onMain {
                guard let self else { return "Chưa điền được." }
                if let problem = self.fill(item, what) { return problem }
                record(item, what, "điền vào \(self.target()?.localizedName ?? "")")
                return nil
            }
        }
        service.copy = { item, what in
            AppDelegate.onMain {
                switch what {
                case "password": if let problem = model.copyPassword(of: item) { return problem }
                case "totp": if let problem = model.copyCode(of: item) { return problem }
                default:
                    guard !item.login.isEmpty else { return "Mục này không có tài khoản để sao chép." }
                    model.copy(item.login, what: "tài khoản", of: item)
                }
                record(item, what, "chép vào clipboard")
                return nil
            }
        }
        previous = NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == RaycastPeer.app ? nil : $0 }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.bundleIdentifier != RaycastPeer.app,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            self?.previous = app
        }
    }

    @MainActor private static func draw(_ items: [VaultItem], _ icons: IconStore) -> [String: Data] {
        var drawn: [String: Data] = [:]
        for item in items {
            // starts reading it when it is not in memory
            _ = icons.image(for: item)
            guard icons.isSettled(item) else { continue }
            let renderer = ImageRenderer(content: ItemIcon(item: item, icons: icons, size: 32))
            renderer.scale = 2
            guard let image = renderer.cgImage else { continue }
            drawn[item.uuid] = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }
        return drawn
    }

    private func look(_ fresh: Bool) -> FrontContext {
        let app = target()
        // Raycast keeps a command open for a while, so it can be back over another app or page without telling
        if !fresh, let seen, seen.pid == app?.processIdentifier, Date().timeIntervalSince(seen.at) < 5 {
            self.seen?.at = Date()
            return context
        }
        model.touch()
        model.reload()
        context = app.map { FrontApp.describe($0).context } ?? FrontContext()
        seen = app.map { ($0.processIdentifier, Date()) }
        return context
    }

    private func target() -> NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        let ours = front?.bundleIdentifier == RaycastPeer.app || front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        return ours ? previous.flatMap { $0.isTerminated ? nil : $0 } : front
    }

    private func fill(_ item: VaultItem, _ what: String) -> String? {
        guard let target = target() else { return "Không có ô nhập nào phía sau Raycast." }
        guard Typer.isTrusted else {
            model.needsAccessibility()
            return "Enpass Companion chưa có quyền Accessibility."
        }
        let kinds: [String: AppModel.Fill] = ["password": .password, "signin": .signIn, "login": .login, "both": .loginAndPassword, "totp": .code]
        guard let kind = kinds[what] else { return "Yêu cầu không hợp lệ." }
        return model.type(kind, of: item, into: target.processIdentifier, after: RaycastPeer.app)
    }

    private static func ask() -> Bool {
        Dialog(picture: .app("Raycast", badge: "key.fill"), title: "Cho phép Raycast điền mật khẩu?",
               text: "Khi vault đang mở, Raycast tìm được tên, tài khoản và địa chỉ của mọi mục, và bảo app này điền hoặc sao chép mật khẩu, mã OTP. Raycast không nhận mật khẩu hay mã OTP.\n\nRaycast chạy mọi extension trong cùng một chương trình, nên quyền này áp dụng cho tất cả extension bạn đã cài trong Raycast. Extension đọc được clipboard thì đọc được cả những gì vừa sao chép.\n\nNgắt quyền trong Cài đặt → Agent → Quyền đã cấp riêng.",
               buttons: [.init(title: "Cho phép"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1).ask(visiting: true).button == 0
    }
}
