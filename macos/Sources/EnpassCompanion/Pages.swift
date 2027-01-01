import AppKit
import CompanionCore
import SwiftUI

struct GeneralPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section("Khởi động") {
                Toggle(isOn: Binding(get: { main.launchAtLogin || main.loginNeedsApproval }, set: { main.setLaunchAtLogin($0) })) {
                    Text("Mở cùng máy")
                    Text("App nằm sẵn trên menu bar sau khi đăng nhập. Vault vẫn khóa đến khi bạn mở.")
                }
                if main.loginNeedsApproval {
                    HStack {
                        Warning(text: "macOS chưa cho phép. Bật Enpass Companion trong Login Items.")
                        Spacer()
                        Button("Mở Login Items") { main.openLoginItems() }
                    }
                }
                if !main.loginNotice.isEmpty { Warning(text: main.loginNotice) }
            }
            Section("Icon website") {
                Toggle(isOn: Binding(get: { Settings.downloadIcons },
                                     set: { Settings.downloadIcons = $0; app.icons.reset(); main.objectWillChange.send() })) {
                    Text("Tải icon khi máy chưa có")
                    Text("App hỏi thẳng từng website, không qua bên thứ ba. Website đó và mạng của bạn thấy được yêu cầu.")
                }
                IconCount(app: app, main: main, icons: app.icons)
            }
        }
        .formStyle(.grouped)
    }
}

/// Watches the pictures by itself: the count grows while they are being read.
private struct IconCount: View {
    @ObservedObject var app: AppModel
    let main: MainModel
    @ObservedObject var icons: IconStore

    var body: some View {
        LabeledContent {
            Button("Tải lại") { icons.forgetDownloads() }.disabled(!app.unlocked || !Settings.downloadIcons)
        } label: {
            Text("Mục đã có icon")
            Text(app.unlocked ? main.iconCount : "Mở khóa vault để đếm")
        }
    }
}

