import AppKit
import Carbon
import CompanionCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var main: MainModel!
    private var window: MainWindowController!
    private var panel: PanelController!
    private var statusItem: NSStatusItem!
    private var agentService: AgentService!
    private var agentServer: AgentServer?
    private var agentItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier).count > 1 {
            NSApp.terminate(nil)
            return
        }

        let environment = ProcessInfo.processInfo.environment
        let home = environment["ENPASS_COMPANION_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("EnpassCompanion")
        let helper = environment["ENPASS_HELPER"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/enpass-helper")

        model = AppModel(helper: helper, home: home, vaultPath: environment["ENPASS_VAULT"] ?? Settings.vaultPath)
        main = MainModel(app: model)
        window = MainWindowController(model: main)
        panel = PanelController(model: model)
        main.openSettings = { [weak self] tab in self?.window.showSettings(tab) }
        main.openVault = { [weak self] in self?.window.show() }
        panel.openWindow = { [weak self] in self?.window.show() }
        panel.edit = { [weak self] uuid in self?.main.edit(uuid: uuid) }
        model.closePanel = { [weak self] in self?.panel.close() }
        model.unlockEnded = { [weak self] in self?.panel.refocus() }
        model.stateChanged = { [weak self] unlocked in
            self?.setIcon(unlocked: unlocked)
            if unlocked {
                self?.agentService.grants.load()
                self?.main.refreshAgents()
            } else {
                self?.main.locked()
            }
        }

        let client = model.client
        let service = AgentService(items: client.list, secret: { uuid, field in
            try field == "totp" ? client.oneTimeCode(uuid: uuid).code : client.secret(uuid: uuid)
        }, approve: Self.askOnMainThread,
                                   grants: GrantStore(file: home.appendingPathComponent("grants.json"), seal: client.seal))
        service.onAccess = { [weak self] record in
            // a run loop block, so the list updates even while another approval dialog is open
            RunLoop.main.perform { self?.main.record(record) }
        }
        main.savedGrants = { service.grants.all }
        agentService = service
        main.revokeGrant = { [weak self] id in
            if let id { service.grants.revoke(id) } else { service.grants.revokeAll() }
            self?.main.refreshAgents()
        }
        let server = AgentServer(path: home.appendingPathComponent("agent.sock").path, handler: service.handle)
        do {
            try server.start()
            agentServer = server
        } catch {
            NSLog("agent socket unavailable: %@", error.localizedDescription)
        }

        buildMainMenu()
        model.shortcutsChanged = { [weak self] in self?.buildMainMenu() }
        buildStatusItem()
        HotKey.shared.action = { [weak self] in self?.panel.toggle() }
        if !HotKey.shared.register(model.shortcuts[.openPanel]) {
            NSLog("could not register the global shortcut")
        }
        observeLockEvents()

        // stay quiet when started at login and already set up
        let launch = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        main.refresh()
        if main.needsSetup {
            window.show()
            window.showSettings(.access)
        } else if !atLogin {
            window.show()
        }
    }

    // opening the app again from Finder, Spotlight or the Dock
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        Clipboard.clear()
        agentServer?.stop()
        model?.client.lock()
    }

    private func buildMainMenu() {
        let bar = NSMenu()
        func submenu(_ title: String, _ entries: [(String, Selector?, String)]) {
            let menu = NSMenu(title: title)
            for (name, action, key) in entries {
                let item = action.map { NSMenuItem(title: name, action: $0, keyEquivalent: key) } ?? .separator()
                if [#selector(showSettings), #selector(copySelection)].contains(action) { item.target = self }
                menu.addItem(item)
            }
            let holder = NSMenuItem()
            holder.submenu = menu
            bar.addItem(holder)
        }
        submenu("Enpass Companion", [("Cài đặt…", #selector(showSettings), ","), ("", nil, ""), ("Ẩn", #selector(NSApplication.hide(_:)), "h"), ("", nil, ""),
                                     ("Thoát Enpass Companion", #selector(NSApplication.terminate(_:)), "q")])
        submenu("Sửa", [("Cắt", #selector(NSText.cut(_:)), "x"), ("Sao chép", #selector(copySelection), "c"),
                        ("Dán", #selector(NSText.paste(_:)), "v"), ("Chọn tất cả", #selector(NSText.selectAll(_:)), "a")])
        let entry = NSMenu(title: "Mục")
        for (action, selector) in [(ShortcutAction.copyPassword, #selector(copyPassword)), (.copyCode, #selector(copyCode)),
                                   (.edit, #selector(editSelected))] {
            let combo = model.shortcuts[action]
            // ⌘C belongs to "Sao chép", which copies the password when no text is selected
            let shared = action == .copyPassword && combo == action.standard
            let item = NSMenuItem(title: action.name, action: selector, keyEquivalent: shared ? "" : combo.menuKey)
            item.keyEquivalentModifierMask = combo.menuModifiers
            item.target = self
            entry.addItem(item)
        }
        let holder = NSMenuItem()
        holder.submenu = entry
        bar.addItem(holder)
        submenu("Cửa sổ", [("Thu nhỏ", #selector(NSWindow.performMiniaturize(_:)), "m"),
                           ("Đóng", #selector(NSWindow.performClose(_:)), "w")])
        NSApp.mainMenu = bar
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIcon(unlocked: false)
        let menu = NSMenu()
        for (title, action) in [("Mở Enpass Companion", #selector(showWindow)),
                                ("Tìm và điền…", #selector(showPanel)),
                                ("Khóa ngay", #selector(lockNow)),
                                ("Quyền truy cập…", #selector(showSetup)),
                                ("Cài đặt…", #selector(showSettings))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let agents = NSMenuItem(title: "Agent truy cập…", action: #selector(showAgents), keyEquivalent: "")
        agents.target = self
        menu.addItem(agents)
        agentItem = agents
        menu.delegate = self
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Thoát", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    /// Selected text first; otherwise the password of the selected entry, unless that has other keys. Either way it says so.
    @objc private func copySelection() {
        let copy = #selector(NSText.copy(_:))
        if hasSelectedText(copy) {
            let before = NSPasteboard.general.changeCount
            NSApp.sendAction(copy, to: nil, from: nil)
            if NSPasteboard.general.changeCount != before { Toast.show("Đã sao chép") }
        } else if model.shortcuts[.copyPassword] == ShortcutAction.copyPassword.standard {
            copyPassword()
        } else {
            NSSound.beep()
        }
    }

    @objc private func copyPassword() {
        if window.isKey, model.unlocked { main.copySelected(code: false) } else { NSSound.beep() }
    }

    @objc private func editSelected() {
        if window.isKey, model.unlocked { main.edit() } else { NSSound.beep() }
    }

    @objc private func copyCode() {
        if window.isKey, model.unlocked { main.copySelected(code: true) } else { NSSound.beep() }
    }

    private func hasSelectedText(_ copy: Selector) -> Bool {
        if let text = NSApp.keyWindow?.firstResponder as? NSText { return text.selectedRange.length > 0 }
        guard let target = NSApp.target(forAction: copy, to: nil, from: nil) else { return false }
        let probe = NSMenuItem(title: "", action: copy, keyEquivalent: "")
        if let target = target as? NSMenuItemValidation { return target.validateMenuItem(probe) }
        if let target = target as? NSUserInterfaceValidations { return target.validateUserInterfaceItem(probe) }
        return true
    }

    @objc private func showWindow() { window.show() }
    @objc private func showSetup() { window.showSettings(.access) }
    @objc private func showSettings() { window.showSettings(.general) }
    @objc private func showAgents() { window.showSettings(.agent) }

    func menuWillOpen(_ menu: NSMenu) {
        let today = main.records.filter { Calendar.current.isDateInToday($0.time) }
        let names = Set(today.map(\.agent)).sorted().joined(separator: ", ")
        agentItem?.title = today.isEmpty ? "Agent truy cập…" : "Hôm nay \(today.count) lượt: \(names)…"
    }

    private func setIcon(unlocked: Bool) {
        statusItem?.button?.image = NSImage(systemSymbolName: unlocked ? "lock.open.fill" : "lock.fill",
                                            accessibilityDescription: "Enpass Companion")
    }

    // wait for the menu to close so the previous app is in front again
    @objc private func showPanel() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.panel.toggle() }
    }

    // sleep, locked screen or another user taking over
    @objc private func systemWantsLock() {
        if !Settings.keepUnlocked { lockNow() }
    }

    @objc private func lockNow() {
        model.lock()
        panel.close()
    }

    private func observeLockEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(systemWantsLock), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(systemWantsLock),
                                                            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    }

    /// Called on the socket thread. A run loop block, not `DispatchQueue.main.sync`,
    /// so unlocking and filling keep working while the dialog is open.
    private static func askOnMainThread(_ item: VaultItem, _ field: String, _ caller: Caller) -> Approval {
        var answer = Approval.deny
        let answered = DispatchSemaphore(value: 0)
        RunLoop.main.perform {
            answer = askApproval(item, field, caller)
            answered.signal()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        answered.wait()
        return answer
    }

    /// The default button refuses, so a stray Return never hands out a secret.
    private static func askApproval(_ item: VaultItem, _ field: String, _ caller: Caller) -> Approval {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let what = ["password": "mật khẩu", "totp": "mã OTP"][field] ?? "tài khoản"
        let who = caller.identity
        alert.messageText = "\(who.name) xin đọc \(what) của “\(item.title)”"
        alert.informativeText = "Tài khoản: \(item.login)\n"
            + (who.via.isEmpty ? "" : "Chạy trong: \(who.via)\n")
            + (who.project.isEmpty ? "" : "Thư mục: \((who.project as NSString).abbreviatingWithTildeInPath)\n")
            + "\nChuỗi chương trình (từ trong ra ngoài):\n"
            + caller.chain.map { "• " + $0 }.joined(separator: "\n")
        alert.addButton(withTitle: "Từ chối")
        alert.addButton(withTitle: "Chỉ lần này")
        if !caller.program.isEmpty {
            alert.addButton(withTitle: "Luôn cho phép mục này")
            alert.addButton(withTitle: "Luôn cho phép mọi mục")
            alert.informativeText += "\n\n“Mọi mục”: từ giờ \(who.name) lấy được bất kỳ mục nào theo tên mà không hỏi, đến khi bạn ngắt quyền."
        }
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        // give the keyboard back to the previous app, unless our own window is in use
        if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.closable) }) { NSApp.hide(nil) }
        let answers: [Approval] = [.deny, .once, .alwaysEntry, .alwaysAll]
        let chosen = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return answers.indices.contains(chosen) ? answers[chosen] : .deny
    }
}
