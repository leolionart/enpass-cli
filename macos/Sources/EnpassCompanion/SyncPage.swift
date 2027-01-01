import AppKit
import CompanionCore
import SwiftUI

/// Keeps the vault merged with its copy on WebDAV, or in a cloud folder. Off until the user has seen what a first sync would do.
final class SyncModel: ObservableObject {
    @Published private(set) var file: String?
    @Published private(set) var remote: SyncRemote?
    /// What is typed while connecting.
    @Published var signIn = WebDAVSignIn()
    @Published private(set) var automatic: Bool
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    /// What a sync would do, waiting for the user's yes.
    @Published private(set) var pending: SyncResult?

    private let app: AppModel
    private let worker = DispatchQueue(label: "vault-sync", qos: .utility)
    private var timer: Timer?
    private var soon: Timer?

    init(app: AppModel) {
        self.app = app
        file = Settings.syncFile
        remote = Settings.syncRemote
        automatic = Settings.syncAutomatically
    }

    /// The copy belongs to the vault it was chosen for, never to another one opened later.
    private var vault: String { app.vaultPath ?? "" }
    var isConnected: Bool { file != nil || remote != nil }
    var isForThisVault: Bool { isConnected && Settings.syncVault == vault }

    func choose() {
        let found = SyncFile.find(home: NSHomeDirectory())
        let dialog = NSOpenPanel()
        dialog.message = "Chọn file \(SyncFile.name) trong thư mục cloud của bạn."
        dialog.prompt = "Chọn"
        dialog.canChooseDirectories = false
        dialog.directoryURL = URL(fileURLWithPath: found.first.map { ($0 as NSString).deletingLastPathComponent }
            ?? NSHomeDirectory() + "/Library/CloudStorage")
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        guard url.pathExtension == "enpassdbsync" else {
            report("Hãy chọn file \(SyncFile.name).", failed: true)
            return
        }
        connect(url.path)
    }

    func connect(_ path: String) {
        remember(file: path, remote: nil)
        run(preview: true)
    }

    /// Checks the sign-in by looking at what a sync would do; nothing is written yet.
    func connectWebDAV() {
        let typed = signIn.trimmed
        guard typed.isComplete, app.unlocked, !busy else { return }
        do {
            let sealed = try app.client.seal(typed)
            remember(file: nil, remote: SyncRemote(url: typed.url, user: typed.user, sealed: sealed))
            signIn.password = ""
            run(preview: true)
        } catch {
            report(HelperMessage.explain(error.localizedDescription), failed: true)
        }
    }

    /// For a vault that was just got from there: both sides are the same already.
    func joined(_ remote: SyncRemote) {
        remember(file: nil, remote: remote)
        setAutomatic(true)
    }

    private func remember(file: String?, remote: SyncRemote?) {
        self.file = file
        self.remote = remote
        Settings.syncFile = file
        Settings.syncRemote = remote
        Settings.syncVault = vault
        setAutomatic(false)
        pending = nil
        report("", failed: false)
    }

    func disconnect() {
        setAutomatic(false)
        // typing only the password again is enough to come back
        if let remote { signIn = WebDAVSignIn(url: remote.url, user: remote.user) }
        file = nil
        remote = nil
        pending = nil
        Settings.syncFile = nil
        Settings.syncRemote = nil
        report("", failed: false)
    }

    /// Keeps the file, so going on later is one click.
    func pause() {
        setAutomatic(false)
        timer?.invalidate()
        soon?.invalidate()
        pending = nil
        report("", failed: false)
    }

    /// Google Drive is not running, or the file was moved.
    var isFileMissing: Bool { file.map { !FileManager.default.fileExists(atPath: $0) } ?? false }

    func check() { run(preview: true) }

    func confirm() {
        setAutomatic(true)
        run(preview: false, confirmed: true)
    }

    func syncNow() { run(preview: false) }

