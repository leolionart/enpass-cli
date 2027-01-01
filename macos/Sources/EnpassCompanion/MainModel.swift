import AppKit
import Combine
import CompanionCore
import ServiceManagement
import SwiftUI

enum AgentTab: String, CaseIterable {
    case access = "Quyền"
    case agents = "Theo agent"
    case log = "Nhật ký"
}

enum ItemFilter: Hashable {
    case all, favorites, codes, passkeys, reused, trash
    case category(String)
    case folder(String)
}

/// State of the main and settings windows.
final class MainModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    /// What the list shows: `query`, once typing pauses. Rebuilding a long list on every key is what lags.
    @Published private(set) var searched = "" { didSet { if searched != oldValue { selectOne() } } }
    private var searching: DispatchWorkItem?
    @Published var filter = ItemFilter.all { didSet { if filter != oldValue { selectOne() } } }
    @Published var sort = Settings.itemSort { didSet { Settings.itemSort = sort } }
    @Published var sortReversed = Settings.sortReversed { didSet { Settings.sortReversed = sortReversed } }
    /// What is marked in the list, one entry or several.
    @Published var selection: Set<String> = [] {
        didSet {
            let before = oldValue.count == 1 ? oldValue.first : nil
            if before != selectedID { preview.show(selectedID) }
        }
    }
    /// The entry shown beside the list; none while several are marked.
    var selectedID: String? {
        get { selection.count == 1 ? selection.first : nil }
        set { selection = newValue.map { [$0] } ?? [] }
    }
    /// Several marked entries are for this list only: a change must never reach entries out of sight.
    private func selectOne() { if selection.count > 1 { selection = [] } }
    @Published private(set) var editor: EditorModel? {
        // typing in the editor counts as using the vault, so it does not lock mid-edit
        didSet { typing = editor?.objectWillChange.sink { [weak self] in self?.app.touch() } }
    }
    private var typing: AnyCancellable?
    @Published private(set) var accessibility = Typer.isTrusted
    @Published private(set) var vaultStatus: VaultLocation.Status?
    @Published private(set) var launchAtLogin = false
    /// The action waiting for its new keys.
    @Published private(set) var recording: ShortcutAction?
    @Published private(set) var shortcutNotice = ""
    @Published private(set) var shortcutWorks = true
    @Published private(set) var records: [AccessRecord] = []
    @Published private(set) var grants: [Grant] = []
    @Published var settingsTab = SettingsTab.general
    /// Switched on here, but still off in System Settings.
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var loginNotice = ""
    @Published private(set) var backups: (count: Int, last: Date?) = (0, nil)
    @Published var agentTab = AgentTab.access
    @Published var agentLogProblems = false
    @Published var agentNotice = ""
    /// Why agents cannot reach the app at all.
    @Published var agentProblem = ""

    let app: AppModel
    let browsers: BrowserModel
    let autoFill = AutoFillModel()
    let sync: SyncModel
    private var newVaultWindow: NSWindow?
    let welcome: WelcomeModel
    let preview: Preview
    /// Nil takes back everything.
    var revokeGrant: (String?) -> Void = { _ in }
    var savedGrants: () -> [Grant] = { [] }
    /// Nil asks about everything again.
    var shareWithAgents: (Grant.Shared?) -> Void = { _ in }
    var allowAdding: () -> Void = {}
    var openSettings: (SettingsTab) -> Void = { _ in }
    var openVault: () -> Void = {}
    private var poll: Timer?
    private let accessLog: AccessLog
    private var recorder: Any?

    init(app: AppModel) {
        self.app = app
        browsers = BrowserModel(home: app.home, helper: app.helper)
        sync = SyncModel(app: app)
        welcome = WelcomeModel()
        preview = Preview(client: app.client)
        accessLog = AccessLog(directory: app.home)
        records = accessLog.records
        welcome.main = self
    }

    var needsSetup: Bool { !accessibility || (vaultStatus != nil && vaultStatus != .ready) || !Settings.vaultVerified }

    var vaultFolder: String? { VaultLocation.resolve(chosen: app.vaultPath, home: NSHomeDirectory()) }

    private static func matches(_ item: VaultItem, _ filter: ItemFilter) -> Bool {
        switch filter {
        case .trash: return item.trashed
        case .all: return !item.trashed
        case .favorites: return !item.trashed && item.favorite
        case .codes: return !item.trashed && item.hasTOTP
        case .passkeys: return !item.trashed && item.hasPasskey
        case .reused: return !item.trashed && item.reused
        case .category(let id): return !item.trashed && item.category == id
        case .folder(let id): return !item.trashed && item.folders.contains(id)
        }
    }

    // Views ask for these several times per redraw, so they are kept until what they depend on changes.
    private var counts: (version: Int, values: [ItemFilter: Int]) = (-1, [:])
    private struct ListKey: Equatable {
        let version: Int
        let filter: ItemFilter
        let query: String
        let sort: ItemSort
        let reversed: Bool
    }
    private var list: (key: ListKey, items: [VaultItem])?

    func count(_ filter: ItemFilter) -> Int {
        if counts.version != app.itemsVersion {
            var values: [ItemFilter: Int] = [:]
            for item in app.items {
                if item.trashed {
                    values[.trash, default: 0] += 1
                    continue
                }
                values[.all, default: 0] += 1
                if item.favorite { values[.favorites, default: 0] += 1 }
                if item.hasTOTP { values[.codes, default: 0] += 1 }
                if item.hasPasskey { values[.passkeys, default: 0] += 1 }
                if item.reused { values[.reused, default: 0] += 1 }
                values[.category(item.category), default: 0] += 1
                for folder in Set(item.folders) { values[.folder(folder), default: 0] += 1 }
            }
            counts = (app.itemsVersion, values)
        }
        return counts.values[filter] ?? 0
    }

    var iconCount: String {
        let live = app.items.filter { !$0.trashed }
        return "\(app.icons.count(live))/\(live.count)"
    }

    var filtered: [VaultItem] {
        let key = ListKey(version: app.itemsVersion, filter: filter, query: searched, sort: sort, reversed: sortReversed)
        if let list, list.key == key { return list.items }
        let found: [VaultItem]
        if searched.isEmpty {
            found = sort.sorted(app.items.filter { Self.matches($0, filter) }, reversed: sortReversed)
        } else if sort != .name || sortReversed {
            found = app.index.find(query: searched, sort: sort, reversed: sortReversed) { Self.matches($0, filter) }
        } else {
            // by name is what the list starts with: a search then has the best match on top
            found = app.index.rank(query: searched, context: FrontContext(), limit: .max) { Self.matches($0, filter) }.map(\.item)
        }
        list = (key, found)
        return found
    }

    private func scheduleSearch() {
        searching?.cancel()
        if query.isEmpty {
            searched = ""
            return
        }
        let apply = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.searched = self.query
        }
        searching = apply
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: apply)
    }

    /// The entry just saved here, until the list has scrolled to where it is now.
    private var saved: String?
    func takeSaved() -> String? {
        defer { saved = nil }
        return saved == selectedID ? saved : nil
    }

    /// Changes when the list shows other rows or another order, not when an entry in it changes.
    var listID: [AnyHashable] { [filter, searched, sort, sortReversed] }

    var filterName: String {
        switch filter {
        case .all: return "Tất cả"
        case .favorites: return "Yêu thích"
        case .codes: return "Có mã OTP"
        case .passkeys: return "Có passkey"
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

    /// `watching` while the settings window shows permissions, which are granted in System Settings.
    func appear(watching: Bool) {
        refresh()
        poll?.invalidate()
        poll = nil
        guard watching else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.3
        poll = timer
    }

    /// The settings window stays, the vault window does not.
    func vaultClosed() {
        if editor == nil { preview.clear() }
    }

    func settingsClosed() {
        stopRecording()
        appear(watching: false)
    }

    func disappear() {
        poll?.invalidate()
        poll = nil
        stopRecording()
        if editor == nil { preview.clear() }
    }

    func refresh() {
        refreshAgents()
        let trusted = Typer.isTrusted
        if trusted != accessibility { accessibility = trusted }
        let status = SMAppService.mainApp.status
        let login = status == .enabled
        if (status == .requiresApproval) != loginNeedsApproval { loginNeedsApproval.toggle() }
        if login != launchAtLogin { launchAtLogin = login }
        if HotKey.shared.isRegistered != shortcutWorks, recording == nil { shortcutWorks = HotKey.shared.isRegistered }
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

    func showGuide() {
        welcome.start()
        openVault()
    }

    /// A vault of this app, without Enpass. The one in use is only closed.
    func makeVault(_ kind: NewVaultModel.Kind) {
        newVaultWindow?.close()
        let model = NewVaultModel(kind: kind, app: app) { [weak self] folder, remote, password in
            guard let self else { return }
            newVaultWindow?.close()
            app.use(vault: folder)
            if let remote { sync.joined(remote) }
            vaultStatus = nil
            checkVault()
            app.password = password
            app.unlockWithPassword()
            openVault()
            Toast.show(remote == nil ? "Đã tạo vault" : "Đã lấy vault về", detail: remote == nil ? "Thêm mục đầu tiên ngay trong app." : "App tự đồng bộ từ giờ.")
        }
        let created = NSWindow(contentViewController: NSHostingController(rootView: NewVaultView(model: model) { [weak self] in self?.newVaultWindow?.close() }))
        created.styleMask = [.titled, .closable]
        created.title = kind == .empty ? "Tạo vault mới" : "Lấy vault từ WebDAV"
        created.isReleasedWhenClosed = false
        created.center()
        newVaultWindow = created
        created.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func chooseVault() {
        Dialog.afterClick { [self] in
            app.chooseVault()
            vaultStatus = nil
            if app.vaultPath != nil { checkVault() }
        }
    }

    /// Asks for each missing permission in turn, and goes on by itself when one is given.
    func grantAll() {
        Settings.isGranting = true
        // reading the vault is what makes macOS ask
        checkVault()
        switch vaultStatus {
        case .ready:
            accessibility = Typer.isTrusted
            if accessibility { finishGranting() } else { grantAccessibility(then: { [weak self] in self?.grantAll() }) }
        case .denied:
            PermissionGuide.show(.fullDisk, granted: { [weak self] in
                self?.checkVault()
                return self?.vaultStatus == .ready
            }, done: { [weak self] given in
                if given { self?.grantAll() } else { Settings.isGranting = false }
            })
        case .missing, nil:
            // the page shows that there is a folder to choose
            Settings.isGranting = false
        }
    }

    func grantAccessibility(then next: @escaping () -> Void = {}) {
        PermissionGuide.show(.accessibility, granted: { Typer.isTrusted }, done: { [weak self] given in
            self?.refresh()
            if given { next() } else { Settings.isGranting = false }
        })
    }

    private func finishGranting() {
        Settings.isGranting = false
        Toast.show("Đã đủ quyền")
        openVault()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginNotice = ""
        } catch {
            loginNotice = "Không đổi được mục đăng nhập: \(error.localizedDescription)"
        }
        refresh()
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: vault

    func unlock() {
        if app.quickEnrolled { app.unlockQuickly() } else { openVault() }
    }

    /// Only the typed master password can be stored, so the vault is opened with it once more.
    func enrollQuickUnlock() {
        Dialog.afterClick { [self] in
            if app.unlocked {
                let unsaved = editor == nil ? "" : " Mục đang sửa dở sẽ mất."
                guard Dialog(picture: .symbol("touchid", .pink), title: "Bật mở khóa bằng \(QuickUnlock.methodName)?",
                             text: "App khóa vault rồi hỏi master password một lần.\(unsaved) Từ lần sau bạn không cần gõ nữa.",
                             buttons: [.init(title: "Hủy"), .init(title: "Tiếp tục")], onReturn: 1, onEscape: 0).ask().button == 1 else { return }
                app.lock()
            }
            app.enableQuickUnlock = true
            openVault()
        }
    }

    func countBackups() {
        // each is named after its time; "cloud" keeps those of the sync file
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: app.backupDirectory.path)) ?? []).filter { $0.hasPrefix("2") }.sorted()
        let last = names.last.flatMap { try? FileManager.default.attributesOfItem(atPath: app.backupDirectory.appendingPathComponent($0).path)[.modificationDate] as? Date }
        backups = (names.count, last)
    }

    // MARK: items

    func copy(_ text: String, what: String) {
        app.copy(text, what: what, of: selected)
        if let selectedID { app.used(selectedID) }
    }

    /// The copy shortcuts on the selected entry.
    func copySelected(code: Bool) {
        guard editor == nil, let item = selected else { return NSSound.beep() }
        if let problem = code ? app.copyCode(of: item) : app.copyPassword(of: item) { Toast.show(problem, failed: true) }
    }

    func newItem(_ kind: ItemKind) {
        app.touch()
        editor = EditorModel(new: kind, client: app.client)
    }

    func edit() {
        guard editor == nil, let detail = preview.detail, !detail.item.trashed else { return }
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
        Dialog.afterClick { [self] in
            guard let editor, confirmWriting() else { return }
            do {
                let uuid = try app.client.save(editor.edit())
                self.editor = nil
                selectedID = uuid
                saved = uuid
                preview.show(uuid)
                app.reload()
                sync.vaultChanged()
                Toast.show("Đã lưu", detail: editor.title)
            } catch {
                editor.error = error.localizedDescription.contains("format is copied from there")
                    ? "Chưa lưu được ảnh riêng: vault chưa có mục nào được gắn ảnh trong app Enpass để app này làm theo. Mở Enpass, đặt ảnh cho một mục bất kỳ rồi lưu lại."
                    : error.localizedDescription
            }
        }
    }

    func toggleFavorite() {
        Dialog.afterClick { [self] in
            guard let detail = preview.detail, confirmWriting() else { return }
            let draft = EditorModel(detail, client: app.client)
            draft.favorite.toggle()
            perform { try app.client.save(draft.edit()) }
        }
    }

    /// Those of `ids` that the list shows, in its order.
    func listed(_ ids: Set<String>) -> [VaultItem] { filtered.filter { ids.contains($0.uuid) } }

    /// Moves entries to the trash or back. Asks before several go, not before they come back.
    func trash(_ trashed: Bool, _ ids: Set<String>? = nil) {
        let items = listed(ids ?? selection).filter { $0.trashed != trashed }
        Dialog.afterClick { [self] in
            guard !items.isEmpty, editor == nil else { return }
            if trashed, items.count > 1 {
                guard ask("Bỏ \(items.count) mục vào thùng rác?", "Khôi phục được trong Thùng rác ở cột bên trái.", "Bỏ vào thùng rác",
                          symbol: "trash", .orange, destructive: true) else { return }
            }
            guard confirmWriting() else { return }
            if perform({ try app.client.change(BulkEdit(uuids: items.map(\.uuid), trashed: trashed)) }) {
                selection.subtract(items.map(\.uuid))
                Toast.show(trashed ? "Đã bỏ vào thùng rác" : "Đã khôi phục", detail: items.count == 1 ? items[0].title : "\(items.count) mục")
            }
        }
    }

    func favorite(_ on: Bool, _ ids: Set<String>) {
        changeListed(ids) { BulkEdit(uuids: $0, favorite: on) }
    }

    func add(_ ids: Set<String>, to folder: VaultFolder) {
        changeListed(ids, done: "Đã thêm vào \(folder.title)") { BulkEdit(uuids: $0, addFolder: folder.uuid) }
    }

    private func changeListed(_ ids: Set<String>, done: String? = nil, _ edit: @escaping ([String]) -> BulkEdit) {
        let uuids = listed(ids).filter { !$0.trashed }.map(\.uuid)
        Dialog.afterClick { [self] in
            guard !uuids.isEmpty, editor == nil, confirmWriting() else { return }
            if perform({ try app.client.change(edit(uuids)) }), let done { Toast.show(done, detail: "\(uuids.count) mục") }
        }
    }

    /// Opens an entry of the list for editing, if wanted with the icons to choose from.
    func edit(_ item: VaultItem, icon: Bool = false) {
        guard editor == nil else { return }
        selectedID = item.uuid
        edit()
        guard icon, let editor else { return }
        // the button the panel hangs from has to be there first
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { editor.choosingIcon = true }
    }

    func purge() {
        Dialog.afterClick { [self] in
            guard let item = selected, item.trashed,
                  ask("Xóa vĩnh viễn “\(item.title)”?", "Không hoàn tác được trong app. Bản sao lưu trước khi xóa vẫn còn.", "Xóa vĩnh viễn",
                      symbol: "trash", .red, destructive: true),
                  confirmWriting() else { return }
            perform { try app.client.purge(uuid: item.uuid) }
            selectedID = nil
        }
    }

    func removePasskey(_ passkey: Passkey) {
        Dialog.afterClick { [self] in
            guard let item = selected, !item.trashed, !passkey.uuid.isEmpty,
                  ask("Xóa passkey của \(passkey.site)?",
                      "\(passkey.user.isEmpty ? "" : "Tài khoản \(passkey.user). ")Hãy chắc bạn còn cách khác để đăng nhập, và xóa cả passkey này trong phần bảo mật của trang. Phần còn lại của mục vẫn giữ nguyên.",
                      "Xóa passkey", symbol: "person.badge.key.fill", .red, destructive: true),
                  confirmWriting() else { return }
            if perform({ try app.client.removePasskeys([passkey.uuid]) }) { Toast.show("Đã xóa passkey", detail: passkey.site) }
        }
    }

    /// Puts two entries into one, such as a passkey that was saved apart from its password.
    func merge(_ one: VaultItem, _ other: VaultItem) {
        Dialog.afterClick { [self] in
            guard editor == nil, one.uuid != other.uuid, !one.trashed, !other.trashed else { return }
            let first = VaultItem.staying(one, other)
            let both = [first.0, first.1]
            let answer = Dialog(picture: .symbol("arrow.triangle.merge", .blue), title: "Gộp 2 mục thành một?",
                                text: "Chọn mục giữ lại. Mục kia góp passkey, mật khẩu, OTP, ghi chú và các trường còn thiếu, rồi vào thùng rác nguyên vẹn. Giá trị khác nhau được giữ cả hai.",
                                rows: both.map { item in
                                    let has = [item.hasPassword ? "mật khẩu" : "", item.hasPasskey ? "passkey" : "", item.hasTOTP ? "OTP" : ""]
                                    return .init(picture: .item(item), title: item.title,
                                                 detail: [item.login, has.filter { !$0.isEmpty }.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · "))
                                },
                                buttons: [.init(title: "Hủy"), .init(title: "Gộp")], onReturn: 1, onEscape: 0).ask(icons: app.icons)
            guard answer.button == 1, both.indices.contains(answer.row), confirmWriting() else { return }
            let kept = both[answer.row], gone = both[1 - answer.row]
            guard perform({
                do {
                    try app.client.merge(gone.uuid, into: kept.uuid)
                } catch where error.localizedDescription.contains("attached files") {
                    throw MergeProblem.files(gone.title)
                }
            }) else { return }
            selectedID = kept.uuid
            Toast.show("Đã gộp vào “\(kept.title)”", detail: "Mục kia nằm trong Thùng rác")
        }
    }

    private enum MergeProblem: LocalizedError {
        case files(String)
        var errorDescription: String? {
            switch self {
            case .files(let title): return "“\(title)” có tệp đính kèm, app chưa chuyển được tệp. Hãy chọn giữ lại mục này, hoặc chuyển tệp trong Enpass trước."
            }
        }
    }

    func newFolder() {
        Dialog.afterClick { [self] in
            let answer = Dialog(picture: .symbol("folder.badge.plus", .blue), title: "Thư mục mới", input: "Tên thư mục",
                                buttons: [.init(title: "Hủy"), .init(title: "Tạo")], onReturn: 1, onEscape: 0).ask()
            let title = answer.button == 1 ? answer.text : ""
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty, confirmWriting() else { return }
            perform {
                let folder = try app.client.addFolder(title)
                editor?.folders.insert(folder)
            }
        }
    }

    /// The browser saved an entry. One being edited stays as it is; saving it then asks to load it again.
    func savedElsewhere(_ uuid: String) {
        if editor == nil, selectedID == uuid { preview.reload() }
        app.reload()
        sync.vaultChanged()
    }

    @discardableResult private func perform(_ change: () throws -> Void) -> Bool {
        do {
            try change()
            if editor == nil { preview.reload() }
            app.reload()
            sync.vaultChanged()
            return true
        } catch {
            _ = Dialog(picture: .symbol("exclamationmark.triangle", .orange), title: "Không ghi được vào vault", text: error.localizedDescription,
                       buttons: [.init(title: "Đóng")], onReturn: 0, onEscape: 0).ask()
            return false
        }
    }

    private func ask(_ title: String, _ text: String, _ action: String, symbol: String, _ color: Color, destructive: Bool = false) -> Bool {
        Dialog(picture: .symbol(symbol, color), title: title, text: text,
               buttons: [.init(title: "Hủy"), .init(title: action, role: destructive ? .destructive : .plain)], onReturn: 1, onEscape: 0).ask().button == 1
    }

    /// Shown once, before the first change ever made to a vault.
    func confirmWriting() -> Bool {
        app.touch()
        if Settings.writeAcknowledged { return true }
        let accepted = ask("Lần đầu ghi vào vault",
                           "Mỗi lần ghi, app sao lưu vault trước vào thư mục backups. App Enpass chưa được kiểm chứng là sẽ đọc và đồng bộ đúng dữ liệu do app này ghi, nên hãy thử trên một mục không quan trọng rồi mở Enpass kiểm tra.",
                           "Tôi hiểu, cho ghi", symbol: "externaldrive.badge.timemachine", .orange)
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

    func record(_ action: ShortcutAction) {
        stopRecording()
        shortcutNotice = ""
        recording = action
        HotKey.shared.unregister()
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // esc cancels
                self?.shortcutNotice = ""
                self?.stopRecording()
            } else if !event.isARepeat {
                self?.assign(KeyCombo(event), to: action)
            }
            return nil
        }
    }

    func stopRecording() {
        guard recording != nil else { return }
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        recording = nil
        shortcutWorks = HotKey.shared.register(app.shortcuts[.openPanel])
    }

    func resetShortcut(_ action: ShortcutAction) {
        stopRecording()
        assign(action.standard, to: action)
    }

    func resetShortcuts() {
        stopRecording()
        shortcutNotice = ""
        app.shortcuts = Shortcuts()
        shortcutWorks = HotKey.shared.register(app.shortcuts[.openPanel])
    }

    /// Keeps recording when the keys cannot be used, so the user can try others.
    private func assign(_ combo: KeyCombo, to action: ShortcutAction) {
        if let problem = combo.key.isEmpty ? "Không dùng được phím này." : app.shortcuts.problem(with: combo, for: action) {
            shortcutNotice = problem
            return
        }
        if action == .openPanel, !HotKey.shared.register(combo) {
            shortcutNotice = "\(combo.label) đang bị chỗ khác dùng."
            // while recording, the old one comes back when that ends
            if recording == nil { shortcutWorks = HotKey.shared.register(app.shortcuts[.openPanel]) }
            return
        }
        app.shortcuts[action] = combo
        shortcutNotice = ""
        if action == .openPanel { shortcutWorks = true }
        stopRecording()
    }
}
