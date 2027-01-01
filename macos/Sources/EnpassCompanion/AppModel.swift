import AppKit
import CompanionCore

final class AppModel: ObservableObject {
    enum Fill {
        case password
        /// Whatever of account and password the page in front has a field for; elsewhere the password.
        case signIn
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
    @Published var shortcuts = Settings.shortcuts {
        didSet {
            Settings.shortcuts = shortcuts
            shortcutsChanged()
        }
    }
    var shortcutsChanged: () -> Void = {}
    @Published var password = ""
    @Published var enableQuickUnlock = false
    @Published private(set) var results: [RankedItem] = []
    @Published var selection = 0 { didSet { syncPreview() } }
    @Published private(set) var context = FrontContext()
    @Published private(set) var focusToken = 0
    @Published private(set) var items: [VaultItem] = [] {
        didSet {
            itemsVersion += 1
            index = SearchIndex(items, reusing: index)
        }
    }
    /// Lets lists made from the entries be kept until the entries change.
    private(set) var itemsVersion = 0
    private(set) var index = SearchIndex([])
    @Published private(set) var quickEnrolled = false
    @Published private(set) var vaultPath: String?
    @Published private(set) var folders: [VaultFolder] = []

    let client: HelperClient
    let icons: IconStore
    /// What the quick panel shows next to its list.
    let preview: Preview
    /// Set while the panel is on screen, so nothing is read or ticking otherwise.
    var panelVisible = false {
        didSet {
            syncPreview()
            // after the preview, which would otherwise wait for the whole list to be read
            if panelVisible, unlocked { reload() }
        }
    }
    private(set) var quickUnlock: QuickUnlock
    let home: URL
    let helper: URL
    var closePanel: () -> Void = {}
    var needsAccessibility: () -> Void = {}
    var needsVaultAccess: () -> Void = {}
    var stateChanged: (Bool) -> Void = { _ in }
    var unlockEnded: () -> Void = {}
    /// The entries of the open vault as just read; empty after switching to another vault.
    var itemsRead: ([VaultItem]) -> Void = { _ in }

    private var targetPID: pid_t?
    private var idleTimer: Timer?
    private let usage: UsageLog
    private let reader = DispatchQueue(label: "vault-reader", qos: .userInitiated)
    /// Changes when the vault is locked, so a list read before that is dropped.
    private var session = 0

    init(helper: URL, home: URL, vaultPath: String?) {
        self.home = home
        self.helper = helper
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
            _ = Dialog(picture: .symbol("folder.badge.questionmark", .orange), title: message, text: folder,
                       buttons: [.init(title: "Đóng")], onReturn: 0, onEscape: 0).ask()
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
        itemsRead([])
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

    private func syncPreview(changed: Bool = false) {
        guard panelVisible && unlocked else { return preview.clear() }
        // typing often keeps the same entry on top
        if changed || selected == nil || preview.detail?.item.uuid != selected?.uuid { preview.show(selected?.uuid) }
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
        if !unlocked, quickUnlock.isEnrolled { unlockQuickly() }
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
            self?.repairPictures()
            // read here too, so the list never shows up empty first
            let contents = self.flatMap { $0.client.isUnlocked ? $0.read() : nil }
            DispatchQueue.main.async { self?.finishUnlock(failure, contents) }
        }
    }

    /// Before anything is read or synced. A failure is only reported: the vault itself is open and fine.
    private func repairPictures() {
        guard client.isUnlocked else { return }
        let result = Result { try client.repairPictures() }
        DispatchQueue.main.async {
            switch result {
            case .success(0): break
            case .success(let count): Toast.show("Đã sửa \(count) hình để Enpass đọc được", detail: "Vault đã được sao lưu trước khi sửa")
            case .failure(let error): Toast.show("Chưa sửa được hình làm Enpass bị crash", detail: error.localizedDescription, failed: true)
            }
        }
    }

    private func finishUnlock(_ failure: String?, _ contents: Result<Contents, Error>?) {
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
            message = "macOS đang chặn app đọc thư mục vault. Bấm nút dưới đây để cấp quyền."
        }
        focusToken += 1
        stateChanged(unlocked)
        unlockEnded()
        if unlocked, let contents { show(contents) }
    }