    /// For `enpass-cli sync`, from a background thread: merges now and says what happened.
    func forCaller() throws -> String {
        let (client, ready, file, remote) = AppDelegate.onMain { (self.app.client, self.isForThisVault && self.app.unlocked, self.file, self.remote) }
        guard ready, remote != nil || file != nil else { throw HelperError("chưa kết nối nơi đồng bộ trong Enpass Companion") }
        let result: SyncResult
        if let remote {
            result = try client.sync(remote: remote.sealed, preview: false, confirmed: false)
        } else {
            result = try client.sync(file: file!, preview: false, confirmed: false)
        }
        guard !result.needsConfirmation else { throw HelperError("lần đồng bộ này cần bạn xác nhận trong Enpass Companion") }
        if result.incoming > 0 || result.other > 0 { AppDelegate.onMain { self.app.reload() } }
        return result.summary
    }

    private func setAutomatic(_ on: Bool) {
        automatic = on
        Settings.syncAutomatically = on
    }

    func unlocked() {
        guard automatic else { return }
        run(preview: false)
        startTimer()
    }

    func locked() {
        timer?.invalidate()
        soon?.invalidate()
        pending = nil
    }

    /// Several edits in a row go up together.
    func vaultChanged() {
        guard automatic else { return }
        soon?.invalidate()
        soon = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.run(preview: false) }
    }

    private func run(preview: Bool, confirmed: Bool = false) {
        guard isForThisVault, app.unlocked else { return }
        guard !busy else {
            // an edit made during a sync still has to go up
            if !preview { vaultChanged() }
            return
        }
        busy = true
        let (client, file, remote) = (app.client, file, remote)
        worker.async {
            let result = Result { () throws -> SyncResult in
                if let remote { return try client.sync(remote: remote.sealed, preview: preview, confirmed: confirmed) }
                guard let file else { throw HelperError("chưa chọn nơi đồng bộ") }
                // Drive may have to download it first; the vault stays usable meanwhile
                _ = try Data(contentsOf: URL(fileURLWithPath: file))
                return try client.sync(file: file, preview: preview, confirmed: confirmed)
            }
            DispatchQueue.main.async { self.finish(result, preview: preview) }
        }
    }

    private func finish(_ result: Result<SyncResult, Error>, preview: Bool) {
        busy = false
        // locked while it was running: not an error to show
        guard app.unlocked else { return }
        switch result {
        case let .failure(error):
            report(HelperMessage.explain(error.localizedDescription), failed: true)
        case let .success(found) where preview || found.needsConfirmation:
            pending = found
            report(found.summary, failed: false)
        case let .success(done):
            pending = nil
            if timer?.isValid != true, automatic { startTimer() }
            report("\(Date().formatted(date: .omitted, time: .shortened)): " + done.summary, failed: false)
            if done.incoming > 0 || done.other > 0 { app.reload() }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.run(preview: false) }
    }

    private func report(_ text: String, failed: Bool) {
        status = text
        self.failed = failed
    }
}

