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
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section { headline }
            if let pending = sync.pending { Section("Sẽ thay đổi") { review(pending) } }
            if let file = sync.file {
                Section("File trên Google Drive") {
                    LabeledContent {
                        Button("Chọn lại…") { sync.choose() }
                    } label: {
                        Text((file as NSString).lastPathComponent)
                        Text(((file as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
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
                Section("Cách kết nối") {
                    step(1, "Cài Google Drive for desktop và đăng nhập tài khoản mà Enpass đang dùng.")
                    step(2, "Bấm Chọn file, mở thư mục Enpass và chọn \(SyncFile.name).")
                    step(3, "Xem trước thay đổi rồi mới bật đồng bộ.")
                }
            }
            Section("Cần biết") {
                Text("Cùng một trường sửa ở hai nơi thì bản sửa sau thắng.")
                Text("Vault đồng bộ qua iCloud không dùng được ở đây: Enpass giữ nó trong vùng iCloud riêng, chỉ app Enpass mở được.")
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var headline: some View {
        if sync.file == nil {
            Headline(symbol: "arrow.triangle.2.circlepath", color: .gray, title: "Chưa đồng bộ",
                     text: sync.failed ? sync.status : "Gộp vault trên máy này với bản Enpass giữ trên Google Drive.") {
                Button("Chọn file…") { sync.choose() }.buttonStyle(.borderedProminent)
            }
        } else if !sync.isForThisVault {
            Headline(symbol: "exclamationmark.triangle.fill", color: .orange, title: "File của vault khác",
                     text: "Bạn đã đổi vault từ khi chọn file này. Hãy chọn lại file.") {
                Button("Chọn lại…") { sync.choose() }
            }
        } else if sync.isFileMissing {
            Headline(symbol: "questionmark.folder.fill", color: .orange, title: "Không thấy file trên Google Drive",
                     text: "Mở Google Drive và đợi nó chạy xong. File đã chuyển chỗ thì chọn lại.") {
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
            Headline(symbol: "pause.fill", color: .gray, title: "Đang tắt đồng bộ", text: "Đã chọn file, chưa bật.", busy: sync.busy) {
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

    private func step(_ number: Int, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "\(number).circle.fill").foregroundStyle(.secondary) }
    }
}