    private typealias Contents = (items: [VaultItem], folders: [VaultFolder])

    private func read() -> Result<Contents, Error> {
        Result { (try client.list(), try client.folders()) }
    }

    /// Reads the vault again without holding up the interface.
    func reload() {
        let current = session
        reader.async { [weak self] in
            guard let contents = self?.read() else { return }
            DispatchQueue.main.async {
                if let self, self.unlocked, self.session == current { self.show(contents) }
            }
        }
    }

    private func show(_ contents: Result<Contents, Error>) {
        switch contents {
        case .success(let read):
            let latest = usage.apply(to: read.items)
            if folders != read.folders { folders = read.folders }
            touch()
            itemsRead(latest)
            guard latest != items else { return }
            items = latest
            refresh(keepSelection: true)
        case .failure(let error):
            lock()
            message = error.localizedDescription
        }
    }

    private func refresh(keepSelection: Bool = false) {
        let current = keepSelection ? selected?.uuid : nil
        let ranked = index.rank(query: query, context: context, limit: 50) { !$0.trashed }
        if ranked != results { results = ranked }
        // the entry about to be filled must not change under the user's hands
        selection = current.flatMap { uuid in results.firstIndex { $0.id == uuid } } ?? 0
        if keepSelection { syncPreview(changed: true) }
    }

    func fill(_ fill: Fill) {
        guard let item = selected else { return }
        guard let pid = targetPID else {
            message = "Không có ô nhập nào phía sau. Bấm \(shortcuts[.copyPassword].label) để sao chép."
            return
        }
        guard Typer.isTrusted else {
            message = "Chưa có quyền Accessibility. Cấp quyền rồi điền lại, hoặc bấm \(shortcuts[.copyPassword].label) để sao chép."
            needsAccessibility()
            return
        }
        if let problem = type(fill, of: item, into: pid, starting: closePanel) { message = problem }
    }