struct SyncPage: View {
    @ObservedObject var sync: SyncModel
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section { headline }
            if let pending = sync.pending { Section("Sẽ thay đổi") { review(pending) } }
            if sync.isConnected {
                Section(sync.remote == nil ? "File trên cloud" : "WebDAV") {
                    if let remote = sync.remote {
                        LabeledContent {} label: {
                            Text(remote.url).textSelection(.enabled)
                            Text("Tài khoản \(remote.user). Mật khẩu được mã hóa, chỉ dùng được khi vault mở.")
                        }
                    } else if let file = sync.file {
                        LabeledContent {
                            Button("Chọn lại…") { sync.choose() }
                        } label: {
                            Text((file as NSString).lastPathComponent)
                            Text(((file as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
                        }
                    }
                    if sync.isForThisVault {
                        Toggle(isOn: Binding(get: { sync.automatic }, set: { $0 ? sync.check() : sync.pause() })) {
                            Text("Tự đồng bộ")
                            Text("Lúc mở khóa, sau khi sửa và mỗi 5 phút khi vault đang mở. Bật thì app cho xem trước thay đổi.")
                        }
                        .disabled(!app.unlocked && !sync.automatic)
                    }
                    HStack {
                        Text("Ngắt không xóa gì ở cả hai bên.").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Ngắt kết nối") { sync.disconnect() }
                    }
                }
                .disabled(sync.busy)
            } else {
                Section("WebDAV") {
                    Text("Điền giống như trong Enpass. Chưa có vault ở đó thì app đưa vault này lên, sau khi bạn đồng ý.")
                        .font(.callout).foregroundStyle(.secondary)
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                        WebDAVFields(signIn: $sync.signIn, submit: sync.connectWebDAV)
                    }
                    HStack {
                        if !app.unlocked { Text("Mở khóa vault trước.").font(.callout).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Kết nối") { sync.connectWebDAV() }.buttonStyle(.borderedProminent)
                            .disabled(!app.unlocked || !sync.signIn.isComplete || sync.busy)
                    }
                }
                Section("File trong thư mục cloud") {
                    LabeledContent {
                        Button("Chọn file…") { sync.choose() }
                    } label: {
                        Text("Chọn file \(SyncFile.name)")
                        Text("Khi thư mục cloud hiện thành thư mục trên máy này.")
                    }
                }
            }
            Section("Cần biết") {
                Text("Cùng một trường sửa ở hai nơi thì bản sửa sau thắng.")
                Text("Mỗi vault cần một địa chỉ WebDAV riêng, vì Enpass luôn đặt cùng một tên file.")
                Text("Nếu Enpass đang đồng bộ thẳng với iCloud hoặc Google Drive thì không dùng được ở đây: bản đó nằm trong vùng ẩn, chỉ app Enpass mở được.")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var headline: some View {
        if !sync.isConnected {
            Headline(symbol: "arrow.triangle.2.circlepath", color: .gray, title: "Chưa đồng bộ",
                     text: sync.failed ? sync.status : "Nối vault này với WebDAV để dùng chung với điện thoại và máy khác.") {}
        } else if !sync.isForThisVault {
            Headline(symbol: "exclamationmark.triangle.fill", color: .orange, title: "Nơi đồng bộ của vault khác",
                     text: "Bạn đã đổi vault từ khi kết nối. Ngắt kết nối rồi nối lại cho vault này.") {
                Button("Ngắt kết nối") { sync.disconnect() }
            }
        } else if sync.isFileMissing {
            Headline(symbol: "questionmark.folder.fill", color: .orange, title: "Không thấy file trên cloud",
                     text: "Mở app của dịch vụ cloud và đợi nó chạy xong. File đã chuyển chỗ thì chọn lại.") {
                Button("Chọn lại…") { sync.choose() }
            }
        } else if !app.unlocked {
            Headline(symbol: "lock.fill", color: .orange, title: "Vault đang khóa",
                     text: sync.automatic ? "App đồng bộ ngay khi bạn mở khóa." : "Mở khóa để đồng bộ.") {
                Button("Mở khóa") { main.unlock() }.disabled(app.busy)
            }
        } else if sync.failed {
            Headline(symbol: "exclamationmark.triangle.fill", color: .red, title: "Không đồng bộ được", text: sync.status, busy: sync.busy) {
                Button("Thử lại") { sync.automatic ? sync.syncNow() : sync.check() }.disabled(sync.busy)
            }
        } else if sync.pending != nil {
            Headline(symbol: "eye.fill", color: .blue, title: "Chờ bạn đồng ý", text: "Chưa có gì được ghi. Xem thay đổi bên dưới.", busy: sync.busy) {}
        } else if sync.automatic {
            Headline(symbol: "checkmark", color: .green, title: "Đang tự đồng bộ",
                     text: sync.status.isEmpty ? "Chưa có lần nào từ khi mở app." : sync.status, busy: sync.busy) {
                Button("Đồng bộ ngay") { sync.syncNow() }.disabled(sync.busy)
            }
        } else {
            Headline(symbol: "pause.fill", color: .gray, title: "Đang tắt đồng bộ", text: "Đã kết nối, chưa bật.", busy: sync.busy) {
                Button("Xem trước") { sync.check() }.disabled(sync.busy)
            }
        }
    }

    @ViewBuilder private func review(_ pending: SyncResult) -> some View {
        Text(pending.summary)
        HStack {
            Text("Cả hai bên được sao lưu trước khi ghi.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button(sync.automatic ? "Đồng ý thay đổi" : "Đồng bộ và bật tự động") { sync.confirm() }
                .buttonStyle(.borderedProminent)
                .disabled(sync.busy || !app.unlocked)
        }
    }
}
