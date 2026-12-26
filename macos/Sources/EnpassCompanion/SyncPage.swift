import AppKit
import CompanionCore
import SwiftUI

/// Keeps the vault merged with the file Enpass keeps in Google Drive. Off until the user has seen what a first sync would do.
final class SyncModel: ObservableObject {
    @Published private(set) var file: String?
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
        automatic = Settings.syncAutomatically
    }

    /// The file belongs to the vault it was chosen for, never to another one opened later.
    private var vault: String { app.vaultPath ?? "" }
    var isForThisVault: Bool { file != nil && Settings.syncVault == vault }

    func choose() {
        let found = SyncFile.find(home: NSHomeDirectory())
        let dialog = NSOpenPanel()
        dialog.message = "Chọn file \(SyncFile.name) trong thư mục Enpass trên Google Drive."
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
        file = path
        Settings.syncFile = path
        Settings.syncVault = vault
        setAutomatic(false)
        pending = nil
        report("", failed: false)
        run(preview: true)
    }

    func disconnect() {
        setAutomatic(false)
        file = nil
        pending = nil
        Settings.syncFile = nil
        report("", failed: false)
    }

    func check() { run(preview: true) }

    func confirm() {
        setAutomatic(true)
        run(preview: false, confirmed: true)
    }

    func syncNow() { run(preview: false) }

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
        guard let file, isForThisVault, app.unlocked else { return }
        guard !busy else {
            // an edit made during a sync still has to go up
            if !preview { vaultChanged() }
            return
        }
        busy = true
        let client = app.client
        worker.async {
            let result = Result { () throws -> SyncResult in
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
            report(Self.explain(error.localizedDescription), failed: true)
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

    private static func explain(_ error: String) -> String {
        let known = [
            ("does not open with", "Không mở được bản trên cloud bằng master password này: file của vault khác, hoặc mật khẩu đã đổi trên thiết bị khác."),
            ("belongs to another vault", "File này là của một vault khác."),
            ("not completely downloaded", "File trên cloud chưa tải xong. App sẽ thử lại."),
            ("not an Enpass sync file", "Đây không phải file đồng bộ của Enpass."),
            ("another version of Enpass", "Bản trên cloud do phiên bản Enpass khác ghi. Hãy cập nhật Enpass trên mọi thiết bị."),
            ("different structure", "Hai bản vault có cấu trúc khác nhau. Hãy cập nhật Enpass trên mọi thiết bị."),
            ("changed during the sync", "Bản trên cloud vừa đổi trong lúc đồng bộ. App sẽ gộp ở lần sau."),
            ("different key on each side", "Có một mục mang khóa mã hóa khác nhau ở hai bên nên app dừng lại, không ghi gì."),
        ]
        return known.first { error.contains($0.0) }?.1 ?? error
    }
}

struct SyncPage: View {
    @ObservedObject var sync: SyncModel
    @ObservedObject var app: AppModel

    var body: some View {
        Form {
            Section("Google Drive") {
                if let file = sync.file {
                    LabeledContent("File") {
                        Text((file as NSString).abbreviatingWithTildeInPath).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    }
                    if !sync.isForThisVault {
                        Text("File này được chọn cho một vault khác. Hãy chọn lại.").foregroundStyle(.orange)
                    } else if !app.unlocked {
                        Text("Mở khóa vault để đồng bộ.").foregroundStyle(.secondary)
                    }
                } else {
                    Text("Cài Google Drive for desktop, đăng nhập tài khoản mà Enpass đang dùng, rồi chọn file \(SyncFile.name) trong thư mục Enpass.")
                }
                HStack {
                    if sync.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    if sync.file != nil { Button("Ngắt") { sync.disconnect() } }
                    Button(sync.file == nil ? "Chọn file…" : "Chọn lại…") { sync.choose() }
                    if sync.isForThisVault, sync.pending == nil {
                        Button(sync.automatic ? "Đồng bộ ngay" : "Xem trước") { sync.automatic ? sync.syncNow() : sync.check() }
                            .disabled(!app.unlocked)
                    }
                }
                .disabled(sync.busy)
            }
            if !sync.status.isEmpty {
                Section(sync.pending == nil ? "Lần gần nhất" : "Sẽ thay đổi") {
                    Text(sync.status).foregroundStyle(sync.failed ? Color.orange : Color.primary)
                    if sync.pending != nil {
                        HStack {
                            Text("Cả hai bên được sao lưu trước khi ghi.").foregroundStyle(.secondary)
                            Spacer()
                            Button(sync.automatic ? "Đồng ý thay đổi" : "Đồng bộ và bật tự động") { sync.confirm() }
                                .buttonStyle(.borderedProminent)
                                .disabled(sync.busy || !app.unlocked)
                        }
                    }
                }
            }
            Section("Cần biết") {
                Text("Khi đã bật, app đồng bộ lúc mở khóa, sau khi sửa và mỗi 5 phút khi vault đang mở. Cùng một trường sửa ở hai nơi thì bản sửa sau thắng.")
                Text("Vault đồng bộ qua iCloud không dùng được ở đây: Enpass giữ nó trong vùng iCloud riêng, chỉ app Enpass mở được.")
            }
        }
        .formStyle(.grouped)
    }
}
