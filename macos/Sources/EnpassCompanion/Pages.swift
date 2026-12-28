import AppKit
import CompanionCore
import SwiftUI

/// What the app needs from macOS, with the live state of each.
struct SetupPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    private enum State { case done, needed, optional }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if main.vaultStatus != .ready || !main.accessibility {
                    HStack {
                        Text("App cần hai quyền đầu. Bấm một lần, app mở đúng chỗ cho từng quyền.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Cấp đủ quyền") { main.grantAll() }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }

                card(vaultState, "Đọc vault Enpass", vaultText) {
                    Button("Chọn thư mục vault…") { main.chooseVault() }
                    Button("Cho phép và kiểm tra") { main.checkVault() }
                    if main.vaultStatus == .denied {
                        Button("Cấp Full Disk Access…") { main.grantAll() }
                    }
                    if app.vaultPath != nil {
                        Button("Về mặc định") { app.use(vault: nil); main.checkVault() }
                    }
                }

                card(main.accessibility ? .done : .needed, "Accessibility",
                     main.accessibility
                        ? "Đã cấp. App điền được vào ô nhập và đọc được địa chỉ trang đang mở."
                        : "Cần để gõ mật khẩu vào ô đang chọn. Bật EnpassCompanion trong danh sách. Nếu đã bật mà ở đây vẫn báo thiếu thì xóa nó khỏi danh sách rồi bấm lại nút này.") {
                    if !main.accessibility {
                        Button("Cấp quyền…") { main.grantAccessibility() }
                    }
                }

                card(main.shortcutWorks ? .done : .needed, "Phím tắt \(app.shortcuts[.openPanel].label)",
                     main.shortcutWorks ? "Bấm ở bất kỳ đâu để tìm và điền." : "Phím này đang bị chỗ khác dùng, hãy đổi phím.") {
                    Button("Đổi phím tắt") { main.openSettings(.shortcuts) }
                }

                card(app.quickEnrolled ? .done : .optional, "Mở khóa bằng \(QuickUnlock.methodName)",
                     app.quickEnrolled
                        ? "Đang bật."
                        : "Tùy chọn. Bật bằng cách tick ô mở khóa nhanh khi nhập master password."
                            + (QuickUnlock.hasTouchID ? "" : " Máy này chưa có Touch ID, nên ai biết mật khẩu đăng nhập Mac đều mở được.")) {
                    if app.quickEnrolled {
                        Button("Tắt") { app.forgetQuickUnlock() }
                    }
                }

                card(main.launchAtLogin ? .done : .optional, "Mở cùng máy", "Tùy chọn. App nằm sẵn trên menu bar sau khi đăng nhập.") {
                    Button(main.launchAtLogin ? "Tắt" : "Bật") { main.setLaunchAtLogin(!main.launchAtLogin) }
                }

                if !main.notice.isEmpty { Text(main.notice).foregroundStyle(.orange) }
                if main.vaultStatus == .ready && main.accessibility {
                    Button(app.unlocked ? "Xem mật khẩu" : "Tiếp tục: mở khóa vault") { main.openVault() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
            .padding(22)
        }
    }

    private var vaultState: State { main.vaultStatus == .ready ? .done : .needed }

    private var vaultText: String {
        let folder = main.vaultFolder.map { ($0 as NSString).abbreviatingWithTildeInPath }
        switch main.vaultStatus {
        case .ready: return "Đọc được (chỉ đọc): \(folder ?? "")"
        case .missing: return folder.map { "Không thấy vault trong \($0)." } ?? "Không tìm thấy vault ở vị trí mặc định. Hãy chọn thư mục."
        case .denied: return "macOS đang chặn đọc \(folder ?? ""). Cho phép trong hộp thoại, hoặc cấp Full Disk Access."
        case nil: return (folder.map { "Vault: \($0). " } ?? "") + "Bấm kiểm tra, macOS có thể hỏi cho phép đọc dữ liệu của app khác."
        }
    }

