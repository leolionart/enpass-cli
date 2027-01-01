import AppKit
import CompanionCore
import SwiftUI

/// Makes an empty vault, or gets one from WebDAV, in a folder of this app.
final class NewVaultModel: ObservableObject {
    enum Kind { case empty, webDAV }

    let kind: Kind
    @Published var name = "Cá nhân"
    @Published var password = ""
    @Published var again = ""
    @Published var signIn = WebDAVSignIn()
    @Published private(set) var busy = false
    @Published private(set) var problem = ""
    private let app: AppModel
    private let done: (_ folder: String, _ remote: SyncRemote?, _ password: String) -> Void

    init(kind: Kind, app: AppModel, done: @escaping (String, SyncRemote?, String) -> Void) {
        self.kind = kind
        self.app = app
        self.done = done
    }

    /// What still keeps the button from working.
    var missing: String? {
        switch kind {
        case .empty:
            if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Đặt tên cho vault." }
            if password.count < NewVault.minPasswordLength { return "Master password cần ít nhất \(NewVault.minPasswordLength) ký tự." }
            return password == again ? nil : "Hai lần gõ chưa giống nhau."
        case .webDAV:
            if !signIn.isComplete { return "Điền đủ địa chỉ, tài khoản và mật khẩu WebDAV." }
            return password.isEmpty ? "Gõ master password của vault đó." : nil
        }
    }

    func make() {
        guard !busy, missing == nil else { return }
        busy = true
        problem = ""
        let folder = NewVault.freeFolder(in: app.home.path)
        let client = HelperClient(executable: app.helper, vaultPath: folder)
        let (name, password, remote) = (name, password, kind == .webDAV ? signIn.trimmed : nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try client.makeVault(name: name, password: password, from: remote) }
            client.lock()
            DispatchQueue.main.async { [self] in
                busy = false
                switch result {
                case let .failure(error): problem = HelperMessage.explain(error.localizedDescription)
                case let .success(sealed):
                    self.password = ""
                    again = ""
                    signIn.password = ""
                    done(folder, remote.flatMap { remote in sealed.map { SyncRemote(url: remote.url, user: remote.user, sealed: $0) } }, password)
                }
            }
        }
    }
}

struct NewVaultView: View {
    @ObservedObject var model: NewVaultModel
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.kind == .empty ? "Tạo vault mới" : "Lấy vault từ WebDAV").font(.title2.weight(.bold))
                Text(model.kind == .empty ? "Vault trống, mã hóa ngay trên máy này. Không cần cài Enpass."
                    : "App tải vault về máy này rồi giữ hai bên giống nhau.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                if model.kind == .empty {
                    row("Tên vault", model.name, focus: 1) { model.name = $0 }
                    row("Master password", model.password, secure: true) { model.password = $0 }
                    row("Gõ lại", model.again, secure: true) { model.again = $0 }
                } else {
                    WebDAVFields(signIn: $model.signIn, focus: 1, submit: model.make)
                    row("Master password", model.password, secure: true) { model.password = $0 }
                }
            }
            if model.kind == .empty {
                Label("Quên master password là mất vault, không ai lấy lại được. Hãy ghi ra giấy và cất nơi an toàn.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Vault đang mở sẽ khóa lại, vẫn nằm nguyên chỗ cũ.").font(.callout).foregroundStyle(.secondary)
            if !model.problem.isEmpty { Warning(text: model.problem) }
            HStack {
                if let missing = model.missing { Text(missing).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Hủy", action: cancel).keyboardShortcut(.cancelAction).disabled(model.busy)
                Button(model.kind == .empty ? "Tạo vault" : "Lấy về") { model.make() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(model.busy || model.missing != nil)
            }
        }
        .padding(24)
        .frame(width: 500)
    }

    private func row(_ label: String, _ text: String, secure: Bool = false, focus: Int = -1, change: @escaping (String) -> Void) -> some View {
        FormRow(label: label, text: text, secure: secure, focus: focus, change: change, submit: model.make)
    }
}

struct FormRow: View {
    let label: String
    var placeholder = ""
    let text: String
    var secure = false
    var focus = -1
    let change: (String) -> Void
    var submit: () -> Void = {}

    var body: some View {
        GridRow {
            Text(label).gridColumnAlignment(.trailing)
            Field(secure: secure, placeholder: placeholder, text: text, focusToken: focus, size: 13, bezeled: true, onChange: change, onSubmit: submit)
                .frame(height: 24).accessibilityLabel(label)
        }
    }
}

/// The same three things Enpass asks for.
struct WebDAVFields: View {
    @Binding var signIn: WebDAVSignIn
    var focus = -1
    var submit: () -> Void = {}

    var body: some View {
        FormRow(label: "Địa chỉ", placeholder: "https://dav.example.com", text: signIn.url, focus: focus, change: { signIn.url = $0 }, submit: submit)
        FormRow(label: "Tài khoản", text: signIn.user, change: { signIn.user = $0 }, submit: submit)
        FormRow(label: "Mật khẩu WebDAV", text: signIn.password, secure: true, change: { signIn.password = $0 }, submit: submit)
    }
}