struct SecurityPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section {
                Headline(symbol: app.unlocked ? "lock.open.fill" : "lock.fill", color: app.unlocked ? .green : .orange,
                         title: app.unlocked ? "Vault đang mở" : "Vault đang khóa", text: state, busy: app.busy) {
                    if app.unlocked { Button("Khóa ngay") { app.lock() } } else { Button("Mở khóa") { main.unlock() }.disabled(app.busy) }
                }
            }
            Section("Tự khóa") {
                Toggle(isOn: Binding(get: { Settings.keepUnlocked },
                                     set: { Settings.keepUnlocked = $0; app.touch(); main.objectWillChange.send() })) {
                    Text("Giữ vault mở, không tự khóa")
                    Text("Vault chỉ khóa khi bạn bấm Khóa hoặc thoát app. Ai ngồi vào máy đang mở cũng xem được mật khẩu.")
                }
                if !Settings.keepUnlocked {
                    Picker(selection: Binding(get: { Settings.autoLockMinutes },
                                              set: { Settings.autoLockMinutes = $0; app.touch(); main.objectWillChange.send() })) {
                        ForEach(choices([1, 5, 10, 30, 60], Settings.autoLockMinutes), id: \.self) { Text("\($0) phút").tag($0) }
                    } label: {
                        Text("Khóa khi không dùng")
                        Text("Vault cũng khóa ngay khi máy ngủ hoặc khóa màn hình.")
                    }
                }
            }
            Section("Mở khóa nhanh") {
                LabeledContent {
                    if app.quickEnrolled { Button("Tắt") { app.forgetQuickUnlock() } } else { Button("Bật…") { main.enrollQuickUnlock() } }
                } label: {
                    Text("Mở khóa bằng \(QuickUnlock.methodName)")
                    Text(app.quickEnrolled ? "Đang bật. Không cần gõ master password mỗi lần mở." : "Chưa bật. Bạn nhập master password thêm một lần để bật.")
                }
                if !QuickUnlock.hasTouchID {
                    Text("Máy này chưa có Touch ID, nên ai biết mật khẩu đăng nhập Mac đều mở được vault bằng cách này.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Clipboard") {
                Picker(selection: Binding(get: { Settings.clipboardSeconds },
                                          set: { Settings.clipboardSeconds = $0; main.objectWillChange.send() })) {
                    ForEach(choices([15, 30, 60, 120], Settings.clipboardSeconds), id: \.self) { Text("\($0) giây").tag($0) }
                } label: {
                    Text("Xóa mật khẩu đã chép sau")
                    Text("App cũng xóa khi thoát. Bạn chép thứ khác thì app không đụng tới.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var state: String {
        guard app.unlocked else { return "Chưa điền hay xem được mật khẩu đến khi bạn mở khóa." }
        return Settings.keepUnlocked ? "Không tự khóa." : "Tự khóa sau \(Settings.autoLockMinutes) phút không dùng."
    }

    /// A value set by hand elsewhere still shows as chosen.
    private func choices(_ usual: [Int], _ current: Int) -> [Int] { Set(usual + [current]).sorted() }
}

struct VaultPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section { headline }
            Section("Vị trí") {
                LabeledContent {
                    if let folder = main.vaultFolder {
                        Button("Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
                    }
                } label: {
                    Text(app.vaultPath == nil ? "Vị trí mặc định của Enpass" : "Thư mục bạn chọn")
                    Text(main.vaultFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Chưa có").textSelection(.enabled)
                }
                HStack {
                    Text("Đổi vault thì vault đang mở sẽ khóa lại.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if app.vaultPath != nil { Button("Về mặc định") { app.use(vault: nil); main.checkVault() } }
                    Button("Chọn thư mục…") { main.chooseVault() }
                }
                HStack {
                    Text("Vault của riêng app, không cần Enpass.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Lấy từ WebDAV…") { main.makeVault(.webDAV) }
                    Button("Tạo vault mới…") { main.makeVault(.empty) }
                }
            }
            Section("Sao lưu") {
                LabeledContent {
                    Button("Mở thư mục") { main.openBackups() }
                } label: {
                    Text(main.backups.count == 0 ? "Chưa có bản sao lưu" : "\(main.backups.count) bản sao lưu")
                    Text(main.backups.last.map { "Gần nhất: \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Bản đầu tiên được tạo khi app ghi vào vault lần đầu.")
                }
                Text("App sao lưu trước mỗi lần ghi và giữ 30 bản gần nhất. Không sao lưu được thì app không ghi.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Khôi phục từ bản sao lưu") {
                step(1, "Thoát app này và app Enpass.")
                step(2, "Mở thư mục sao lưu, chọn bản theo ngày giờ.")
                step(3, "Chép vault.enpassdb và vault.json của bản đó đè vào thư mục vault.")
            }
        }
        .formStyle(.grouped)
        .onAppear { main.countBackups() }
    }

    @ViewBuilder private var headline: some View {
        switch main.vaultStatus {
        case .ready:
            Headline(symbol: "externaldrive.fill", color: .indigo, title: "Đọc được vault",
                     text: app.unlocked ? "\(main.count(.all)) mục, \(main.count(.trash)) trong thùng rác." : "Mở khóa để xem số mục.") {
                if !app.unlocked { Button("Mở khóa") { main.unlock() }.disabled(app.busy) }
            }
        case .missing:
            Headline(symbol: "questionmark.folder.fill", color: .orange, title: "Không tìm thấy vault",
                     text: "Tạo vault trong Enpass, hoặc chọn thư mục có file vault.enpassdb.") {
                Button("Hướng dẫn") { main.showGuide() }
            }
        case .denied:
            Headline(symbol: "hand.raised.fill", color: .red, title: "macOS đang chặn đọc vault", text: "Cấp quyền ở trang Quyền macOS.") {
                Button("Xem quyền") { main.openSettings(.access) }
            }
        case nil:
            Headline(symbol: "externaldrive.fill", color: .gray, title: "Chưa kiểm tra vault", text: "macOS có thể hỏi cho phép đọc dữ liệu của app khác.") {
                Button("Kiểm tra") { main.checkVault() }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "\(number).circle.fill").foregroundStyle(.secondary) }
    }
}

struct ShortcutsPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section {
                row(.openPanel)
                if !main.shortcutWorks && main.recording == nil { Warning(text: "Phím này đang bị chỗ khác dùng, hãy đổi phím.") }
            } header: {
                Text("Ở bất kỳ đâu")
            } footer: {
                Text("Bấm vào một phím rồi bấm tổ hợp mới. Bấm esc để hủy.")
            }
            if !main.shortcutNotice.isEmpty { Section { Warning(text: main.shortcutNotice) } }
            Section("Trong panel") {
                ForEach([ShortcutAction.fillPassword, .fillBoth, .fillLogin, .fillCode], id: \.self) { row($0) }
            }
            Section("Trong panel và cửa sổ chính") {
                ForEach([ShortcutAction.copyPassword, .copyCode, .edit], id: \.self) { row($0) }
            }
            Section("Khi điền") {
                Toggle(isOn: Binding(get: { Settings.copyCodeAfterFill },
                                     set: { Settings.copyCodeAfterFill = $0; main.objectWillChange.send() })) {
                    Text("Chép sẵn mã OTP sau khi điền mật khẩu")
                    Text("Trang hỏi mã thì bạn chỉ cần dán. Chỉ áp dụng cho mục có OTP.")
                }
                if !main.accessibility {
                    HStack {
                        Warning(text: "App chưa có quyền Accessibility nên chưa điền được.")
                        Spacer()
                        Button("Cấp quyền…") { main.grantAccessibility() }
                    }
                }
            }
            Section {
                HStack {
                    Text("Đưa mọi phím về như lúc mới cài").foregroundStyle(.secondary)
                    Spacer()
                    Button("Khôi phục tất cả") { main.resetShortcuts() }.disabled(app.shortcuts.changed.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { main.stopRecording() }
    }

    private func row(_ action: ShortcutAction) -> some View {
        let recording = main.recording == action
        return LabeledContent(action.name) {
            HStack(spacing: 6) {
                if app.shortcuts.isChanged(action) {
                    Button { main.resetShortcut(action) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .help("Về mặc định (\(action.standard.label))")
                        .accessibilityLabel("Đưa “\(action.name)” về mặc định")
                }
                Button { recording ? main.stopRecording() : main.record(action) } label: {
                    Text(recording ? "Bấm tổ hợp mới…" : app.shortcuts[action].label)
                        .font(.system(.body, design: .rounded).weight(.medium))
                        .foregroundStyle(recording ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .frame(minWidth: 56)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(action.name): \(app.shortcuts[action].label)")
            }
        }
    }
}

/// What the app needs from macOS, with the live state of each.
struct AccessPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel
    @ObservedObject var autoFill: AutoFillModel

    private var missing: Int { (main.vaultStatus == .ready ? 0 : 1) + (main.accessibility ? 0 : 1) }

    var body: some View {
        Form {
            Section {
                if missing == 0 {
                    Headline(symbol: "checkmark.shield.fill", color: .green, title: "Đã đủ quyền", text: "App đọc được vault và điền được vào app khác.") {
                        Button(app.unlocked ? "Xem mật khẩu" : "Mở khóa vault") { main.openVault() }
                    }
                } else {
                    Headline(symbol: "exclamationmark.shield.fill", color: .orange, title: "Còn thiếu \(missing) quyền",
                             text: "Bấm một lần, app mở đúng chỗ cho từng quyền.") {
                        Button("Cấp đủ quyền") { main.grantAll() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            Section("Bắt buộc") {
                StateRow(state: main.vaultStatus == .ready ? .done : .needed, title: "Đọc vault Enpass", text: vaultText) {
                    switch main.vaultStatus {
                    case .ready: EmptyView()
                    case .denied: Button("Cấp quyền…") { main.grantAll() }
                    case .missing:
                        Button("Hướng dẫn") { main.showGuide() }
                        Button("Chọn thư mục…") { main.chooseVault() }
                    case nil: Button("Kiểm tra") { main.checkVault() }
                    }
                }
                StateRow(state: main.accessibility ? .done : .needed, title: "Accessibility",
                         text: main.accessibility ? "Gõ được vào ô đang chọn và đọc được địa chỉ trang đang mở."
                            : "Cần để gõ mật khẩu vào ô đang chọn. Đã bật mà ở đây vẫn báo thiếu thì xóa EnpassCompanion khỏi danh sách rồi cấp lại.") {
                    if !main.accessibility { Button("Cấp quyền…") { main.grantAccessibility() } }
                }
            }
            Section("Tùy chọn") {
                if AutoFillModel.isAvailable {
                    StateRow(state: autoFill.isOn ? .done : .optional, title: "AutoFill của macOS",
                             text: autoFill.isOn ? "Safari và các app khác gợi ý được tài khoản." : "Để Safari và các app khác gợi ý tài khoản dưới ô nhập.") {
                        if !autoFill.isOn { Button("Bật…") { autoFill.turnOn() } }
                    }
                }
                StateRow(state: main.launchAtLogin ? .done : main.loginNeedsApproval ? .needed : .optional, title: "Mở cùng máy",
                         text: main.loginNeedsApproval ? "Đang chờ bạn cho phép trong Login Items." : "App nằm sẵn trên menu bar sau khi đăng nhập.") {
                    if main.loginNeedsApproval {
                        Button("Mở Login Items") { main.openLoginItems() }
                    } else if !main.launchAtLogin {
                        Button("Bật") { main.setLaunchAtLogin(true) }
                    }
                }
                if !main.loginNotice.isEmpty { Warning(text: main.loginNotice) }
            }
        }
        .formStyle(.grouped)
        .onAppear { autoFill.refresh() }
    }

    private var vaultText: String {
        let folder = main.vaultFolder.map { ($0 as NSString).abbreviatingWithTildeInPath }
        switch main.vaultStatus {
        case .ready: return folder ?? ""
        case .missing: return folder.map { "Không thấy vault trong \($0)." } ?? "Không tìm thấy vault ở vị trí mặc định."
        case .denied: return "macOS đang chặn. Cho phép trong hộp thoại, hoặc cấp Full Disk Access."
        case nil: return "macOS có thể hỏi cho phép đọc dữ liệu của app khác."
        }
    }
}

struct AboutPage: View {
    @ObservedObject var app: AppModel

    private static let project = "https://github.com/leolionart/enpass-cli"

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Enpass Companion").font(.title2.weight(.semibold))
                        Text("Phiên bản \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "thử")")
                            .foregroundStyle(.secondary).textSelection(.enabled)
                        Text("Không phải sản phẩm của Enpass.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                link("Bản mới và các thay đổi", "sparkles", "/releases")
                link("Báo lỗi hoặc góp ý", "bubble.left.fill", "/issues")
                link("Quyền riêng tư", "hand.raised.fill", "/blob/main/PRIVACY.md")
            } footer: {
                Text("App không tự cập nhật. Có bản mới thì tải ở trang trên rồi chép đè vào Applications.")
            }
            Section("Dữ liệu của app") {
                LabeledContent {
                    Button("Mở thư mục") { NSWorkspace.shared.open(app.home) }
                } label: {
                    Text("Nhật ký, quyền đã cấp, bản sao lưu")
                    Text((app.home.path as NSString).abbreviatingWithTildeInPath)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private func link(_ title: String, _ symbol: String, _ path: String) -> some View {
        if let url = URL(string: Self.project + path) {
            LabeledContent {
                Link("Mở", destination: url)
            } label: {
                Label(title, systemImage: symbol)
            }
        }
    }
}