    private func card(_ state: State, _ title: String, _ text: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state == .done ? "checkmark.circle.fill" : (state == .needed ? "exclamationmark.circle.fill" : "circle.dashed"))
                .font(.title2)
                .foregroundStyle(state == .done ? Color.green : (state == .needed ? Color.orange : Color.secondary))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { actions() }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct AgentPage: View {
    @ObservedObject var main: MainModel

    /// The installed command if there is one, otherwise the helper inside the app.
    private var command: String {
        let linked = ["/opt/homebrew/bin/enpass-agent", "/usr/local/bin/enpass-agent"].contains { FileManager.default.fileExists(atPath: $0) }
        let helper = Bundle.main.url(forAuxiliaryExecutable: "enpass-helper")?.path ?? "enpass-cli"
        return (linked ? "enpass-agent" : "'\(helper)'") + " request \"service/account\""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Agent xin đúng một mục theo tên. Bạn duyệt một lần, ngắt quyền lúc nào cũng được. Vault phải đang mở khóa.").foregroundStyle(.secondary)
            HStack {
                Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                Spacer()
                Button("Sao chép") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            Picker("", selection: $main.agentTab) {
                ForEach(AgentTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch main.agentTab {
            case .agents: agents
            case .grants: grants
            case .log: log
            }
            Text("Chỉ đếm yêu cầu đi qua app. Công cụ đọc thẳng file vault không hiện ở đây. Tên agent suy ra từ tiến trình, chương trình khác có thể giả.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(22)
    }

    private var agents: some View {
        let summaries = AccessLog.summarize(main.records)
        return Group {
            if summaries.isEmpty {
                empty("Chưa agent nào truy vấn.")
            } else {
                List(summaries) { summary in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(summary.agent).font(.headline)
                            if !summary.via.isEmpty { Text("qua \(summary.via)").foregroundStyle(.secondary) }
                            Spacer()
                            Text(when(summary.last)).font(.caption).foregroundStyle(.secondary)
                        }
                        if !summary.project.isEmpty { folder(summary.project) }
                        Text("\(summary.total) lượt · \(summary.allowed) lấy được · \(summary.total - summary.allowed) không")
                            .font(.caption)
                        if !summary.titles.isEmpty {
                            Text("Đã lấy: " + summary.titles.prefix(6).joined(separator: ", ")).font(.caption).lineLimit(2)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
    }

    private var grants: some View {
        VStack(alignment: .leading) {
            if main.grants.isEmpty {
                empty(main.app.unlocked ? "Chưa cấp quyền lâu dài cho agent nào." : "Mở khóa vault để xem quyền đã cấp.")
            } else {
                List(main.grants) { grant in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(grant.agent) · \(grant.entry == nil ? "Mọi mục" : grant.title)").font(.headline)
                            Text("Từ \(when(grant.since)) · \(program(grant.program))").font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(grant.program)
                        }
                        Spacer()
                        Button("Ngắt quyền") { main.revokeGrant(grant.id) }
                    }
                }
                .listStyle(.inset)
                Button("Ngắt tất cả") { main.revokeGrant(nil) }
            }
        }
    }

    private func program(_ identity: String) -> String {
        let parts = identity.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count > 1 else { return identity }
        switch parts[0] {
        case "team": return "bản có chữ ký \(parts.last ?? "")"
        default: return (parts[1] as NSString).abbreviatingWithTildeInPath
        }
    }

    private var log: some View {
        VStack(alignment: .leading) {
            if main.records.isEmpty {
                empty("Chưa có yêu cầu nào.")
            } else {
                List(main.records) { record in
                    HStack(spacing: 10) {
                        Image(systemName: record.outcome.gaveValue ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(record.outcome.gaveValue ? .green : .red)
                        VStack(alignment: .leading) {
                            Text("\(record.title) · \(record.field)").lineLimit(1)
                            Text("\(record.agent)\(record.session.isEmpty ? "" : " #\(record.session)") · \(record.outcome.label)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .help(([record.detail, record.project, record.chain.joined(separator: " ← ")].filter { !$0.isEmpty }).joined(separator: "\n"))
                        Spacer()
                        Text(when(record.time)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
                Button("Xóa nhật ký") { main.clearRecords() }
            }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folder(_ path: String) -> some View {
        Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
    }

    private func when(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }
}

/// Watches the pictures by itself: the count grows while they are being read.
private struct IconCount: View {
    @ObservedObject var app: AppModel
    let main: MainModel
    @ObservedObject var icons: IconStore

    var body: some View {
        LabeledContent(app.unlocked ? "Mục đã có icon: \(main.iconCount)" : "Mở khóa để đếm số mục có icon") {
            Button("Tải lại") { icons.forgetDownloads() }
        }
    }
}

struct ShortcutsPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section {
                row(.openPanel)
            } header: {
                Text("Ở bất kỳ đâu")
            } footer: {
                if !main.shortcutWorks && main.recording == nil {
                    Text("Phím này đang bị chỗ khác dùng, hãy đổi phím.").foregroundStyle(.orange)
                }
            }
            Section("Trong panel") {
                ForEach([ShortcutAction.fillPassword, .fillBoth, .fillLogin, .fillCode], id: \.self) { row($0) }
            }
            Section("Trong panel và cửa sổ chính") {
                ForEach([ShortcutAction.copyPassword, .copyCode, .edit], id: \.self) { row($0) }
            }
            Section {
                HStack {
                    if main.shortcutNotice.isEmpty {
                        Text("Bấm vào một phím rồi bấm tổ hợp mới.").foregroundStyle(.secondary)
                    } else {
                        Text(main.shortcutNotice).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("Khôi phục tất cả") { main.resetShortcuts() }.disabled(app.shortcuts.changed.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { main.stopRecording() }
    }

    private func row(_ action: ShortcutAction) -> some View {
        LabeledContent(action.name) {
            HStack(spacing: 6) {
                if app.shortcuts.isChanged(action) {
                    Button { main.resetShortcut(action) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .help("Về mặc định (\(action.standard.label))")
                        .accessibilityLabel("Đưa “\(action.name)” về mặc định")
                }
                Button(main.recording == action ? "Bấm tổ hợp mới… (esc để hủy)" : app.shortcuts[action].label) {
                    main.recording == action ? main.stopRecording() : main.record(action)
                }
                .accessibilityLabel("\(action.name): \(app.shortcuts[action].label)")
            }
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        Form {
            Section("Vault") {
                LabeledContent("Thư mục") {
                    Text(main.vaultFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Chưa chọn")
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    if app.vaultPath != nil { Button("Về mặc định") { app.use(vault: nil); main.checkVault() } }
                    Button("Chọn thư mục…") { main.chooseVault() }
                }
            }
            Section("Bảo mật") {
                Toggle(isOn: Binding(get: { Settings.keepUnlocked },
                                     set: { Settings.keepUnlocked = $0; app.touch(); main.objectWillChange.send() })) {
                    Text("Giữ vault mở, không tự khóa")
                    Text("Vault chỉ khóa khi bạn bấm Khóa hoặc thoát app. Trong lúc đó ai ngồi vào máy đang mở cũng xem được mật khẩu.")
                }
                Picker("Tự khóa khi không dùng", selection: setting(\.autoLock)) {
                    ForEach([1, 5, 10, 30, 60], id: \.self) { Text("\($0) phút").tag($0) }
                }
                .disabled(Settings.keepUnlocked)
                Picker("Xóa clipboard sau", selection: setting(\.clipboard)) {
                    ForEach([15, 30, 60, 120], id: \.self) { Text("\($0) giây").tag($0) }
                }
                LabeledContent("Mở khóa nhanh") {
                    if app.quickEnrolled {
                        Button("Tắt") { app.forgetQuickUnlock() }
                    } else {
                        Text("Chưa bật").foregroundStyle(.secondary)
                    }
                }
            }
            Section("Điền") {
                Toggle("Điền mật khẩu xong thì chép sẵn mã OTP", isOn: Binding(
                    get: { Settings.copyCodeAfterFill },
                    set: { Settings.copyCodeAfterFill = $0; main.objectWillChange.send() }))
            }
            Section("Sao lưu") {
                LabeledContent("30 bản gần nhất, tạo trước mỗi lần ghi") {
                    Button("Mở thư mục") { main.openBackups() }
                }
                Text("Khôi phục: thoát cả app này lẫn Enpass, rồi chép vault.enpassdb và vault.json từ một bản sao lưu về thư mục vault.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Icon") {
                Toggle(isOn: Binding(get: { Settings.downloadIcons },
                                     set: { Settings.downloadIcons = $0; app.icons.reset(); main.objectWillChange.send() })) {
                    Text("Tải icon từ website khi máy chưa có")
                    Text("App hỏi thẳng từng trang, không qua bên thứ ba. Trang đó và mạng của bạn thấy được yêu cầu.")
                }
                IconCount(app: app, main: main, icons: app.icons)
            }
            Section("Chung") {
                Toggle("Mở cùng máy", isOn: Binding(get: { main.launchAtLogin }, set: { main.setLaunchAtLogin($0) }))
            }
            Section("Phiên bản") {
                LabeledContent("Enpass Companion") {
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Bản thử").textSelection(.enabled)
                }
                if let releases = URL(string: "https://github.com/leolionart/enpass-cli/releases") {
                    LabeledContent("Bản mới và các thay đổi") { Link("Xem trên GitHub", destination: releases) }
                }
            }
            if !main.notice.isEmpty { Text(main.notice).foregroundStyle(.orange) }
        }
        .formStyle(.grouped)
    }

    private struct Values {
        var autoLock: Int
        var clipboard: Int
    }

    private func setting(_ path: WritableKeyPath<Values, Int>) -> Binding<Int> {
        Binding(get: { Values(autoLock: Settings.autoLockMinutes, clipboard: Settings.clipboardSeconds)[keyPath: path] },
                set: { value in
                    var values = Values(autoLock: Settings.autoLockMinutes, clipboard: Settings.clipboardSeconds)
                    values[keyPath: path] = value
                    Settings.autoLockMinutes = values.autoLock
                    Settings.clipboardSeconds = values.clipboard
                    app.touch()
                    main.objectWillChange.send()
                })
    }
}
