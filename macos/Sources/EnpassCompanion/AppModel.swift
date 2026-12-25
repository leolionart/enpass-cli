import AppKit
import CompanionCore

final class AppModel: ObservableObject {
    enum Fill {
        case password
        case login
        case loginAndPassword
        case code
    }

    @Published private(set) var unlocked = false
    @Published private(set) var busy = false
    @Published var message = ""
    /// macOS refused to let the app read the vault folder.
    @Published private(set) var blocked = false
    @Published var query = "" { didSet { refresh() } }
    @Published var password = ""
    @Published var enableQuickUnlock = false
    @Published private(set) var results: [RankedItem] = []
    @Published var selection = 0 { didSet { syncPreview() } }
    @Published private(set) var context = FrontContext()
    @Published private(set) var focusToken = 0
    @Published private(set) var items: [VaultItem] = []
    @Published private(set) var quickEnrolled = false
    @Published private(set) var vaultPath: String?
    @Published private(set) var folders: [VaultFolder] = []

    let client: HelperClient
    let icons: IconStore
    /// What the quick panel shows next to its list.
    let preview: Preview
    /// Set while the panel is on screen, so nothing is read or ticking otherwise.
    var panelVisible = false { didSet { syncPreview() } }
    private(set) var quickUnlock: QuickUnlock
    let home: URL
    var closePanel: () -> Void = {}
    var stateChanged: (Bool) -> Void = { _ in }
    var unlockEnded: () -> Void = {}

    private var targetPID: pid_t?
    private var idleTimer: Timer?
    private let usage: UsageLog

    init(helper: URL, home: URL, vaultPath: String?) {
        self.home = home
        usage = UsageLog(directory: home)
        self.vaultPath = vaultPath
        client = HelperClient(executable: helper, vaultPath: vaultPath, backupDirectory: home.appendingPathComponent("backups"))
        icons = IconStore(client: client, folder: home.appendingPathComponent("icons"))
        preview = Preview(client: client)
        quickUnlock = QuickUnlock(directory: home, vault: vaultPath ?? "default")
        quickEnrolled = quickUnlock.isEnrolled
    }

    /// Shows the macOS folder dialog and switches to the vault found there.
    func chooseVault() {
        let dialog = NSOpenPanel()
        dialog.title = "Chọn thư mục chứa vault Enpass"
        dialog.message = "Chọn thư mục có file vault.enpassdb (hoặc thư mục Enpass / Vaults chứa nó)."
        dialog.prompt = "Dùng thư mục này"
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.showsHiddenFiles = true
        if let current = VaultLocation.resolve(chosen: vaultPath, home: NSHomeDirectory()) {
            dialog.directoryURL = URL(fileURLWithPath: current)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard dialog.runModal() == .OK, let folder = dialog.url?.path else { return }
        guard let found = VaultLocation.normalize(folder) else {
            message = "Thư mục đó không có file vault.enpassdb."
            let alert = NSAlert()
            alert.messageText = message
            alert.informativeText = folder
            alert.runModal()
            return
        }
        use(vault: found)
    }

    func use(vault path: String?) {
        lock()
        Settings.vaultPath = path
        Settings.vaultVerified = false
        vaultPath = path
        client.use(vaultPath: path)
        quickUnlock = QuickUnlock(directory: home, vault: path ?? "default")
        quickEnrolled = quickUnlock.isEnrolled
        message = ""
        blocked = false
    }

    func forgetQuickUnlock() {
        quickUnlock.forget()
        quickEnrolled = false
    }

    var backupDirectory: URL { home.appendingPathComponent("backups") }

    private func syncPreview() {
        if panelVisible && unlocked { preview.show(selected?.uuid) } else { preview.clear() }
    }

    var selected: VaultItem? {
        results.indices.contains(selection) ? results[selection].item : nil
    }

    func prepare(context: FrontContext, pid: pid_t?) {
        self.context = context
        targetPID = pid
        message = ""
        password = ""
        query = ""
        focusToken += 1
        if unlocked {
            reload()
        } else if quickUnlock.isEnrolled {
            unlockQuickly()
        }
    }

    func move(_ offset: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + offset + results.count) % results.count
    }

    func unlockWithPassword() {
        let typed = password
        guard !typed.isEmpty, !busy else { return }
        let remember = enableQuickUnlock
        perform { [client, quickUnlock] in
            try client.unlock(password: typed)
            if remember { try quickUnlock.enroll(password: typed) }
        }
    }