    /// Returns why nothing is typed, nil when it is under way. `launcher` is the app the user chose in, which must first
    /// give the keyboard back.
    func type(_ fill: Fill, of item: VaultItem, into pid: pid_t, after launcher: String? = nil, starting: () -> Void = {}) -> String? {
        let needsPassword = [.password, .signIn, .loginAndPassword].contains(fill)
        if needsPassword && !item.hasPassword {
            return item.hasPasskey ? "Mục này chỉ có passkey. Trong trình duyệt, hãy bấm nút đăng nhập bằng passkey của trang." : "Mục này không có mật khẩu."
        }
        if fill == .login && item.login.isEmpty { return "Mục này không có tài khoản." }
        if fill == .code && !item.hasTOTP { return "Mục này không có mã OTP." }
        do {
            // for a place whose fields cannot be told apart: where the caret is
            var steps: [Typer.Step] = []
            if fill == .login || fill == .loginAndPassword { steps.append(.text(item.login)) }
            if fill == .loginAndPassword { steps.append(.tab) }
            let password = needsPassword ? try client.secret(uuid: item.uuid) : nil
            if let password { steps.append(.text(password)) }
            if fill == .code { steps.append(.text(try client.oneTimeCode(uuid: item.uuid).code)) }
            used(item.uuid)
            starting()
            NSRunningApplication(processIdentifier: pid)?.activate()
            let isBrowser = NSRunningApplication(processIdentifier: pid).map(FrontApp.isBrowser) ?? false
            var typedPassword = needsPassword, problem: String?
            Typer.type(into: pid, after: launcher) {
                guard let password else { return steps }
                switch Self.find(fill, login: item.login, password: password, in: pid, isBrowser: isBrowser) {
                case .caret: return steps
                case .fields(let found, let withPassword):
                    typedPassword = withPassword
                    return found
                case .nowhere(let reason):
                    problem = reason
                    return nil
                }
            } completion: { [weak self] complete in
                if !complete {
                    NSSound.beep()
                    if let problem { Toast.show(problem, detail: item.title) }
                }
                if complete, typedPassword { self?.copyNextCode(of: item) }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Leaves the code ready for the next step of the sign-in. Made only now: finding the fields and typing take
    /// seconds, in which an earlier one may run out.
    private func copyNextCode(of item: VaultItem) {
        guard item.hasTOTP, Settings.copyCodeAfterFill else { return }
        do {
            if Clipboard.copy(try client.oneTimeCode(uuid: item.uuid).code) {
                Toast.show("Đã điền, mã OTP đã được sao chép", detail: item.title)
            } else {
                Toast.show("Đã điền nhưng chưa chép được mã OTP", detail: item.title, failed: true)
            }
        } catch {
            Toast.show("Đã điền nhưng chưa chép được mã OTP", detail: error.localizedDescription, failed: true)
        }
    }

    private enum Place {
        case caret
        case fields([Typer.Step], withPassword: Bool)
        case nowhere(String)
    }

    /// Where on the page in front the account and password go. Off the main thread: a browser may need a moment to describe the page.
    private static func find(_ fill: Fill, login: String, password: String, in pid: pid_t, isBrowser: Bool) -> Place {
        var page = SignInFields.read(pid)
        if isBrowser, case .unreadable = page {
            SignInFields.wake(pid)
            let deadline = Date().addingTimeInterval(4)
            while case .unreadable = page, Date() < deadline {
                usleep(200_000)
                page = SignInFields.read(pid)
            }
        }
        guard case .fields(let loginField, let passwordField, let focusInPage) = page else {
            return isBrowser && fill == .signIn ? .nowhere("Trình duyệt chưa cho app đọc ô trên trang") : .caret
        }
        var steps: [Typer.Step] = []
        if fill != .password, let loginField, !login.isEmpty { steps += [.field(loginField), .text(login)] }
        if let passwordField { steps += [.field(passwordField), .text(password)] }
        if !steps.isEmpty { return .fields(steps, withPassword: passwordField != nil) }
        // the address bar would send it to a search engine
        if fill == .signIn || !focusInPage { return .nowhere("Không thấy ô đăng nhập trên trang") }
        return .caret
    }

    func copyPassword() {
        finishCopy { copyPassword(of: $0) }
    }

    func copyCode() {
        finishCopy { copyCode(of: $0) }
    }

    /// The panel stays open, with the reason, when nothing was copied.
    private func finishCopy(_ copy: (VaultItem) -> String?) {
        let problem = selected.map(copy) ?? "Chưa chọn mục nào."
        if let problem {
            message = problem
            NSSound.beep()
        } else {
            closePanel()
        }
    }

    /// Returns why nothing was copied, nil when it was.
    func copyPassword(of item: VaultItem) -> String? {
        guard item.hasPassword else { return "Mục này không có mật khẩu để sao chép." }
        return copy("mật khẩu", of: item) { try client.secret(uuid: item.uuid) }
    }

    func copyCode(of item: VaultItem) -> String? {
        guard item.hasTOTP else { return "Mục này không có mã OTP để sao chép." }
        return copy("mã OTP", of: item) { try client.oneTimeCode(uuid: item.uuid).code }
    }

    private func copy(_ what: String, of item: VaultItem, _ value: () throws -> String) -> String? {
        do {
            let text = try value()
            if copy(text, what: what, of: item) { used(item.uuid) }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Remembers a fill or copy, for the "recently used" and "most used" orders.
    func used(_ uuid: String) {
        usage.record(uuid)
        if let index = items.firstIndex(where: { $0.uuid == uuid }) {
            var item = items[index]
            item.usageCount += 1
            item.lastUsed = Int64(Date().timeIntervalSince1970)
            items[index] = item
        }
        touch()
    }

    /// Every copy ends in a toast, so it is never a guess whether it worked.
    @discardableResult
    func copy(_ text: String, what: String, of item: VaultItem?) -> Bool {
        touch()
        let copied = Clipboard.copy(text)
        if copied {
            Toast.show("Đã sao chép \(what)", detail: [item?.title ?? "", "tự xóa sau \(Settings.clipboardSeconds) giây"]
                .filter { !$0.isEmpty }.joined(separator: " · "))
        } else {
            Toast.show("Không sao chép được \(what)", failed: true)
        }
        return copied
    }

    func lock() {
        idleTimer?.invalidate()
        session += 1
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
