import AppKit
import Combine
import CompanionCore
import ServiceManagement

enum SettingsTab: Int {
    case general, access, agent
}

enum AgentTab: String, CaseIterable {
    case agents = "Theo agent"
    case grants = "Quyền đã cấp"
    case log = "Nhật ký"
}

enum ItemFilter: Hashable {
    case all, favorites, codes, reused, trash
    case category(String)
    case folder(String)
}

/// State of the main and settings windows.
final class MainModel: ObservableObject {
    @Published var query = ""
    @Published var filter = ItemFilter.all
    @Published var sort = Settings.itemSort { didSet { Settings.itemSort = sort } }
    @Published var sortReversed = Settings.sortReversed { didSet { Settings.sortReversed = sortReversed } }
    @Published var selectedID: String? { didSet { if oldValue != selectedID { preview.show(selectedID) } } }
    @Published private(set) var editor: EditorModel? {
        // typing in the editor counts as using the vault, so it does not lock mid-edit
        didSet { typing = editor?.objectWillChange.sink { [weak self] in self?.app.touch() } }
    }
    private var typing: AnyCancellable?
    @Published private(set) var accessibility = Typer.isTrusted
    @Published private(set) var vaultStatus: VaultLocation.Status?
    @Published private(set) var launchAtLogin = false
    @Published private(set) var recordingShortcut = false
    @Published private(set) var shortcut = Settings.hotKeyLabel
    @Published private(set) var shortcutWorks = true
    @Published var notice = ""
    @Published private(set) var records: [AccessRecord] = []
    @Published private(set) var grants: [Grant] = []
    @Published var agentTab = AgentTab.agents

    let app: AppModel
    let preview: Preview
    /// Nil takes back everything.
    var revokeGrant: (String?) -> Void = { _ in }
    var savedGrants: () -> [Grant] = { [] }
    var openSettings: (SettingsTab) -> Void = { _ in }
    var openVault: () -> Void = {}
    private var poll: Timer?
    private let accessLog: AccessLog
    private var recorder: Any?

    init(app: AppModel) {
        self.app = app
        preview = Preview(client: app.client)
        accessLog = AccessLog(directory: app.home)
        records = accessLog.records
    }

    var needsSetup: Bool { !accessibility || (vaultStatus != nil && vaultStatus != .ready) || !Settings.vaultVerified }

    var vaultFolder: String? { VaultLocation.resolve(chosen: app.vaultPath, home: NSHomeDirectory()) }

    private func items(in filter: ItemFilter) -> [VaultItem] {
        app.items.filter { item in
            switch filter {
            case .trash: return item.trashed
            case .all: return !item.trashed
            case .favorites: return !item.trashed && item.favorite
            case .codes: return !item.trashed && item.hasTOTP
            case .reused: return !item.trashed && item.reused
            case .category(let id): return !item.trashed && item.category == id
            case .folder(let id): return !item.trashed && item.folders.contains(id)
            }
        }
    }

    func count(_ filter: ItemFilter) -> Int { items(in: filter).count }

    var iconCount: String {
        let live = items(in: .all)
        return "\(app.icons.count(live))/\(live.count)"
    }

    var filtered: [VaultItem] {
        let chosen = items(in: filter)
        // while searching, the best match stays on top
        if query.isEmpty { return sort.sorted(chosen, reversed: sortReversed) }
        return Matching.rank(chosen, query: query, context: FrontContext(), limit: chosen.count).map(\.item)
    }

    var filterName: String {
        switch filter {
        case .all: return "Tất cả"
        case .favorites: return "Yêu thích"
        case .codes: return "Có mã OTP"
        case .reused: return "Trùng mật khẩu"
        case .trash: return "Thùng rác"
        case .category(let id): return ItemKind.of(id).name
        case .folder(let id): return app.folders.first { $0.uuid == id }?.title ?? "Thư mục"
        }
    }

    var selected: VaultItem? {
        app.items.first { $0.uuid == selectedID }
    }

    // MARK: window lifecycle

