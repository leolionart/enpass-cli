import AppKit
import CompanionCore
import SwiftUI

/// What agents and scripts may read, and what they did.
struct AgentPage: View {
    @ObservedObject var app: AppModel
    @ObservedObject var main: MainModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $main.agentTab) {
                ForEach(AgentTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 380)
            .padding(.top, 12).padding(.bottom, 2)
            switch main.agentTab {
            case .access: access
            case .agents: agents
            case .log: log
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: access

    private var access: some View {
        Form {
            Section { status }
            Section {
                ForEach(AgentAccess.allCases, id: \.self, content: option)
            } header: {
                Text("Khi agent xin mật khẩu")
            } footer: {
                if !app.unlocked { Text("Mở khóa vault để đổi. Riêng chặn tất cả thì bật được ngay.") }
            }
            Section("Khi vault khóa") {
                Toggle(isOn: Binding(get: { Settings.remindForAgents }, set: { Settings.remindForAgents = $0; main.objectWillChange.send() })) {
                    Text("Nhắc tôi mở khóa khi agent cần")
                    Text("App hiện yêu cầu mở khóa và cho agent chờ hơn một phút. Bạn bỏ qua thì 5 phút sau mới nhắc lại. Tắt thì agent nhận lỗi ngay.")
                }
                Toggle(isOn: Binding(get: { Settings.keepUnlocked },
                                     set: { Settings.keepUnlocked = $0; app.touch(); main.objectWillChange.send() })) {
                    Text("Giữ vault mở, không tự khóa")
                    Text(Settings.keepUnlocked ? "Vault chỉ khóa khi bạn bấm Khóa hoặc thoát app."
                        : "Đang tự khóa sau \(Settings.autoLockMinutes) phút, khi máy ngủ hoặc khóa màn hình. Agent đang chạy không giữ vault mở.")
                }
            }
            Section("Thêm mục mới") {
                Toggle(isOn: Binding(get: { main.agentsMayAdd }, set: main.setAgentsMayAdd)) {
                    Text("Cho agent thêm mục mà không hỏi")
                    Text("Chỉ thêm được mục mới. Agent không sửa hay xóa được mục đang có, và vault được sao lưu trước mỗi lần ghi.")
                }
                .disabled(!app.unlocked)
            }
            Section("Lệnh cho agent") { command }
            Section("Quyền đã cấp riêng") { grants }
        }
        .formStyle(.grouped)
    }

    private var status: some View {
        let now = main.agentStatus
        return Headline(symbol: now.symbol, color: now.color, title: now.title, text: now.text, busy: app.busy) {
            if !app.unlocked, main.agentProblem.isEmpty, main.agentAccess != .blocked {
                Button("Mở khóa") { main.unlock() }.disabled(app.busy)
            }
        }
    }

    private func option(_ access: AgentAccess) -> some View {
        let chosen = main.agentAccess == access
        let enabled = chosen || app.unlocked || access == .blocked
        return Button { main.setAgentAccess(access) } label: {
            HStack(spacing: 12) {
                SymbolTile(name: access.symbol, color: access.color, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(access.title)
                    Text(detail(access)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func detail(_ access: AgentAccess) -> String {
        switch access {
        case .ask: return "App hiện hộp hỏi cho từng mục, trừ agent bạn đã cấp quyền riêng."
        case .keys:
            let count = main.scriptKeyCount
            if app.unlocked, count == 0 { return "Mục đặt tên dạng service/account, hiện chưa có mục nào. Mục khác vẫn hỏi." }
            return (app.unlocked ? "\(count) mục" : "Các mục") + " có tên dạng service/account. Mục khác vẫn hỏi."
        case .all: return "Cả ngân hàng, thẻ và tài khoản cá nhân. Chương trình nào trên máy này cũng lấy được."
        case .blocked: return "Không agent nào lấy được gì, kể cả agent đã có quyền riêng."
        }
    }

    @ViewBuilder private var command: some View {
        switch main.agentCommand.state {
        case .installed(let path):
            LabeledContent {
                Label("Đã cài", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } label: {
                Text(AgentCommand.name)
                Text((path as NSString).abbreviatingWithTildeInPath)
            }
            example(AgentCommand.name)
        case .missing(let path):
            LabeledContent {
                Button("Cài lệnh") { main.installAgentCommand() }
            } label: {
                Text("Chưa có lệnh \(AgentCommand.name)")
                Text("App tạo một liên kết ở \(path).")
            }
            example("'\(app.helper.path)'")
        case .unavailable:
            LabeledContent {
                EmptyView()
            } label: {
                Text("Dùng đường dẫn đầy đủ")
                Text("App không tạo được lệnh \(AgentCommand.name): tên đó đã có chương trình khác dùng, hoặc thư mục lệnh không ghi được.")
            }
            example("'\(app.helper.path)'")
        }
        if !main.agentNotice.isEmpty { Text(main.agentNotice).foregroundStyle(.orange) }
    }

    private func example(_ program: String) -> some View {
        let line = program + " request \"service/account\""
        return HStack {
            Text(line).font(.system(.callout, design: .monospaced)).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line, forType: .string)
                Toast.show("Đã sao chép lệnh")
            } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless)
            .help("Sao chép lệnh")
            .accessibilityLabel("Sao chép lệnh")
        }
    }

    @ViewBuilder private var grants: some View {
        let own = main.ownGrants
        if own.isEmpty {
            Text(app.unlocked ? "Chưa cấp cho agent nào. Chọn “Luôn cho phép” trong hộp hỏi thì agent đó hiện ở đây." : "Mở khóa vault để xem.")
                .foregroundStyle(.secondary)
        }
        ForEach(own) { grant in
            HStack(spacing: 12) {
                Avatar(title: grant.agent, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(grant.agent)
                    Text("\(grant.entry == nil ? "Mọi mục" : grant.title) · từ \(when(grant.since))").font(.callout).foregroundStyle(.secondary)
                    Text(program(grant.program)).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle).help(grant.program)
                }
                Spacer(minLength: 8)
                Button("Ngắt") { main.revokeGrant(grant.id) }
            }
        }
        if own.count > 1 {
            HStack {
                Spacer()
                Button("Ngắt tất cả", role: .destructive) { own.forEach { main.revokeGrant($0.id) } }
            }
        }
    }

    private func program(_ identity: String) -> String {
        let parts = identity.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count > 1 else { return identity }
        switch parts[0] {
        case "team": return "Bản có chữ ký \(parts.last ?? "")"
        default: return (parts[1] as NSString).abbreviatingWithTildeInPath
        }
    }

    // MARK: agents

    @ViewBuilder private var agents: some View {
        let summaries = AccessLog.summarize(main.records)
        if summaries.isEmpty {
            nothing("Chưa agent nào hỏi", "terminal", "Agent và script lấy mật khẩu qua app sẽ hiện ở đây.")
        } else {
            Form {
                Section {
                    ForEach(summaries) { summary in
                        HStack(alignment: .top, spacing: 12) {
                            Avatar(title: summary.agent, size: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(summary.agent).fontWeight(.medium)
                                    if !summary.via.isEmpty { Text("qua \(summary.via)").foregroundStyle(.secondary) }
                                }
                                if !summary.project.isEmpty { folder(summary.project) }
                                if !summary.titles.isEmpty {
                                    Text(summary.titles.prefix(6).joined(separator: ", ") + (summary.titles.count > 6 ? " và \(summary.titles.count - 6) mục nữa" : ""))
                                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(when(summary.last)).foregroundStyle(.secondary)
                                Text("\(summary.allowed) lần lấy được").font(.caption).foregroundStyle(.secondary)
                                if summary.total > summary.allowed {
                                    Text("\(summary.total - summary.allowed) lần không").font(.caption).foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } footer: { caveat }
            }
            .formStyle(.grouped)
        }
    }

    private var caveat: some View {
        Text("Chỉ gồm yêu cầu đi qua app; công cụ tự đọc file vault không hiện ở đây. Tên agent suy ra từ tiến trình, chương trình khác có thể giả.")
    }

    // MARK: log

    @ViewBuilder private var log: some View {
        let shown = main.agentLogProblems ? main.records.filter { !$0.outcome.gaveValue } : main.records
        if main.records.isEmpty {
            nothing("Nhật ký trống", "list.bullet.rectangle", "Từng yêu cầu được ghi lại, không bao giờ kèm mật khẩu.")
        } else {
            HStack {
                Toggle("Chỉ hiện lần không lấy được", isOn: $main.agentLogProblems).toggleStyle(.checkbox)
                Spacer()
                Button("Xóa nhật ký…") { main.clearRecordsAfterAsking() }
            }
            .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 8)
            if shown.isEmpty {
                nothing("Không có lần nào", "checkmark.circle", "Mọi yêu cầu trong nhật ký đều lấy được.")
            } else {
                List {
                    ForEach(days(shown), id: \.day) { group in
                        Section(day(group.day)) { ForEach(group.records, content: entry) }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func entry(_ record: AccessRecord) -> some View {
        let look = Self.look(record.outcome)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: look.symbol).foregroundStyle(look.color).font(.title3).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title).lineLimit(1).truncationMode(.middle)
                Text([record.agent + (record.session.isEmpty ? "" : " #\(record.session)"), Self.what(record.field), record.outcome.label]
                    .joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(record.time.formatted(date: .omitted, time: .shortened)).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .help([record.detail, record.project, record.chain.joined(separator: " ← ")].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    private static func what(_ field: String) -> String {
        ["password": "mật khẩu", "login": "tài khoản", "totp": "mã OTP", "list": "xem tên các mục", "create": "thêm mục mới",
         "icons": "xem hình các mục", "set_icons": "đổi hình", "tidy": "bỏ vào thùng rác", "merge": "gộp key"][field] ?? field
    }

    private static func look(_ outcome: AccessOutcome) -> (symbol: String, color: Color) {
        switch outcome {
        case .approved, .reused: return ("checkmark.circle.fill", .green)
        case .denied, .blocked: return ("hand.raised.circle.fill", .red)
        case .locked: return ("lock.circle.fill", .orange)
        case .noMatch: return ("questionmark.circle.fill", .orange)
        case .failed: return ("exclamationmark.circle.fill", .orange)
        }
    }

    /// Newest first, like the records.
    private func days(_ records: [AccessRecord]) -> [(day: Date, records: [AccessRecord])] {
        Dictionary(grouping: records) { Calendar.current.startOfDay(for: $0.time) }.sorted { $0.key > $1.key }.map { (day: $0.key, records: $0.value) }
    }

    private func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Hôm nay" }
        if Calendar.current.isDateInYesterday(date) { return "Hôm qua" }
        return date.formatted(.dateTime.day().month().year().locale(Locale(identifier: "vi")))
    }

    // MARK: shared pieces

    private func nothing(_ title: String, _ symbol: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folder(_ path: String) -> some View {
        Text((path as NSString).abbreviatingWithTildeInPath).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }

    private func when(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }
}

/// What happens when an agent asks.
enum AgentAccess: CaseIterable {
    case ask, keys, all, blocked

    var title: String {
        switch self {
        case .ask: return "Hỏi tôi"
        case .keys: return "Tự cho phép key của script"
        case .all: return "Tự cho phép mọi mục"
        case .blocked: return "Chặn tất cả"
        }
    }

    var symbol: String {
        switch self {
        case .ask: return "questionmark.bubble.fill"
        case .keys: return "key.fill"
        case .all: return "lock.open.fill"
        case .blocked: return "hand.raised.fill"
        }
    }

    var color: Color {
        switch self {
        case .ask: return .blue
        case .keys: return .green
        case .all: return .orange
        case .blocked: return .red
        }
    }
}

extension MainModel {
    var agentAccess: AgentAccess {
        if Settings.agentsBlocked { return .blocked }
        if grants.contains(where: { $0.shared == .everything }) { return .all }
        return grants.contains { $0.shared == .scriptKeys } ? .keys : .ask
    }

    var agentsMayAdd: Bool { grants.contains { $0.shared == .adding } }
    /// Given to one agent, not to everyone.
    var ownGrants: [Grant] { grants.filter { $0.shared == nil } }
    var scriptKeyCount: Int { app.items.filter { !$0.trashed }.reduce(0) { $0 + ($1.keyFields?.count ?? (Grant.isScriptKey($1.title) ? 1 : 0)) } }
    var agentCommand: AgentCommand { AgentCommand(helper: app.helper.path) }

    /// What an agent asking right now would meet.
    var agentStatus: (symbol: String, color: Color, title: String, text: String) {
        if !agentProblem.isEmpty { return ("exclamationmark.triangle.fill", .red, "App không nhận được yêu cầu của agent", agentProblem) }
        let access = agentAccess
        if access == .blocked { return (access.symbol, access.color, "Đang chặn mọi agent", "Agent xin gì cũng nhận lỗi. Chọn cách khác bên dưới để mở lại.") }
        guard app.unlocked else {
            return ("lock.fill", .orange, "Vault đang khóa", Settings.remindForAgents
                ? "Agent cần mật khẩu thì app nhắc bạn mở khóa." : "Agent xin mật khẩu sẽ nhận lỗi đến khi bạn mở khóa.")
        }
        switch access {
        case .keys: return (access.symbol, access.color, "Agent lấy được key của script", scriptKeyCount == 0
            ? "Nhưng chưa có mục nào tên dạng service/account." : "Mọi phiên, mọi agent lấy được \(scriptKeyCount) mục mà không cần hỏi.")
        case .all: return (access.symbol, access.color, "Agent lấy được mọi mục", "Mọi phiên, mọi agent và chương trình trên máy này, không cần hỏi.")
        default: return (access.symbol, access.color, "Agent phải hỏi bạn", "App hiện hộp hỏi khi agent xin một mục.")
        }
    }

    func setAgentAccess(_ access: AgentAccess) {
        Dialog.afterClick { [self] in
            guard access != agentAccess else { return }
            guard access != .blocked else {
                Settings.agentsBlocked = true
                objectWillChange.send()
                return
            }
            // sealing a grant takes the open vault
            guard app.unlocked, confirm(access) else { return }
            Settings.agentsBlocked = false
            shareWithAgents(access == .all ? .everything : access == .keys ? .scriptKeys : nil)
            objectWillChange.send()
        }
    }

    private func confirm(_ access: AgentAccess) -> Bool {
        let title: String, text: String
        switch access {
        case .ask, .blocked: return true
        case .keys:
            title = "Tự cho phép key của script?"
            text = "Khi vault mở, mọi chương trình chạy dưới tài khoản Mac này lấy được các mục có tên dạng service/account (hiện có \(scriptKeyCount)) mà app không hỏi. Mục đặt tên như vậy sau này cũng tính. Các mục khác vẫn hỏi."
        case .all:
            title = "Tự cho phép mọi mục?"
            text = "Khi vault mở, mọi chương trình chạy dưới tài khoản Mac này, không riêng agent của bạn, lấy được mật khẩu và mã OTP của mọi mục mà app không hỏi, kể cả ngân hàng và thẻ.\n\nNếu agent chỉ cần key, hãy chọn “\(AgentAccess.keys.title)”."
        }
        return Dialog(picture: .symbol(access.symbol, access.color), title: title, text: text,
                      buttons: [.init(title: "Cho phép"), .init(title: "Hủy")], onReturn: 1, onEscape: 1).ask().button == 0
    }

    func setAgentsMayAdd(_ allowed: Bool) {
        guard app.unlocked else { return }
        if allowed { allowAdding() } else { revokeGrant(Grant.shared(.adding).id) }
    }

    func installAgentCommand() {
        do {
            try agentCommand.install()
            agentNotice = ""
        } catch {
            agentNotice = "Không tạo được lệnh: \(error.localizedDescription)"
        }
    }

    func clearRecordsAfterAsking() {
        Dialog.afterClick { [self] in
            let answer = Dialog(picture: .symbol("trash", .red), title: "Xóa nhật ký agent?", text: "Xóa \(records.count) yêu cầu đã ghi. Quyền đã cấp vẫn giữ nguyên.",
                                buttons: [.init(title: "Hủy"), .init(title: "Xóa", role: .destructive)], onReturn: 1, onEscape: 0).ask()
            if answer.button == 1 { clearRecords() }
        }
    }
}
