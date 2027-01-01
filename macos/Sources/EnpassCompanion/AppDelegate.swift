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
    private var browserServer: AgentServer?
    private var autoFillServer: AgentServer?
    private var raycast: RaycastLink?
    private var raycastServer: AgentServer?
    private var agentItem: NSMenuItem?
    /// Set when the extension's address started the app: the program that opened it, handled once everything is there.
    private var connectSender: String??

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
        model.needsAccessibility = { [weak self] in self?.main.grantAccessibility() }
        model.needsVaultAccess = { [weak self] in self?.main.grantAll() }
        model.unlockEnded = { [weak self] in self?.panel.refocus() }
        model.stateChanged = { [weak self] unlocked in
            self?.setIcon(unlocked: unlocked)
            if unlocked {
                self?.agentService.grants.load()
                self?.main.refreshAgents()
                self?.main.sync.unlocked()
            } else {
                self?.main.locked()
                self?.main.sync.locked()
            }
        }

        let client = model.client
        let service = AgentService(items: client.list, secret: { uuid, field in
            try field == "totp" ? client.oneTimeCode(uuid: uuid).code : client.secret(uuid: uuid)
        }, approve: { [icons = model.icons] in Self.askOnMainThread($0, $1, $2, icons) },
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
        main.shareWithAgents = { [weak self] what in
            service.grants.share(reading: what)
            self?.main.refreshAgents()
        }
        main.allowAdding = { [weak self] in
            service.grants.add(.shared(.adding))
            self?.main.refreshAgents()
        }
        service.isBlocked = { Settings.agentsBlocked }
        // open and with the saved grants read
        service.isUnlocked = { client.isUnlocked && service.grants.isLoaded }
        service.awaitUnlock = { [weak self] in self?.remindToUnlock(for: $0) == true }
        service.approveNew = { title, login, caller in Self.onMain { Self.askAboutNew(title, login, caller, service.grants) } }
        service.confirmWrite = { [weak self] in
            Settings.writeAcknowledged || Self.onMain { self?.main.confirmWriting() == true }
        }
        service.write = client.save
        service.onCreate = { [weak self] uuid, title in
            RunLoop.main.perform {
                self?.main.savedElsewhere(uuid)
                Toast.show("Agent đã thêm một mục", detail: title)
            }
        }
        service.approveIcons = { [icons = model.icons] changes, caller in Self.onMain { Self.askAboutIcons(changes, caller, icons) } }
        service.writeIcons = client.setIcons
        service.onIcons = { [weak self] uuids in
            RunLoop.main.perform {
                if let first = uuids.first { self?.main.savedElsewhere(self?.main.selectedID.flatMap { uuids.contains($0) ? $0 : nil } ?? first) }
                Toast.show("Đã đổi hình \(uuids.count) mục")
            }
        }
        service.approveTidy = { [icons = model.icons] list, caller in Self.onMain { Self.askAboutTidy(list, caller, icons) } }
        service.writeTidy = client.trash
        service.onTidy = { [weak self] uuids in
            RunLoop.main.perform {
                if let first = uuids.first { self?.main.savedElsewhere(self?.main.selectedID.flatMap { uuids.contains($0) ? $0 : nil } ?? first) }
                Toast.show("Đã bỏ \(uuids.count) mục vào thùng rác")
            }
        }
        service.approveRename = { [icons = model.icons] list, caller in Self.onMain { Self.askAboutRename(list, caller, icons) } }
        service.writeRename = client.rename
        service.onRename = { [weak self] uuids in
            RunLoop.main.perform {
                if let first = uuids.first { self?.main.savedElsewhere(self?.main.selectedID.flatMap { uuids.contains($0) ? $0 : nil } ?? first) }
                Toast.show("Đã đổi tên \(uuids.count) mục")
            }
        }
        service.reveal = client.reveal
        service.detail = client.detail
        service.approveEdit = { [icons = model.icons] item, changed, caller in Self.onMain { Self.askAboutEdit(item, changed, caller, icons) } }
        service.onEdit = { [weak self] uuid, title in
            RunLoop.main.perform {
                self?.main.savedElsewhere(uuid)
                Toast.show("Agent đã sửa một mục", detail: title)
            }
        }
        service.sync = { [weak self] in
            guard let sync = self?.main.sync else { throw HelperError("app đang đóng") }
            return try sync.forCaller()
        }
        service.approveMerge = { [icons = model.icons] list, caller in Self.onMain { Self.askAboutMerge(list, caller, icons) } }
        service.writeMerge = client.merge
        service.onMerge = { [weak self] uuid, count in
            RunLoop.main.perform {
                self?.main.savedElsewhere(uuid)
                Toast.show("Đã gộp key thành \(count) mục")
            }
        }
        let server = AgentServer(path: home.appendingPathComponent("agent.sock").path, handler: service.handle)
        do {
            try server.start()
            agentServer = server
        } catch {
            main.agentProblem = "\(error.localizedDescription). Thoát app rồi mở lại."
            NSLog("agent socket unavailable: %@", error.localizedDescription)
        }

        let browsers = BrowserService(unlocked: { client.isUnlocked }, items: client.list, secret: { uuid, field in
            try field == "totp" ? client.oneTimeCode(uuid: uuid).code : client.secret(uuid: uuid)
        }, approve: Self.askAboutBrowser, grants: service.grants)
        browsers.onOpen = { [weak self] in RunLoop.main.perform { self?.window.show() } }
        let extensions = main.browsers
        browsers.onHello = { peer, version in
            RunLoop.main.perform { extensions.heard(from: peer.name, version: version, store: peer.fromStore) }
            return extensions.installedVersion()
        }
        browsers.onUnlock = { [weak self] in self?.askToUnlock() }
        browsers.onPairing = { [weak browsers] peer, code in
            RunLoop.main.perform {
                guard let code else { return PairingPanel.close() }
                PairingPanel.show(code, browser: peer.name) { browsers?.cancelPairing() }
            }
        }
        browsers.onPaired = { [weak self] peer in
            RunLoop.main.perform {
                self?.main.browsers.heard(from: peer.name, version: nil, store: peer.fromStore)
                self?.main.refreshAgents()
                Toast.show("Đã kết nối \(peer.name)")
            }
        }
        browsers.detail = client.detail
        browsers.write = client.save
        browsers.makePassword = { PasswordGenerator.make(length: Settings.generatorLength, symbols: Settings.generatorSymbols) }
        browsers.confirmWrite = { [weak self] in
            if Settings.writeAcknowledged { return true }
            return Self.onMain {
                NSApp.activate(ignoringOtherApps: true)
                return self?.main.confirmWriting() == true
            }
        }
        browsers.passkeys = client.passkeys(site:)
        browsers.signPasskey = client.signPasskey
        browsers.createPasskey = { request in
            var request = request
            request.device = Host.current().localizedName ?? "Mac"
            return try client.createPasskey(request)
        }
        browsers.removePasskeys = client.removePasskeys
        browsers.renamePasskey = client.renamePasskey(uuid:to:)
        browsers.onPasskeyChange = { [weak self] uuid, site, removed, peer in
            RunLoop.main.perform {
                guard let self else { return }
                self.main.savedElsewhere(uuid)
                self.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Trình duyệt \(peer.name)"),
                                              title: self.model.items.first { $0.uuid == uuid }?.title ?? site, field: "passkey", outcome: .reused,
                                              detail: removed ? "xóa passkey cũ của \(site)" : "đổi tên tài khoản passkey của \(site)"))
                Toast.show(removed ? "Đã xóa passkey cũ" : "Đã đổi tên tài khoản passkey", detail: site)
            }
        }
        browsers.askPasskey = { [model = model!] in PasskeyDialog.ask($0, from: $1, model: model) }
        browsers.verifyUser = PasskeyDialog.verify
        browsers.canVerifyEasily = { QuickUnlock.hasTouchID }
        browsers.onPasskeyProblem = { problem in RunLoop.main.perform { Toast.show(problem, failed: true) } }
        browsers.onPasskey = { [weak self] uuid, site, isNew, peer in
            RunLoop.main.perform {
                guard let self else { return }
                if isNew { self.main.savedElsewhere(uuid) } else { self.model.used(uuid) }
                let title = self.model.items.first { $0.uuid == uuid }?.title ?? site
                self.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Trình duyệt \(peer.name)"), title: title,
                                              field: "passkey", outcome: .reused, detail: isNew ? "tạo passkey cho \(site)" : "đăng nhập \(site)"))
                if isNew { Toast.show("Đã lưu passkey", detail: site) }
            }
        }
        browsers.onLink = { [weak self] item, host, peer in
            RunLoop.main.perform {
                self?.main.savedElsewhere(item.uuid)
                self?.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Trình duyệt \(peer.name)"), title: item.title,
                                               field: "url", outcome: .reused, detail: "thêm địa chỉ \(host)"))
                Toast.show("Đã nhớ \(host)", detail: item.title)
            }
        }
        browsers.onSave = { [weak self] uuid, title, isNew, peer in
            RunLoop.main.perform {
                self?.main.savedElsewhere(uuid)
                self?.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Trình duyệt \(peer.name)"), title: title,
                                               field: "password", outcome: .reused, detail: isNew ? "lưu mục mới" : "cập nhật mật khẩu"))
                Toast.show(isNew ? "Đã lưu mục mới" : "Đã cập nhật mật khẩu", detail: title)
            }
        }
        browsers.onCopy = { [weak self] item, field, peer in
            RunLoop.main.perform {
                guard let self else { return }
                let problem: String?
                switch field {
                case "password": problem = self.model.copyPassword(of: item)
                case "totp": problem = self.model.copyCode(of: item)
                default: problem = nil; self.model.copy(item.login, what: "tài khoản", of: item)
                }
                if let problem { return Toast.show(problem, failed: true) }
                self.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Trình duyệt \(peer.name)"), title: item.title,
                                              field: field, outcome: .reused, detail: "chép vào clipboard"))
            }
        }
        browsers.onFill = { [weak self] item, fields, peer in
            RunLoop.main.perform {
                self?.model.used(item.uuid)
                // the page after the password usually asks for the code
                if fields.contains("password"), !fields.contains("totp"), item.hasTOTP, Settings.copyCodeAfterFill {
                    _ = self?.model.copyCode(of: item)
                }
                self?.main.browsers.heard(from: peer.name, version: nil, store: peer.fromStore)
                self?.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "Trình duyệt \(peer.name)"), title: item.title,
                                               field: fields.joined(separator: ", "), outcome: .reused))
                self?.main.refreshAgents()
            }
        }
        let browserSocket = AgentServer(path: home.appendingPathComponent("browser.sock").path, helper: helper.path, browser: browsers)
        do {
            try browserSocket.start()
            browserServer = browserSocket
        } catch {
            NSLog("browser socket unavailable: %@", error.localizedDescription)
        }
        // only for the installed app: a build that is being tried must not take the command
        if Bundle.main.bundlePath.hasPrefix("/Applications/") { AgentCommand(helper: helper.path).linkCommandLine() }
        main.browsers.refreshExtension()
        startAutoFill()
        startRaycast(home: home)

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
        if main.welcome.active {
            window.show()
            if Settings.isGranting { main.grantAll() }
        } else if main.needsSetup {
            window.show()
            window.showSettings(.access)
            if Settings.isGranting { main.grantAll() }
        } else if !atLogin {
            window.show()
        }
        if let sender = connectSender { main.browsers.askedToConnect(by: sender) }
    }

    /// enpass-companion://connect, opened by the extension when the browser cannot reach the app yet.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.host() == "connect" }) else { return }
        let pid = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let sender = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL?.deletingPathExtension().lastPathComponent }
        if main == nil { connectSender = .some(sender) } else { main.browsers.askedToConnect(by: sender) }
    }

    private func startRaycast(home: URL) {
        let link = RaycastLink(model: model, main: main, grants: agentService.grants)
        link.service.onOpen = { [weak self] in RunLoop.main.perform { self?.window.show() } }
        link.service.onUnlock = { [weak self] in self?.askToUnlock() }
        let server = AgentServer(path: home.appendingPathComponent("raycast.sock").path, raycast: link.service)
        do {
            try server.start()
            raycast = link
            raycastServer = server
        } catch {
            NSLog("Raycast socket unavailable: %@", error.localizedDescription)
        }
    }

    /// Only in a build signed for AutoFill.
    private func startAutoFill() {
        guard let path = AutoFill.socket(), let identifier = Bundle.main.bundleIdentifier,
              let peer = SignedPeer(identifier: AutoFill.extensionIdentifier(app: identifier)) else { return }
        let client = model.client
        let service = AutoFillService(unlocked: { client.isUnlocked }, items: client.list, secret: { uuid, field in
            try field == "totp" ? client.oneTimeCode(uuid: uuid).code : client.secret(uuid: uuid)
        })
        service.onOpen = { [weak self] in RunLoop.main.perform { self?.window.show() } }
        service.onUnlock = { [weak self] in self?.askToUnlock() }
        service.onFill = { [weak self] item, field in
            RunLoop.main.perform {
                self?.model.used(item.uuid)
                self?.main.record(AccessRecord(time: Date(), identity: AgentIdentity(name: "AutoFill của macOS"), title: item.title,
                                               field: field.rawValue, outcome: .reused))
            }
        }
        let server = AgentServer(path: path, peer: peer, autoFill: service)
        do {
            try server.start()
            autoFillServer = server
        } catch {
            NSLog("AutoFill socket unavailable: %@", error.localizedDescription)
        }
        let suggestions = main.autoFill
        model.itemsRead = suggestions.publish
        suggestions.refresh()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // it may just have been turned on in System Settings
        if autoFillServer != nil { main.autoFill.refresh() }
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
        browserServer?.stop()
        autoFillServer?.stop()
        raycastServer?.stop()
        model?.client.lock()
    }

    private func buildMainMenu() {
        let bar = NSMenu()
        func submenu(_ title: String, _ entries: [(String, Selector?, String)]) {
            let menu = NSMenu(title: title)
            for (name, action, key) in entries {
                let item = action.map { NSMenuItem(title: name, action: $0, keyEquivalent: key) } ?? .separator()
                if [#selector(showSettings), #selector(copySelection), #selector(focusSearch)].contains(action) { item.target = self }
                menu.addItem(item)
            }
            let holder = NSMenuItem()
            holder.submenu = menu
            bar.addItem(holder)
        }
        submenu("Enpass Companion", [("Cài đặt…", #selector(showSettings), ","), ("", nil, ""), ("Ẩn", #selector(NSApplication.hide(_:)), "h"), ("", nil, ""),
                                     ("Thoát Enpass Companion", #selector(NSApplication.terminate(_:)), "q")])
        submenu("Sửa", [("Cắt", #selector(NSText.cut(_:)), "x"), ("Sao chép", #selector(copySelection), "c"),
                        ("Dán", #selector(NSText.paste(_:)), "v"), ("Chọn tất cả", #selector(NSText.selectAll(_:)), "a"),
                        ("", nil, ""), ("Tìm kiếm", #selector(focusSearch), "k")])
        // what people try first in other apps; hidden items keep their keys
        let find = NSMenuItem(title: "Tìm kiếm", action: #selector(focusSearch), keyEquivalent: "f")
        find.target = self
        find.isHidden = true
        find.allowsKeyEquivalentWhenHidden = true
        bar.items.last?.submenu?.addItem(find)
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
                                ("Quyền macOS…", #selector(showSetup)),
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

    @objc private func focusSearch() {
        if !window.focusSearch() { NSSound.beep() }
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

    /// Touch ID when it is set up, otherwise the window with the password field.
    private func askToUnlock() {
        RunLoop.main.perform {
            guard !self.model.unlocked else { return }
            if self.model.quickUnlock.isEnrolled { self.model.unlockQuickly() } else { self.window.show() }
        }
    }

    /// Runs a dialog on the main thread and waits for its answer, from the socket thread.
    static func onMain<Answer>(_ ask: @escaping () -> Answer) -> Answer {
        var answer: Answer!
        let answered = DispatchSemaphore(value: 0)
        RunLoop.main.perform {
            answer = ask()
            answered.signal()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        answered.wait()
        return answer
    }

    /// Used on the agent socket's thread only. After a reminder nobody answered, agents get an error for a while instead of another.
    private var quietUntil = Date.distantPast

    /// Asks for the vault to be opened and waits, a little shorter than scripts wait for an answer.
    private func remindToUnlock(for caller: Caller) -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        guard Settings.remindForAgents, Date() >= quietUntil, session?["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        let quick = Self.onMain {
            Toast.show("\(caller.identity.name) cần mật khẩu", detail: "Mở khóa vault để tiếp tục")
            self.askToUnlock()
            return self.model.quickUnlock.isEnrolled
        }
        let start = Date()
        while Date().timeIntervalSince(start) < 75 {
            Thread.sleep(forTimeInterval: 0.4)
            // the grants are read by then, too
            let (unlocked, busy) = Self.onMain { (self.model.unlocked, self.model.busy) }
            if unlocked { return true }
            // the system prompt was dismissed
            if quick, !busy, Date().timeIntervalSince(start) > 2 { break }
        }
        quietUntil = Date() + 300
        return false
    }

    private static func askAboutNew(_ title: String, _ login: String, _ caller: Caller, _ grants: GrantStore) -> Bool {
        var dialog = Dialog(picture: .symbol("plus", .blue), title: "\(caller.identity.name) muốn thêm mục “\(title)”",
                            text: "Sửa hoặc xóa mục đang có thì app hỏi riêng từng lần.",
                            buttons: [.init(title: "Cho phép"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Tài khoản", login), ("Chạy trong", caller.identity.via),
                        ("Thư mục", (caller.identity.project as NSString).abbreviatingWithTildeInPath)].filter { !$0.1.isEmpty }
        dialog.rows = [.init(picture: .symbol("1.circle", .blue), title: "Chỉ lần này", detail: "Lần sau lại hỏi."),
                       .init(picture: .symbol("plus.circle", .orange), title: "Luôn cho mọi agent thêm mục mới", detail: "Tắt trong Cài đặt → Agent.")]
        let answer = dialog.ask(visiting: true)
        guard answer.button == 0 else { return false }
        if answer.row == 1 { grants.add(.shared(.adding)) }
        return true
    }

    /// The new pictures beside the entries that get them. Asked every time.
    private static func askAboutIcons(_ changes: [(item: VaultItem, picture: Data)], _ caller: Caller, _ icons: IconStore) -> Bool {
        let replaced = changes.filter { IconLocator.hasOwnPicture($0.item) }.count
        var dialog = Dialog(picture: .symbol("photo.on.rectangle", .blue), title: "\(caller.identity.name) muốn đổi hình \(changes.count) mục",
                            text: "Chỉ hình thay đổi, tài khoản và mật khẩu giữ nguyên. Vault được sao lưu trước khi ghi."
                                + (replaced > 0 ? " \(replaced) mục đang có hình riêng sẽ bị thay." : ""),
                            buttons: [.init(title: "Cho phép"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Chạy trong", caller.identity.via),
                        ("Thư mục", (caller.identity.project as NSString).abbreviatingWithTildeInPath)].filter { !$0.1.isEmpty }
        dialog.rows = changes.map { .init(picture: NSImage(data: $0.picture).map(Dialog.Picture.image) ?? .symbol("questionmark", .gray),
                                          title: $0.item.title, detail: $0.item.login) }
        dialog.choosing = false
        return dialog.ask(icons: icons, visiting: true).button == 0
    }

    /// Every entry on its way to the trash, and where its value stays. Asked every time.
    private static func askAboutTidy(_ list: [(item: VaultItem, kept: VaultItem?)], _ caller: Caller, _ icons: IconStore) -> Bool {
        let single = list.filter { $0.kept == nil }.count
        var dialog = Dialog(picture: .symbol("trash", .orange), title: "\(caller.identity.name) muốn bỏ \(list.count) mục vào thùng rác",
                            text: "Khôi phục được từ thùng rác, không xóa hẳn. Vault được sao lưu trước khi ghi."
                                + (single > 0 ? " \(single) mục không có bản khác giữ cùng giá trị." : ""),
                            buttons: [.init(title: "Bỏ vào thùng rác", role: .destructive), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Chạy trong", caller.identity.via),
                        ("Thư mục", (caller.identity.project as NSString).abbreviatingWithTildeInPath)].filter { !$0.1.isEmpty }
        // those that leave nothing behind first
        dialog.rows = (list.filter { $0.kept == nil } + list.filter { $0.kept != nil }).map { entry in
            .init(picture: .item(entry.item), title: entry.item.title,
                  detail: entry.kept.map { "Cùng giá trị với “\($0.title)”, mục đó được giữ" } ?? "Không có bản khác. \(entry.item.login)")
        }
        dialog.choosing = false
        return dialog.ask(icons: icons, visiting: true).button == 0
    }

    /// What would change, never the values. Asked every time.
    private static func askAboutEdit(_ item: VaultItem, _ changed: [String], _ caller: Caller, _ icons: IconStore) -> Bool {
        var dialog = Dialog(picture: .symbol("pencil", .blue), title: "\(caller.identity.name) muốn sửa “\(item.title)”",
                            text: "Đổi \(changed.joined(separator: ", ")). Vault được sao lưu trước khi ghi.",
                            buttons: [.init(title: "Cho phép"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Chạy trong", caller.identity.via),
                        ("Thư mục", (caller.identity.project as NSString).abbreviatingWithTildeInPath)].filter { !$0.1.isEmpty }
        dialog.rows = [.init(picture: .item(item), title: item.title, detail: item.login)]
        dialog.choosing = false
        return dialog.ask(icons: icons, visiting: true).button == 0
    }

    /// Every entry with its old and new title. Asked every time.
    private static func askAboutRename(_ list: [(item: VaultItem, title: String)], _ caller: Caller, _ icons: IconStore) -> Bool {
        var dialog = Dialog(picture: .symbol("pencil", .blue), title: "\(caller.identity.name) muốn đổi tên \(list.count) mục",
                            text: "Chỉ tên thay đổi. Script gọi tên cũ sẽ không tìm thấy mục nữa, và agent được phép đọc key của script sẽ đọc được các mục này. Vault được sao lưu trước khi ghi.",
                            buttons: [.init(title: "Đổi tên"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Chạy trong", caller.identity.via),
                        ("Thư mục", (caller.identity.project as NSString).abbreviatingWithTildeInPath)].filter { !$0.1.isEmpty }
        dialog.rows = list.map { .init(picture: .item($0.item), title: $0.title, detail: "Tên cũ: \($0.item.title)") }
        dialog.choosing = false
        return dialog.ask(icons: icons, visiting: true).button == 0
    }

    /// Every new entry with the keys that go into it. Asked every time.
    private static func askAboutMerge(_ list: [(title: String, keys: [VaultItem], picture: Data?)], _ caller: Caller, _ icons: IconStore) -> Bool {
        let count = list.reduce(0) { $0 + $1.keys.count }
        var dialog = Dialog(picture: .symbol("square.stack.3d.down.right", .blue), title: "\(caller.identity.name) muốn gộp \(count) key thành \(list.count) mục",
                            text: "Mỗi key thành một trường, giá trị giữ nguyên và script vẫn gọi tên cũ. \(count) mục cũ vào thùng rác, khôi phục được. Vault được sao lưu trước khi ghi.",
                            buttons: [.init(title: "Gộp"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Chạy trong", caller.identity.via),
                        ("Thư mục", (caller.identity.project as NSString).abbreviatingWithTildeInPath)].filter { !$0.1.isEmpty }
        dialog.rows = list.map { set in
            .init(picture: set.picture.flatMap(NSImage.init(data:)).map(Dialog.Picture.image) ?? .item(set.keys[0]), title: set.title,
                  detail: set.keys.map { String($0.title.dropFirst(set.title.count + 1)) }.joined(separator: ", "))
        }
        dialog.choosing = false
        return dialog.ask(icons: icons, visiting: true).button == 0
    }

    /// Called on the socket thread, once for each browser until its permission is taken back.
    private static func askAboutBrowser(_ peer: BrowserPeer) -> Bool {
        var allowed = false
        let answered = DispatchSemaphore(value: 0)
        RunLoop.main.perform {
            allowed = Dialog(picture: .app(peer.name, badge: "key.fill"), title: "Cho phép \(peer.name) điền mật khẩu?",
                             text: "Extension Enpass Companion trong \(peer.name) sẽ lấy được tài khoản, mật khẩu và mã OTP của các mục lưu cho trang đang mở, khi vault đang mở, tìm được tên và tài khoản của mọi mục, và lưu tài khoản khi bạn bấm Lưu.\n\nNgắt quyền trong Cài đặt → Agent → Quyền đã cấp.",
                             buttons: [.init(title: "Cho phép"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1).ask(visiting: true).button == 0
            answered.signal()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        answered.wait()
        return allowed
    }

    /// Called on the socket thread. A run loop block, not `DispatchQueue.main.sync`,
    /// so unlocking and filling keep working while the dialog is open.
    private static func askOnMainThread(_ item: VaultItem, _ field: String, _ caller: Caller, _ icons: IconStore) -> Approval {
        var answer = Approval.deny
        let answered = DispatchSemaphore(value: 0)
        RunLoop.main.perform {
            answer = askApproval(item, field, caller, icons)
            answered.signal()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        answered.wait()
        return answer
    }

    /// The default button refuses, so a stray Return never hands out a secret.
    private static func askApproval(_ item: VaultItem, _ field: String, _ caller: Caller, _ icons: IconStore) -> Approval {
        let what = ["password": "mật khẩu", "totp": "mã OTP"][field] ?? "tài khoản"
        let who = caller.identity
        var dialog = Dialog(picture: .item(item), title: "\(who.name) xin đọc \(what) của “\(item.title)”",
                            buttons: [.init(title: "Cho phép"), .init(title: "Từ chối")], onReturn: 1, onEscape: 1)
        dialog.facts = [("Tài khoản", item.login), ("Chạy trong", who.via), ("Thư mục", (who.project as NSString).abbreviatingWithTildeInPath),
                        ("Chương trình\n(trong ra ngoài)", caller.chain.joined(separator: "\n"))].filter { !$0.1.isEmpty }
        var answers: [Approval] = [.once]
        if !caller.program.isEmpty {
            answers += [.alwaysEntry, .alwaysAll]
            dialog.rows = [
                .init(picture: .symbol("1.circle", .blue), title: "Chỉ lần này", detail: "Lần sau lại hỏi."),
                .init(picture: .symbol("key", .orange), title: "Luôn cho phép mục này", detail: "Đến khi bạn ngắt quyền."),
                .init(picture: .symbol("exclamationmark.shield", .red), title: "Luôn cho phép mọi mục",
                      detail: "\(who.name) lấy được bất kỳ mục nào theo tên mà không hỏi, đến khi bạn ngắt quyền."),
            ]
        }
        let answer = dialog.ask(icons: icons, visiting: true)
        return answer.button == 0 ? answers[answer.row] : .deny
    }
}