    func unlockQuickly() {
        guard !busy else { return }
        perform { [client, quickUnlock] in
            let stored = try quickUnlock.password(reason: "mở khóa vault Enpass")
            do {
                try client.unlock(password: stored)
            } catch {
                // the master password changed since it was stored
                quickUnlock.forget()
                throw error
            }
        }
    }

    private func perform(_ unlock: @escaping () throws -> Void) {
        busy = true
        message = "Đang mở khóa…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: String?
            do { try unlock() } catch { failure = error.localizedDescription }
            DispatchQueue.main.async { self?.finishUnlock(failure) }
        }
    }

    private func finishUnlock(_ failure: String?) {
        busy = false
        password = ""
        // enrolling can fail after the vault itself opened
        unlocked = client.isUnlocked
        quickEnrolled = quickUnlock.isEnrolled
        if unlocked { Settings.vaultVerified = true }
        message = failure ?? ""
        blocked = failure != nil
            && VaultLocation.resolve(chosen: vaultPath, home: NSHomeDirectory()).map(VaultLocation.check) == .denied
        if blocked {
            message = "macOS đang chặn app đọc thư mục vault. Bật EnpassCompanion trong Full Disk Access, rồi thoát và mở lại app."
        }
        focusToken += 1
        stateChanged(unlocked)
        unlockEnded()
        if unlocked { reload() }
    }

    func reload() {
        do {
            items = usage.apply(to: try client.list())
            folders = try client.folders()
            touch()
            refresh()
        } catch {
            lock()
            message = error.localizedDescription
        }
    }

    private func refresh() {
        let live = items.filter { !$0.trashed }
        results = Matching.rank(live, query: query, context: context, limit: 50)
        selection = 0
    }

    func fill(_ fill: Fill) {
        guard let item = selected else { return }
        guard let pid = targetPID else {
            message = "Không có ô nhập nào phía sau. Bấm ⌘C để sao chép."
            return
        }
        guard Typer.isTrusted else {
            message = "Chưa có quyền Accessibility. Cấp quyền rồi mở lại, hoặc bấm ⌘C để sao chép."
            Typer.requestTrust()
            return
        }
        let needsPassword = fill == .password || fill == .loginAndPassword
        if needsPassword && !item.hasPassword {
            message = "Mục này không có mật khẩu."
            return
        }
        do {
            var steps: [Typer.Step] = []
            if fill == .login || fill == .loginAndPassword { steps.append(.text(item.login)) }
            if fill == .loginAndPassword { steps.append(.tab) }
            if needsPassword { steps.append(.text(try client.secret(uuid: item.uuid))) }
            if fill == .code { steps.append(.text(try client.oneTimeCode(uuid: item.uuid).code)) }
            // leave the code ready for the next step of the sign-in
            let next = needsPassword && item.hasTOTP && Settings.copyCodeAfterFill ? try? client.oneTimeCode(uuid: item.uuid).code : nil
            used(item.uuid)
            closePanel()
            NSRunningApplication(processIdentifier: pid)?.activate()
            Typer.type(steps, into: pid) { complete in
                if !complete { NSSound.beep() }
                if complete, let next { Clipboard.copy(next) }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func copyPassword() {
        guard let item = selected, item.hasPassword, let secret = secret(of: item) else { return }
        Clipboard.copy(secret)
        used(item.uuid)
        closePanel()
    }

    func copyCode() {
        guard let item = selected, item.hasTOTP else { return }
        do {
            Clipboard.copy(try client.oneTimeCode(uuid: item.uuid).code)
            used(item.uuid)
            closePanel()
        } catch {
            message = error.localizedDescription
        }
    }

    /// Remembers a fill or copy, for the "recently used" and "most used" orders.
    func used(_ uuid: String) {
        usage.record(uuid)
        if let index = items.firstIndex(where: { $0.uuid == uuid }) {
            items[index].usageCount += 1
            items[index].lastUsed = Int64(Date().timeIntervalSince1970)
        }
        touch()
    }

    func copy(_ text: String) {
        Clipboard.copy(text)
        touch()
    }

    func secret(of item: VaultItem) -> String? {
        touch()
        do {
            return try client.secret(uuid: item.uuid)
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    func lock() {
        idleTimer?.invalidate()
        client.lock()
        items = []
        folders = []
        results = []
        preview.clear()
        icons.reset()
        query = ""
        password = ""
        unlocked = false
        focusToken += 1
        stateChanged(false)
    }

    func touch() {
        guard unlocked else { return }
        idleTimer?.invalidate()
        if Settings.keepUnlocked { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(Settings.autoLockMinutes * 60), repeats: false) { [weak self] _ in
            self?.lock()
            self?.closePanel()
        }
    }
}