    func appear() {
        refresh()
        poll?.invalidate()
        // permissions are granted in System Settings, so watch for the change
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func disappear() {
        poll?.invalidate()
        stopRecording()
        if editor == nil { preview.clear() }
    }

    func refresh() {
        refreshAgents()
        let trusted = Typer.isTrusted
        if trusted != accessibility { accessibility = trusted }
        let login = SMAppService.mainApp.status == .enabled
        if login != launchAtLogin { launchAtLogin = login }
        if HotKey.shared.isRegistered != shortcutWorks, !recordingShortcut { shortcutWorks = HotKey.shared.isRegistered }
        if preview.detail == nil, editor == nil, app.unlocked, selectedID != nil { preview.show(selectedID) }
        // only read a vault that was read before, so no permission prompt appears unasked
        if Settings.vaultVerified || vaultStatus != nil { checkVault() }
    }

    // MARK: permissions

    func checkVault() {
        let status = vaultFolder.map(VaultLocation.check) ?? .missing
        if status == .ready { Settings.vaultVerified = true }
        if status != vaultStatus { vaultStatus = status }
    }

    func chooseVault() {
        app.chooseVault()
        vaultStatus = nil
        if app.vaultPath != nil { checkVault() }
    }

    func grantAccessibility() {
        Typer.requestTrust()
        openPrivacy("Privacy_Accessibility")
    }

    func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            notice = ""
        } catch {
            notice = "Không đổi được mục đăng nhập: \(error.localizedDescription)"
        }
        refresh()
    }

    // MARK: items

    func copy(_ text: String, what: String) {
        app.copy(text)
        if let selectedID { app.used(selectedID) }
        notice = "Đã sao chép \(what), tự xóa sau \(Settings.clipboardSeconds) giây."
    }

    func newItem(_ kind: ItemKind) {
        app.touch()
        editor = EditorModel(new: kind, client: app.client)
    }

    func edit() {
        guard let detail = preview.detail, !detail.item.trashed else { return }
        app.touch()
        editor = EditorModel(detail, client: app.client)
    }

    /// Opens an entry, ready to be changed.
    func edit(uuid: String) {
        openVault()
        filter = .all
        query = ""
        editor = nil
        selectedID = uuid
        preview.show(uuid)
        edit()
    }

    func cancelEdit() {
        editor = nil
        preview.show(selectedID)
    }

    func save() {
        guard let editor, confirmWriting() else { return }
        do {
            let uuid = try app.client.save(editor.edit())
            self.editor = nil
            app.icons.reset()
            app.reload()
            selectedID = uuid
            preview.show(uuid)
            notice = "Đã lưu."
        } catch {
            editor.error = error.localizedDescription
        }
    }

    func toggleFavorite() {
        guard let detail = preview.detail, confirmWriting() else { return }
        let draft = EditorModel(detail, client: app.client)
        draft.favorite.toggle()
        perform { try app.client.save(draft.edit()) }
    }

    func trash(_ trashed: Bool) {
        guard let uuid = selectedID, confirmWriting() else { return }
        perform { try app.client.setTrashed(uuid: uuid, trashed) }
        selectedID = nil
    }

    func purge() {
        guard let item = selected, item.trashed,
              ask("Xóa vĩnh viễn “\(item.title)”?", "Không hoàn tác được trong app. Bản sao lưu trước khi xóa vẫn còn.", "Xóa vĩnh viễn"),
              confirmWriting() else { return }
        perform { try app.client.purge(uuid: item.uuid) }
        selectedID = nil
    }

    func newFolder() {
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        let alert = NSAlert()
        alert.messageText = "Thư mục mới"
        alert.accessoryView = input
        alert.addButton(withTitle: "Tạo")
        alert.addButton(withTitle: "Hủy")
        alert.window.initialFirstResponder = input
        let title = alert.runModal() == .alertFirstButtonReturn ? input.stringValue : ""
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty, confirmWriting() else { return }
        perform {
            let folder = try app.client.addFolder(title)
            editor?.folders.insert(folder)
        }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
            app.reload()
            if editor == nil { preview.reload() }
            notice = ""
        } catch {
            notice = error.localizedDescription
            _ = ask("Không ghi được vào vault", error.localizedDescription, "Đóng")
        }
    }

    private func ask(_ title: String, _ text: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Hủy")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Shown once, before the first change ever made to a vault.
    private func confirmWriting() -> Bool {
        app.touch()
        if Settings.writeAcknowledged { return true }
        let accepted = ask("Lần đầu ghi vào vault",
                           "Mỗi lần ghi, app sao lưu vault trước vào thư mục backups. App Enpass chưa được kiểm chứng là sẽ đọc và đồng bộ đúng dữ liệu do app này ghi, nên hãy thử trên một mục không quan trọng rồi mở Enpass kiểm tra.",
                           "Tôi hiểu, cho ghi")
        Settings.writeAcknowledged = accepted
        return accepted
    }

    func openBackups() {
        try? FileManager.default.createDirectory(at: app.backupDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(app.backupDirectory)
    }

    func locked() {
        editor = nil
        selectedID = nil
        preview.clear()
        query = ""
        filter = .all
        notice = ""
    }

    // MARK: agent history

    func record(_ record: AccessRecord) {
        accessLog.add(record)
        records = accessLog.records
        refreshAgents()
    }

    func clearRecords() {
        accessLog.clear()
        records = []
    }

    func refreshAgents() {
        let current = savedGrants()
        if current != grants { grants = current }
    }

    // MARK: shortcut

    func startRecording() {
        stopRecording()
        recordingShortcut = true
        HotKey.shared.unregister()
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.capture(event)
            return nil
        }
    }

    func stopRecording() {
        guard recordingShortcut else { return }
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        recordingShortcut = false
        shortcutWorks = HotKey.shared.register(keyCode: Settings.hotKeyCode, modifiers: Settings.hotKeyModifiers)
    }

    private func capture(_ event: NSEvent) {
        if event.keyCode == 53 { // esc cancels
            stopRecording()
            return
        }
        let flags = event.modifierFlags
        var modifiers = 0
        var symbols = ""
        for (flag, carbon, symbol) in [(NSEvent.ModifierFlags.control, 4096, "⌃"), (.option, 2048, "⌥"), (.shift, 512, "⇧"), (.command, 256, "⌘")]
        where flags.contains(flag) {
            modifiers |= carbon
            symbols += symbol
        }
        guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else {
            notice = "Phím tắt cần có ⌘, ⌥ hoặc ⌃."
            return
        }
        let names: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥"]
        let label = symbols + (names[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "?").uppercased())
        if HotKey.shared.register(keyCode: Int(event.keyCode), modifiers: modifiers) {
            Settings.hotKeyCode = Int(event.keyCode)
            Settings.hotKeyModifiers = modifiers
            Settings.hotKeyLabel = label
            shortcut = label
            notice = ""
        } else {
            notice = "\(label) đang bị chỗ khác dùng."
        }
        stopRecording()
    }
}
